from __future__ import annotations

from dataclasses import dataclass

from trace_debugger.model import FrameRecord, TraceIndex
from trace_debugger.parser import event_kind


@dataclass(slots=True)
class DebugTargets:
    back: int | None
    next: int | None
    step_into: int | None
    step_over: int | None
    step_out: int | None
    run_to_breakpoint: int | None


class DebugNavigator:
    def __init__(self, trace_index: TraceIndex) -> None:
        self.trace_index = trace_index

    def first_frame_event(self, frame_id: int) -> int | None:
        frame = self.trace_index.frames[frame_id]
        return frame.event_indices[0] if frame.event_indices else None

    def cursor_for_event(self, event_index: int | None) -> int | None:
        if event_index is None:
            return None
        return self.trace_index.event_positions.get(event_index)

    def event_for_cursor(self, cursor: int | None) -> int | None:
        if cursor is None:
            return None
        ordered = self.trace_index.ordered_event_indices
        if cursor < 0 or cursor >= len(ordered):
            return None
        return ordered[cursor]

    def frame_for_event(self, event_index: int | None) -> int | None:
        if event_index is None:
            return None
        return self.trace_index.event_frame_ids.get(event_index)

    def targets_for_event(self, event_index: int | None, breakpoints: set[int] | None = None) -> DebugTargets:
        cursor = self.cursor_for_event(event_index)
        if cursor is None:
            return DebugTargets(None, None, None, None, None, None)

        ordered = self.trace_index.ordered_event_indices
        current_event_index = ordered[cursor]
        frame_id = self.trace_index.event_frame_ids[current_event_index]
        frame = self.trace_index.frames[frame_id]
        event = self.trace_index.events[current_event_index]

        return DebugTargets(
            back=cursor - 1 if cursor > 0 else None,
            next=cursor + 1 if cursor + 1 < len(ordered) else None,
            step_into=self._find_step_into_target(cursor, event),
            step_over=self._find_step_over_target(cursor, frame),
            step_out=self._find_step_out_target(cursor, frame),
            run_to_breakpoint=self._find_run_to_breakpoint_target(cursor, breakpoints),
        )

    def move(self, event_index: int | None, action: str, breakpoints: set[int] | None = None) -> int | None:
        targets = self.targets_for_event(event_index, breakpoints)
        return {
            "back": self.event_for_cursor(targets.back),
            "next": self.event_for_cursor(targets.next),
            "step_into": self.event_for_cursor(targets.step_into),
            "step_over": self.event_for_cursor(targets.step_over),
            "step_out": self.event_for_cursor(targets.step_out),
            "run_to_breakpoint": self.event_for_cursor(targets.run_to_breakpoint),
        }.get(action)

    def _find_step_into_target(self, cursor: int, event: dict) -> int | None:
        ordered = self.trace_index.ordered_event_indices
        if event_kind(event) != "Instruction":
            return cursor + 1 if cursor + 1 < len(ordered) else None
        next_cursor = cursor + 1
        if next_cursor >= len(ordered):
            return None
        return next_cursor

    def _find_step_over_target(self, cursor: int, frame: FrameRecord) -> int | None:
        target = self._find_next_instruction_in_frame(cursor, frame.frame_id)
        if target is not None:
            return target
        if frame.parent_id is None:
            return None
        return self._find_step_out_target(cursor, frame)

    def _find_step_out_target(self, cursor: int, frame: FrameRecord) -> int | None:
        ordered = self.trace_index.ordered_event_indices
        parent_id = frame.parent_id
        if parent_id is None:
            return cursor + 1 if cursor + 1 < len(ordered) else None
        for next_cursor in range(cursor + 1, len(ordered)):
            event_index = ordered[next_cursor]
            if self.trace_index.event_frame_ids[event_index] == parent_id:
                return next_cursor
        return None

    def _find_next_instruction_in_frame(self, cursor: int, frame_id: int) -> int | None:
        ordered = self.trace_index.ordered_event_indices
        for next_cursor in range(cursor + 1, len(ordered)):
            event_index = ordered[next_cursor]
            if self.trace_index.event_frame_ids[event_index] != frame_id:
                continue
            if event_kind(self.trace_index.events[event_index]) == "Instruction":
                return next_cursor
        return None

    def _find_run_to_breakpoint_target(self, cursor: int, breakpoints: set[int] | None) -> int | None:
        if not breakpoints:
            return None
        ordered = self.trace_index.ordered_event_indices
        for next_cursor in range(cursor + 1, len(ordered)):
            if ordered[next_cursor] in breakpoints:
                return next_cursor
        return None
