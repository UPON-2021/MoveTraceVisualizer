from __future__ import annotations

from dataclasses import dataclass

from trace_debugger.model import FrameRecord, TraceIndex


@dataclass(slots=True)
class DebugTargets:
    back: int | None
    next: int | None
    step_into: int | None
    step_over: int | None
    step_out: int | None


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

    def targets_for_event(self, event_index: int | None) -> DebugTargets:
        cursor = self.cursor_for_event(event_index)
        if cursor is None:
            return DebugTargets(None, None, None, None, None)

        ordered = self.trace_index.ordered_event_indices
        current_event_index = ordered[cursor]
        frame_id = self.trace_index.event_frame_ids[current_event_index]
        frame = self.trace_index.frames[frame_id]
        event = self.trace_index.events[current_event_index]
        current_position = frame.event_indices.index(current_event_index)

        return DebugTargets(
            back=cursor - 1 if cursor > 0 else None,
            next=cursor + 1 if cursor + 1 < len(ordered) else None,
            step_into=self._find_step_into_target(cursor, event),
            step_over=self._find_step_over_target(cursor, frame, current_position),
            step_out=self._find_step_out_target(cursor, frame),
        )

    def move(self, event_index: int | None, action: str) -> int | None:
        targets = self.targets_for_event(event_index)
        return {
            "back": self.event_for_cursor(targets.back),
            "next": self.event_for_cursor(targets.next),
            "step_into": self.event_for_cursor(targets.step_into),
            "step_over": self.event_for_cursor(targets.step_over),
            "step_out": self.event_for_cursor(targets.step_out),
        }.get(action)

    def _find_step_into_target(self, cursor: int, event: dict) -> int | None:
        ordered = self.trace_index.ordered_event_indices
        if next(iter(event)) != "Instruction":
            return cursor + 1 if cursor + 1 < len(ordered) else None
        next_cursor = cursor + 1
        if next_cursor >= len(ordered):
            return None
        return next_cursor

    def _find_step_over_target(self, cursor: int, frame: FrameRecord, current_position: int) -> int | None:
        if current_position + 1 >= len(frame.event_indices):
            return self._find_step_out_target(cursor, frame)
        next_event_index = frame.event_indices[current_position + 1]
        return self.trace_index.event_positions.get(next_event_index)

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
