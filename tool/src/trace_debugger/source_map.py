from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from trace_debugger.model import FrameRecord
from trace_debugger.parser import event_body, event_kind


@dataclass(slots=True)
class SourceSpan:
    path: Path
    start_offset: int
    end_offset: int


@dataclass(slots=True)
class HighlightSpan:
    start_offset: int
    end_offset: int
    kind: str
    label: str | None = None


@dataclass(slots=True)
class RenderedSnippetLine:
    line_number: int
    prefix: str
    text: str
    highlight_columns: list[tuple[int, int, str]]


@dataclass(slots=True)
class RenderedSourceSnippet:
    path: Path
    start_line: int
    end_line: int
    highlighted_line: int | None
    lines: list[RenderedSnippetLine]
    primary_span: HighlightSpan | None = None
    secondary_spans: list[HighlightSpan] | None = None


@dataclass(slots=True)
class FunctionDebugInfo:
    path: Path
    module_address: str
    module_name: str
    function_index: int
    function_span: SourceSpan
    definition_span: SourceSpan
    parameter_spans: list[tuple[str, SourceSpan]]
    local_spans: list[tuple[str, SourceSpan]]
    code_map: dict[int, SourceSpan]


class DebugInfoIndex:
    def __init__(self, project_root: Path, *, artifact_dir: str = "debug_info") -> None:
        self.project_root = project_root
        self.artifact_dir = artifact_dir
        self._function_cache: dict[tuple[str, str, int], FunctionDebugInfo | None] = {}
        self._module_path_cache: dict[tuple[str, str], Path | None] = {}
        self._text_cache: dict[Path, str] = {}

    def lookup_frame(self, frame: FrameRecord) -> FunctionDebugInfo | None:
        if frame.binary_member_index is None:
            return None
        return self.lookup_function(frame.address, frame.module, frame.binary_member_index)

    def lookup_function(self, address: str, module: str, function_index: int) -> FunctionDebugInfo | None:
        key = (address, module, function_index)
        if key in self._function_cache:
            return self._function_cache[key]

        module_path = self._resolve_debug_info_path(address, module)
        if module_path is None:
            self._function_cache[key] = None
            return None

        try:
            payload = json.loads(module_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            self._function_cache[key] = None
            return None

        from_file_path = payload.get("from_file_path")
        function_map = payload.get("function_map")
        module_name = payload.get("module_name")
        if not isinstance(from_file_path, str) or not isinstance(function_map, dict) or not isinstance(module_name, list):
            self._function_cache[key] = None
            return None

        function_payload = function_map.get(str(function_index))
        if not isinstance(function_payload, dict):
            self._function_cache[key] = None
            return None

        source_path = Path(from_file_path)
        function_span = self._span_from_location(source_path, function_payload.get("location"))
        definition_span = self._span_from_location(source_path, function_payload.get("definition_location"))
        code_map_raw = function_payload.get("code_map")
        if function_span is None or definition_span is None or not isinstance(code_map_raw, dict):
            self._function_cache[key] = None
            return None
        parameter_spans = self._named_spans(source_path, function_payload.get("parameters"))
        local_spans = self._named_spans(source_path, function_payload.get("locals"))

        code_map: dict[int, SourceSpan] = {}
        for raw_pc, location in code_map_raw.items():
            try:
                pc = int(raw_pc)
            except (TypeError, ValueError):
                continue
            span = self._span_from_location(source_path, location)
            if span is not None:
                code_map[pc] = span

        info = FunctionDebugInfo(
            path=source_path,
            module_address=str(module_name[0]) if len(module_name) > 0 else address,
            module_name=str(module_name[1]) if len(module_name) > 1 else module,
            function_index=function_index,
            function_span=function_span,
            definition_span=definition_span,
            parameter_spans=parameter_spans,
            local_spans=local_spans,
            code_map=code_map,
        )
        self._function_cache[key] = info
        return info

    def snippet_for_frame(self, frame: FrameRecord) -> RenderedSourceSnippet | None:
        info = self.lookup_frame(frame)
        if info is None:
            return None
        return self.render_snippet(info.function_span, highlight_span=info.definition_span)

    def snippet_for_event(self, frame: FrameRecord, event: dict[str, Any]) -> RenderedSourceSnippet | None:
        info = self.lookup_frame(frame)
        if info is None:
            return None

        pc = self._event_program_counter(event)
        span = info.code_map.get(pc) if pc is not None else None
        variable_span = self._variable_span_for_event(info, event)
        if span is None:
            return self.render_snippet(
                info.function_span,
                highlight_span=info.definition_span,
                secondary_spans=[variable_span] if variable_span is not None else None,
            )
        return self.render_snippet(
            info.function_span,
            highlight_span=span,
            secondary_spans=[variable_span] if variable_span is not None else None,
        )

    def render_snippet(
        self,
        scope_span: SourceSpan,
        *,
        highlight_span: SourceSpan | None,
        secondary_spans: list[SourceSpan | HighlightSpan] | None = None,
    ) -> RenderedSourceSnippet | None:
        source_text = self._read_text(scope_span.path)
        if source_text is None:
            return None

        line_starts = self._line_starts(source_text)
        start_line = self._line_for_offset(line_starts, scope_span.start_offset)
        end_line = self._line_for_offset(line_starts, max(scope_span.start_offset, scope_span.end_offset - 1))
        highlighted_line = None
        primary_span: HighlightSpan | None = None
        if highlight_span is not None:
            highlighted_line = self._line_for_offset(line_starts, highlight_span.start_offset)
            primary_span = HighlightSpan(
                start_offset=highlight_span.start_offset,
                end_offset=highlight_span.end_offset,
                kind="primary",
            )

        normalized_secondary_spans = self._normalize_secondary_spans(secondary_spans)

        lines = source_text.splitlines()
        window_start = max(1, start_line - 1)
        window_end = min(len(lines), end_line + 1)
        rendered_lines: list[RenderedSnippetLine] = []
        for line_number in range(window_start, window_end + 1):
            prefix = ">" if line_number == highlighted_line else " "
            line_text = lines[line_number - 1]
            line_start = line_starts[line_number - 1]
            line_end = line_start + len(line_text)
            highlight_columns = self._line_highlight_columns(
                line_start=line_start,
                line_end=line_end,
                primary_span=primary_span,
                secondary_spans=normalized_secondary_spans,
            )
            rendered_lines.append(
                RenderedSnippetLine(
                    line_number=line_number,
                    prefix=prefix,
                    text=line_text,
                    highlight_columns=highlight_columns,
                )
            )

        return RenderedSourceSnippet(
            path=scope_span.path,
            start_line=window_start,
            end_line=window_end,
            highlighted_line=highlighted_line,
            lines=rendered_lines,
            primary_span=primary_span,
            secondary_spans=normalized_secondary_spans,
        )

    def _resolve_debug_info_path(self, address: str, module: str) -> Path | None:
        key = (address, module)
        if key in self._module_path_cache:
            return self._module_path_cache[key]

        build_root = self.project_root / "build"
        matches = sorted(build_root.glob(f"*/{self.artifact_dir}/**/{module}.json"))
        selected: Path | None = None
        for path in matches:
            try:
                payload = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            module_name = payload.get("module_name")
            if isinstance(module_name, list) and len(module_name) >= 2:
                if str(module_name[0]) == address and str(module_name[1]) == module:
                    selected = path
                    break

        self._module_path_cache[key] = selected
        return selected

    def _read_text(self, path: Path) -> str | None:
        if path in self._text_cache:
            return self._text_cache[path]
        try:
            text = path.read_text(encoding="utf-8")
        except OSError:
            return None
        self._text_cache[path] = text
        return text

    def _span_from_location(self, path: Path, location: Any) -> SourceSpan | None:
        if not isinstance(location, dict):
            return None
        start = location.get("start")
        end = location.get("end")
        if not isinstance(start, int) or not isinstance(end, int):
            return None
        return SourceSpan(path=path, start_offset=start, end_offset=end)

    def _event_program_counter(self, event: dict[str, Any]) -> int | None:
        kind = event_kind(event)
        body = event_body(event)
        if kind == "Instruction":
            value = body.get("pc")
            return value if isinstance(value, int) else None
        return None

    def _variable_span_for_event(self, info: FunctionDebugInfo, event: dict[str, Any]) -> HighlightSpan | None:
        kind = event_kind(event)
        if kind != "Effect":
            return None
        body = event_body(event)
        effect_kind = next(iter(body), None)
        payload = body.get(effect_kind) if isinstance(body, dict) else None
        if not isinstance(payload, dict):
            return None
        slot = self._local_slot_from_location(payload.get("location"))
        if slot is None:
            return None
        span = self._named_local_or_parameter_span(info, slot)
        if span is None:
            return None
        label, source_span = span
        return HighlightSpan(
            start_offset=source_span.start_offset,
            end_offset=source_span.end_offset,
            kind="secondary",
            label=label,
        )

    def _local_slot_from_location(self, location: Any) -> int | None:
        if not isinstance(location, dict):
            return None
        local = location.get("Local")
        if isinstance(local, list) and len(local) == 2 and isinstance(local[1], int):
            return local[1]
        indexed = location.get("Indexed")
        if isinstance(indexed, list) and indexed:
            return self._local_slot_from_location(indexed[0])
        return None

    def _named_local_or_parameter_span(self, info: FunctionDebugInfo, slot: int) -> tuple[str, SourceSpan] | None:
        if slot < len(info.parameter_spans):
            return info.parameter_spans[slot]
        local_index = slot - len(info.parameter_spans)
        if 0 <= local_index < len(info.local_spans):
            return info.local_spans[local_index]
        return None

    def _named_spans(self, path: Path, entries: Any) -> list[tuple[str, SourceSpan]]:
        if not isinstance(entries, list):
            return []
        result: list[tuple[str, SourceSpan]] = []
        for entry in entries:
            if not isinstance(entry, list) or len(entry) != 2:
                continue
            name, location = entry
            if not isinstance(name, str):
                continue
            span = self._span_from_location(path, location)
            if span is None:
                continue
            result.append((name, span))
        return result

    def _normalize_secondary_spans(self, spans: list[SourceSpan | HighlightSpan] | None) -> list[HighlightSpan]:
        if not spans:
            return []
        normalized: list[HighlightSpan] = []
        for span in spans:
            if isinstance(span, HighlightSpan):
                normalized.append(span)
            else:
                normalized.append(
                    HighlightSpan(
                        start_offset=span.start_offset,
                        end_offset=span.end_offset,
                        kind="secondary",
                    )
                )
        return normalized

    def _line_highlight_columns(
        self,
        *,
        line_start: int,
        line_end: int,
        primary_span: HighlightSpan | None,
        secondary_spans: list[HighlightSpan],
    ) -> list[tuple[int, int, str]]:
        spans: list[tuple[int, int, str]] = []
        if primary_span is not None:
            clipped = self._clip_span_to_line(primary_span.start_offset, primary_span.end_offset, line_start, line_end)
            if clipped is not None:
                spans.append((clipped[0], clipped[1], "primary"))
        for span in secondary_spans:
            clipped = self._clip_span_to_line(span.start_offset, span.end_offset, line_start, line_end)
            if clipped is not None:
                spans.append((clipped[0], clipped[1], span.kind))
        return spans

    def _clip_span_to_line(
        self,
        start_offset: int,
        end_offset: int,
        line_start: int,
        line_end: int,
    ) -> tuple[int, int] | None:
        clipped_start = max(start_offset, line_start)
        clipped_end = min(end_offset, line_end)
        if clipped_end <= clipped_start:
            return None
        return (clipped_start - line_start, clipped_end - line_start)

    def _line_starts(self, text: str) -> list[int]:
        starts = [0]
        for index, char in enumerate(text):
            if char == "\n":
                starts.append(index + 1)
        return starts

    def _line_for_offset(self, line_starts: list[int], offset: int) -> int:
        lo = 0
        hi = len(line_starts) - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            if line_starts[mid] <= offset:
                lo = mid + 1
            else:
                hi = mid - 1
        return hi + 1
