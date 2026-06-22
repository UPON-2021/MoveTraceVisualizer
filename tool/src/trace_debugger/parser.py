from __future__ import annotations

from contextlib import contextmanager
import json
from pathlib import Path
from typing import Any, Iterator

from trace_debugger.io import open_trace_text


TraceEvent = dict[str, Any]


@contextmanager
def iter_trace_events(path: Path) -> Iterator[Iterator[TraceEvent]]:
    with open_trace_text(path) as handle:
        yield _iter_events(handle, path)


def _iter_events(handle: Iterator[str], path: Path) -> Iterator[TraceEvent]:
    for line_no, raw_line in enumerate(handle, start=1):
        line = raw_line.strip()
        if not line:
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ValueError(f"invalid JSON in {path} at line {line_no}: {exc}") from exc
        if not isinstance(event, dict) or len(event) != 1:
            raise ValueError(
                f"invalid event shape in {path} at line {line_no}: expected single-key JSON object"
            )
        yield event


def event_kind(event: TraceEvent) -> str:
    return next(iter(event))


def event_body(event: TraceEvent) -> Any:
    return event[event_kind(event)]
