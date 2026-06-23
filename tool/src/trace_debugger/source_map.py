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
class RenderedSourceSnippet:
    path: Path
    start_line: int
    end_line: int
    highlighted_line: int | None
    lines: list[str]


@dataclass(slots=True)
class FunctionDebugInfo:
    path: Path
    module_address: str
    module_name: str
    function_index: int
    function_span: SourceSpan
    definition_span: SourceSpan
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
        if span is None:
            return self.render_snippet(info.function_span, highlight_span=info.definition_span)
        return self.render_snippet(info.function_span, highlight_span=span)

    def render_snippet(self, scope_span: SourceSpan, *, highlight_span: SourceSpan | None) -> RenderedSourceSnippet | None:
        source_text = self._read_text(scope_span.path)
        if source_text is None:
            return None

        line_starts = self._line_starts(source_text)
        start_line = self._line_for_offset(line_starts, scope_span.start_offset)
        end_line = self._line_for_offset(line_starts, max(scope_span.start_offset, scope_span.end_offset - 1))
        highlighted_line = None
        if highlight_span is not None:
            highlighted_line = self._line_for_offset(line_starts, highlight_span.start_offset)

        lines = source_text.splitlines()
        window_start = max(1, start_line - 1)
        window_end = min(len(lines), end_line + 1)
        rendered_lines: list[str] = []
        for line_number in range(window_start, window_end + 1):
            prefix = ">" if line_number == highlighted_line else " "
            rendered_lines.append(f"{prefix}{line_number:4d} {lines[line_number - 1]}")

        return RenderedSourceSnippet(
            path=scope_span.path,
            start_line=window_start,
            end_line=window_end,
            highlighted_line=highlighted_line,
            lines=rendered_lines,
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
