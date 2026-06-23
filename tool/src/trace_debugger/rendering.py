from __future__ import annotations

import json
import textwrap
from pathlib import Path
from typing import Any

from trace_debugger.model import FrameRecord, TraceIndex, frame_display_path
from trace_debugger.source_map import DebugInfoIndex, RenderedSourceSnippet


class TraceRenderer:
    def __init__(self, trace_index: TraceIndex, *, project_root: Path) -> None:
        self.trace_index = trace_index
        self.project_root = project_root.resolve()
        self.debug_info = DebugInfoIndex(self.project_root, artifact_dir="debug_info")
        self.bytecode_info = DebugInfoIndex(self.project_root, artifact_dir="disassembly")

    def render_raw_detail(self, *, frame_id: int | None, event_index: int | None) -> str:
        if frame_id is None:
            return "No frame selected"

        frame = self.trace_index.frames[frame_id]
        selected_event = None
        if event_index is not None and 0 <= event_index < len(self.trace_index.events):
            selected_event = self.trace_index.events[event_index]

        event_kind_counts: dict[str, int] = {}
        for current_event_index in frame.event_indices:
            name = next(iter(self.trace_index.events[current_event_index]))
            event_kind_counts[name] = event_kind_counts.get(name, 0) + 1
        counts_text = ", ".join(f"{name}={count}" for name, count in sorted(event_kind_counts.items()))
        lines = [
            f"frame {frame.frame_id}: {frame.name}",
            f"depth: {frame.depth}",
            f"parent: {frame.parent_id}",
            f"children: {len(frame.child_ids)}",
            f"event count: {len(frame.event_indices)}",
            f"gas delta: {frame.gas_delta}",
            f"event kinds: {counts_text or '<none>'}",
            "",
            "open event:",
            json.dumps(frame.open_event, ensure_ascii=True, indent=2) if frame.open_event else "<none>",
        ]

        if selected_event is not None:
            lines.extend(
                [
                    "",
                    f"selected event #{event_index}:",
                    json.dumps(selected_event, ensure_ascii=True, indent=2),
                ]
            )

        return "\n".join(lines)

    def render_pretty_detail(self, *, frame_id: int, event_index: int | None, width: int = 96) -> str:
        frame = self.trace_index.frames[frame_id]
        content_width = max(36, width)
        blocks = [
            self._render_box_block(
                "Frame Object",
                self._render_frame_summary_lines(frame, content_width),
                width=content_width,
            ),
            self._render_box_block(
                "Input",
                self._render_sequence_lines(frame.inputs, width=content_width),
                width=content_width,
            ),
            self._render_box_block(
                "Output",
                self._render_sequence_lines(frame.outputs, width=content_width),
                width=content_width,
            ),
        ]

        if event_index is not None and 0 <= event_index < len(self.trace_index.events):
            event = self.trace_index.events[event_index]
            blocks.append(
                self._render_box_block(
                    "Selected Event",
                    self._render_mapping_lines(event, width=content_width),
                    width=content_width,
                )
            )

        return "\n\n".join("\n".join(block) for block in blocks)

    def render_source_lines(self, frame: FrameRecord, event_index: int | None, event: dict | None) -> list[str]:
        snippet = self.resolve_source_snippet(frame, event_index, event)
        return self._render_snippet_lines(snippet)

    def render_bytecode_lines(self, frame: FrameRecord, event_index: int | None, event: dict | None, *, width: int = 96) -> list[str]:
        snippet = self.resolve_bytecode_snippet(frame, event_index, event)
        if snippet is None:
            return []

        lines = [str(snippet.path)]
        if snippet.highlighted_line is not None:
            lines.append(f"highlighted_line: {snippet.highlighted_line}")
        lines.append("")
        for line in snippet.lines:
            lines.extend(self._wrap_line(line, width=max(36, width)))
        return lines

    def resolve_source_snippet(self, frame: FrameRecord, event_index: int | None, event: dict | None) -> RenderedSourceSnippet | None:
        if event is not None:
            snippet = self.debug_info.snippet_for_event(frame, event)
            if snippet is not None:
                return snippet
        if event_index is not None:
            instruction_event = self.previous_instruction_event(frame, event_index)
            if instruction_event is not None:
                snippet = self.debug_info.snippet_for_event(frame, instruction_event)
                if snippet is not None:
                    return snippet
        return self.debug_info.snippet_for_frame(frame)

    def resolve_bytecode_snippet(self, frame: FrameRecord, event_index: int | None, event: dict | None) -> RenderedSourceSnippet | None:
        if event is not None:
            snippet = self.bytecode_info.snippet_for_event(frame, event)
            if snippet is not None:
                return snippet
        if event_index is not None:
            instruction_event = self.previous_instruction_event(frame, event_index)
            if instruction_event is not None:
                snippet = self.bytecode_info.snippet_for_event(frame, instruction_event)
                if snippet is not None:
                    return snippet
        return self.bytecode_info.snippet_for_frame(frame)

    def previous_instruction_event(self, frame: FrameRecord, event_index: int) -> dict | None:
        for current_index in reversed(frame.event_indices):
            if current_index > event_index:
                continue
            event = self.trace_index.events[current_index]
            if next(iter(event)) == "Instruction":
                return event
        return None

    def _render_snippet_lines(self, snippet: RenderedSourceSnippet | None) -> list[str]:
        if snippet is None:
            return []
        lines = [str(snippet.path)]
        if snippet.highlighted_line is not None:
            lines.append(f"highlighted_line: {snippet.highlighted_line}")
        lines.append("")
        lines.extend(snippet.lines)
        return lines

    def _render_frame_summary_lines(self, frame: FrameRecord, width: int) -> list[str]:
        rows = [
            ("frame_path", frame_display_path(frame)),
            ("function_name", frame.function),
            ("frame_id", str(frame.frame_id)),
            ("depth", str(frame.depth)),
            ("parent", str(frame.parent_id)),
            ("children", str(len(frame.child_ids))),
            ("event_count", str(len(frame.event_indices))),
            ("gas_delta", str(frame.gas_delta)),
        ]
        lines: list[str] = []
        for label, value in rows:
            lines.extend(self._wrap_key_value(label, value, width))
        return lines

    def _render_box_block(
        self,
        title: str,
        body_lines: list[str],
        *,
        width: int,
        sections: list[tuple[str, list[str]]] | None = None,
    ) -> list[str]:
        output = [self._box_top(title, width)]
        for line in body_lines or ["<none>"]:
            output.append(self._box_line(line, width))

        for section_title, section_lines in sections or []:
            output.append(self._box_divider(section_title, width))
            for line in section_lines or ["<none>"]:
                output.append(self._box_line(line, width))

        output.append(self._box_bottom(width))
        return output

    def _render_sequence_lines(self, values, *, width: int) -> list[str]:
        if not values:
            return ["<none>"]
        if len(values) == 1:
            return self._render_pretty_value(values[0], width=width)

        lines: list[str] = []
        child_width = max(24, width - 2)
        for index, value in enumerate(values):
            lines.append(f"[{index}]")
            lines.extend(self._indent_lines(self._render_pretty_value(value, width=child_width), 2))
            if index != len(values) - 1:
                lines.append("")
        return lines

    def _render_pretty_value(self, value, *, width: int) -> list[str]:
        normalized = self._unwrap_runtime_value(value)
        struct_value = self._extract_struct_value(normalized)
        if struct_value is not None:
            return self._render_struct_box(struct_value, width=width)
        if self._is_typed_value(normalized):
            return self._wrap_key_value(str(normalized.get("type", "value")), self._format_scalar(normalized.get("value")), width)
        if isinstance(normalized, dict):
            return self._render_mapping_lines(normalized, width=width)
        if isinstance(normalized, list):
            return self._render_sequence_lines(normalized, width=width)
        return self._wrap_line(self._format_scalar(normalized), width)

    def _render_mapping_lines(self, mapping: dict, *, width: int) -> list[str]:
        if not mapping:
            return ["{}"]

        lines: list[str] = []
        for index, (name, value) in enumerate(mapping.items()):
            lines.extend(self._render_named_value(str(name), value, width=width))
            if index != len(mapping) - 1:
                lines.append("")
        return lines

    def _render_named_value(self, name: str, value, *, width: int) -> list[str]:
        normalized = self._unwrap_runtime_value(value)
        struct_value = self._extract_struct_value(normalized)
        if struct_value is not None:
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_struct_box(struct_value, width=self._nested_box_width(width)), 2))
            return lines

        if self._is_typed_value(normalized):
            return self._wrap_key_value(name, self._format_typed_value(normalized), width)

        if isinstance(normalized, dict):
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_mapping_lines(normalized, width=max(18, width - 2)), 2))
            return lines

        if isinstance(normalized, list):
            if self._list_is_scalar(normalized):
                return self._wrap_key_value(name, self._format_scalar(normalized), width)
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_sequence_lines(normalized, width=max(18, width - 2)), 2))
            return lines

        return self._wrap_key_value(name, self._format_scalar(normalized), width)

    def _render_struct_box(self, struct_value: dict, *, width: int) -> list[str]:
        type_lines = self._wrap_line(self._format_struct_type(struct_value.get("type_")), width)
        field_lines = self._render_struct_fields(struct_value.get("fields", []), width=width)
        return self._render_box_block("type", type_lines, width=width, sections=[("fields", field_lines)])

    def _render_struct_fields(self, fields, *, width: int) -> list[str]:
        if not fields:
            return ["<none>"]

        lines: list[str] = []
        for index, field in enumerate(fields):
            if not isinstance(field, (list, tuple)) or len(field) != 2:
                lines.extend(self._wrap_line(self._format_scalar(field), width))
            else:
                field_name, field_value = field
                lines.extend(self._render_named_value(str(field_name), field_value, width=width))
            if index != len(fields) - 1:
                lines.append("")
        return lines

    def _unwrap_runtime_value(self, value):
        current = value
        while isinstance(current, dict) and set(current) == {"RuntimeValue"}:
            runtime_value = current.get("RuntimeValue")
            if not isinstance(runtime_value, dict) or "value" not in runtime_value:
                break
            current = runtime_value["value"]
        return current

    def _extract_struct_value(self, value) -> dict | None:
        if isinstance(value, dict) and value.get("type") == "Struct" and isinstance(value.get("value"), dict):
            return value["value"]
        if isinstance(value, dict) and "type_" in value and "fields" in value:
            return value
        return None

    def _is_typed_value(self, value) -> bool:
        return isinstance(value, dict) and "type" in value and "value" in value and value.get("type") != "Struct"

    def _format_typed_value(self, value: dict) -> str:
        return f"{value.get('type', 'value')}: {self._format_scalar(value.get('value'))}"

    def _format_struct_type(self, type_info) -> str:
        target = type_info
        if isinstance(target, dict) and isinstance(target.get("struct"), dict):
            target = target["struct"]
        if not isinstance(target, dict):
            return self._format_scalar(target)

        address = target.get("address", "<address>")
        module = target.get("module", "<module>")
        name = target.get("name", "<name>")
        base = f"{address}::{module}::{name}"
        type_args = target.get("type_args") or []
        if not type_args:
            return base

        rendered_args = ", ".join(self._format_type_arg(arg) for arg in type_args)
        return f"{base}<{rendered_args}>"

    def _format_type_arg(self, value) -> str:
        if isinstance(value, str):
            return value
        if isinstance(value, dict):
            if "struct" in value:
                return self._format_struct_type(value["struct"])
            if "type_" in value:
                return self._format_type_arg(value["type_"])
            if "reference" in value:
                return f"&{self._format_type_arg(value['reference'])}"
        return self._format_scalar(value)

    def _format_scalar(self, value) -> str:
        if isinstance(value, str):
            return value
        return json.dumps(value, ensure_ascii=True)

    def _wrap_key_value(self, key: str, value: str, width: int) -> list[str]:
        prefix = f"{key}: "
        available_width = max(8, width - len(prefix))
        wrapped = self._wrap_line(value, available_width)
        return [prefix + wrapped[0], *[(" " * len(prefix)) + line for line in wrapped[1:]]]

    def _indent_lines(self, lines: list[str], spaces: int) -> list[str]:
        prefix = " " * spaces
        return [prefix + line if line else "" for line in lines]

    def _nested_box_width(self, width: int) -> int:
        return max(24, width - 6)

    def _list_is_scalar(self, values: list) -> bool:
        return all(not isinstance(value, (dict, list, tuple)) for value in values)

    def _wrap_line(self, line: str, width: int) -> list[str]:
        if not line:
            return [""]
        return textwrap.wrap(
            line,
            width=width,
            replace_whitespace=False,
            drop_whitespace=False,
            break_long_words=True,
            break_on_hyphens=False,
        ) or [line]

    def _box_top(self, title: str, width: int) -> str:
        fill = max(0, width - len(title) - 2)
        return f"╭─ {title} " + ("─" * fill) + "╮"

    def _box_divider(self, title: str, width: int) -> str:
        fill = max(0, width - len(title) - 2)
        return f"├─ {title} " + ("─" * fill) + "┤"

    def _box_line(self, line: str, width: int) -> str:
        return f"│ {line.ljust(width)} │"

    def _box_bottom(self, width: int) -> str:
        return "╰" + ("─" * (width + 2)) + "╯"
