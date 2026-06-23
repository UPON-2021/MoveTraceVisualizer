from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from trace_debugger.parser import event_body, event_kind, iter_trace_events


@dataclass(slots=True)
class FrameRecord:
    frame_id: int
    name: str
    module: str
    function: str
    depth: int
    open_index: int
    close_index: int | None = None
    gas_open: int | None = None
    gas_close: int | None = None
    parent_id: int | None = None
    child_ids: list[int] = field(default_factory=list)
    event_indices: list[int] = field(default_factory=list)
    open_event: dict[str, Any] | None = None
    close_event: dict[str, Any] | None = None

    @property
    def gas_delta(self) -> int | None:
        if self.gas_open is None or self.gas_close is None:
            return None
        return self.gas_open - self.gas_close

    @property
    def address(self) -> str:
        if self.open_event is None:
            return "<address>"
        frame = self.open_event["OpenFrame"]["frame"]
        return frame.get("module", {}).get("address") or frame.get("address", "<address>")

    @property
    def inputs(self) -> list[Any]:
        if self.open_event is None:
            return []
        frame = self.open_event["OpenFrame"]["frame"]
        return frame.get("parameters", [])

    @property
    def outputs(self) -> list[Any]:
        if self.close_event is None:
            return []
        return self.close_event.get("CloseFrame", {}).get("return_", [])

    @property
    def binary_member_index(self) -> int | None:
        if self.open_event is None:
            return None
        frame = self.open_event["OpenFrame"]["frame"]
        value = frame.get("binary_member_index")
        return value if isinstance(value, int) else None


@dataclass(slots=True)
class TraceIndex:
    path: Path
    version: int | None
    events: list[dict[str, Any]]
    frames: dict[int, FrameRecord]
    root_frame_ids: list[int]
    ordered_event_indices: list[int]
    event_frame_ids: dict[int, int]
    event_positions: dict[int, int]

    def ordered_frames(self) -> list[FrameRecord]:
        return sorted(self.frames.values(), key=lambda frame: frame.open_index)

    def frame_event_pairs(self, frame_id: int) -> list[tuple[int, dict[str, Any]]]:
        frame = self.frames[frame_id]
        return [(index, self.events[index]) for index in frame.event_indices]


def build_trace_index(path: Path) -> TraceIndex:
    events: list[dict[str, Any]] = []
    frames: dict[int, FrameRecord] = {}
    root_frame_ids: list[int] = []
    ordered_event_indices: list[int] = []
    event_frame_ids: dict[int, int] = {}
    event_positions: dict[int, int] = {}
    stack: list[int] = []
    version: int | None = None

    with iter_trace_events(path) as stream:
        for event_index, event in enumerate(stream):
            events.append(event)
            kind = event_kind(event)
            body = event_body(event)

            if kind == "version":
                if isinstance(body, int):
                    version = body
                continue

            if kind == "OpenFrame":
                frame = body["frame"]
                frame_id = int(frame["frame_id"])
                module_name = frame.get("module", {}).get("name", "<module>")
                function_name = frame.get("function_name", "<function>")
                name = f"{module_name}::{function_name}"
                parent_id = stack[-1] if stack else None
                record = FrameRecord(
                    frame_id=frame_id,
                    name=name,
                    module=module_name,
                    function=function_name,
                    depth=len(stack),
                    open_index=event_index,
                    gas_open=_as_int(body.get("gas_left")),
                    parent_id=parent_id,
                    open_event=event,
                )
                frames[frame_id] = record
                if parent_id is None:
                    root_frame_ids.append(frame_id)
                else:
                    frames[parent_id].child_ids.append(frame_id)
                stack.append(frame_id)
                continue

            if kind == "CloseFrame":
                frame_id = int(body["frame_id"])
                record = frames.get(frame_id)
                if record is not None:
                    record.close_index = event_index
                    record.gas_close = _as_int(body.get("gas_left"))
                    record.close_event = event
                if stack and stack[-1] == frame_id:
                    stack.pop()
                elif frame_id in stack:
                    stack.remove(frame_id)
                continue

            if stack:
                current_frame_id = stack[-1]
                frames[current_frame_id].event_indices.append(event_index)
                ordered_event_indices.append(event_index)
                event_frame_ids[event_index] = current_frame_id
                event_positions[event_index] = len(ordered_event_indices) - 1

    return TraceIndex(
        path=path,
        version=version,
        events=events,
        frames=frames,
        root_frame_ids=root_frame_ids,
        ordered_event_indices=ordered_event_indices,
        event_frame_ids=event_frame_ids,
        event_positions=event_positions,
    )


def summarize_event(event: dict[str, Any]) -> str:
    kind = event_kind(event)
    body = event_body(event)
    if kind == "Instruction":
        return body.get("instruction", "<instruction>")
    if kind == "Effect":
        return next(iter(body))
    if kind == "OpenFrame":
        frame = body["frame"]
        module_name = frame.get("module", {}).get("name", "<module>")
        function_name = frame.get("function_name", "<function>")
        return f"{module_name}::{function_name}"
    if kind == "CloseFrame":
        return f"frame_id={body.get('frame_id')}"
    return str(body)


def frame_label(frame: FrameRecord) -> str:
    gas_delta = frame.gas_delta
    gas_text = f" gas={gas_delta}" if gas_delta is not None else ""
    return f"[{frame.frame_id}] {frame.name} events={len(frame.event_indices)}{gas_text}"


def event_search_text(event: dict[str, Any]) -> str:
    kind = event_kind(event)
    body = event_body(event)
    parts = [kind]

    if kind == "Instruction":
        parts.append(str(body.get("instruction", "")))
    elif kind == "Effect":
        parts.append(next(iter(body)))
    elif kind == "OpenFrame":
        frame = body["frame"]
        parts.append(str(frame.get("function_name", "")))
        parts.append(str(frame.get("module", {}).get("name", "")))
    elif kind == "CloseFrame":
        parts.append(str(body.get("frame_id", "")))

    parts.append(str(body))
    return " ".join(parts).lower()


def frame_display_path(frame: FrameRecord) -> str:
    return f"{frame.address}::{frame.module}::{frame.function}"


def _as_int(value: Any) -> int | None:
    return value if isinstance(value, int) else None
