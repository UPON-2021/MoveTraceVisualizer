from __future__ import annotations

from collections import Counter, deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from trace_debugger.parser import event_body, event_kind, iter_trace_events


@dataclass(slots=True)
class TraceSummary:
    path: Path
    version: int | None = None
    total_events: int = 0
    max_depth: int = 0
    open_frames: int = 0
    close_frames: int = 0
    event_counts: Counter[str] = field(default_factory=Counter)
    effect_counts: Counter[str] = field(default_factory=Counter)
    instruction_counts: Counter[str] = field(default_factory=Counter)
    frame_counts: Counter[str] = field(default_factory=Counter)
    frame_gas_spent: Counter[str] = field(default_factory=Counter)
    write_locations: Counter[str] = field(default_factory=Counter)
    last_events: deque[dict[str, Any]] = field(default_factory=lambda: deque(maxlen=20))


def summarize_trace(path: Path, *, tail_size: int = 20) -> TraceSummary:
    summary = TraceSummary(path=path, last_events=deque(maxlen=tail_size))
    stack: list[tuple[int, str, int | None]] = []
    frame_names: dict[int, str] = {}

    with iter_trace_events(path) as events:
        for event in events:
            summary.total_events += 1
            kind = event_kind(event)
            body = event_body(event)
            summary.event_counts[kind] += 1
            summary.last_events.append(event)

            if kind == "version":
                if isinstance(body, int):
                    summary.version = body
                continue

            if kind == "Instruction":
                opcode = body.get("instruction", "<unknown>")
                summary.instruction_counts[opcode] += 1
                continue

            if kind == "Effect":
                effect_kind = next(iter(body))
                summary.effect_counts[effect_kind] += 1
                if effect_kind == "Write":
                    summary.write_locations[_format_location(body["Write"].get("location"))] += 1
                continue

            if kind == "OpenFrame":
                summary.open_frames += 1
                frame = body["frame"]
                frame_id = int(frame["frame_id"])
                gas_left = _as_int(body.get("gas_left"))
                name = _frame_name(frame)
                frame_names[frame_id] = name
                summary.frame_counts[name] += 1
                stack.append((frame_id, name, gas_left))
                summary.max_depth = max(summary.max_depth, len(stack))
                continue

            if kind == "CloseFrame":
                summary.close_frames += 1
                frame_id = int(body["frame_id"])
                gas_left = _as_int(body.get("gas_left"))
                if stack and stack[-1][0] == frame_id:
                    _, name, open_gas = stack.pop()
                else:
                    name = frame_names.get(frame_id, f"<frame:{frame_id}>")
                    open_gas = None
                    stack = [item for item in stack if item[0] != frame_id]
                if open_gas is not None and gas_left is not None:
                    summary.frame_gas_spent[name] += open_gas - gas_left

    return summary


def _frame_name(frame: dict[str, Any]) -> str:
    module = frame.get("module", {})
    return f"{module.get('name', '<module>')}::{frame.get('function_name', '<function>')}"


def _format_location(location: Any) -> str:
    if not isinstance(location, dict) or not location:
        return "<unknown>"
    key = next(iter(location))
    value = location[key]
    if isinstance(value, list):
        inner = ",".join(_format_location_part(part) for part in value)
        return f"{key}[{inner}]"
    return f"{key}[{_format_location_part(value)}]"


def _format_location_part(value: Any) -> str:
    if isinstance(value, dict):
        return _format_location(value)
    if isinstance(value, list):
        return "[" + ",".join(_format_location_part(part) for part in value) + "]"
    return str(value)


def _as_int(value: Any) -> int | None:
    return value if isinstance(value, int) else None
