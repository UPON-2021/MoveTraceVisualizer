from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from flask import Flask, abort, jsonify, render_template, request

from trace_debugger.model import TraceIndex, build_trace_index, frame_label, summarize_event
from trace_debugger.navigation import DebugNavigator
from trace_debugger.paths import list_all_traces, resolve_trace_path
from trace_debugger.rendering import TraceRenderer


@dataclass(slots=True)
class LoadedTrace:
    trace_path: Path
    project_root: Path
    trace_index: TraceIndex
    renderer: TraceRenderer
    navigator: DebugNavigator


def create_app(*, traces_dir: Path, initial_trace: str | None = None, project_root: Path | None = None) -> Flask:
    app = Flask(__name__, template_folder="templates", static_folder="static")
    app.config["TRACES_DIR"] = traces_dir.resolve()
    app.config["PROJECT_ROOT"] = (project_root or traces_dir.resolve().parent).resolve()
    app.config["INITIAL_TRACE"] = initial_trace
    app.config["TRACE_CACHE"] = {}

    @app.get("/")
    def index():
        trace_files = list_all_traces(app.config["TRACES_DIR"])
        selected = request.args.get("trace") or app.config["INITIAL_TRACE"]
        if selected is None and trace_files:
            selected = trace_files[0].name
        if selected is None:
            return render_template("trace_debugger.html", initial_trace=None, trace_files=[])
        trace = _load_trace(app, selected)
        return render_template(
            "trace_debugger.html",
            initial_trace=trace.trace_path.name,
            trace_files=[path.name for path in trace_files],
        )

    @app.get("/api/traces")
    def traces():
        trace_files = list_all_traces(app.config["TRACES_DIR"])
        return jsonify({"traces": [path.name for path in trace_files]})

    @app.get("/api/trace/<path:trace_name>/bootstrap")
    def bootstrap(trace_name: str):
        trace = _load_trace(app, trace_name)
        frame_ids = trace.trace_index.root_frame_ids
        selected_frame_id = frame_ids[0] if frame_ids else None
        selected_event_index = trace.navigator.first_frame_event(selected_frame_id) if selected_frame_id is not None else None
        return jsonify(
            {
                "trace": trace.trace_path.name,
                "summary": _trace_summary(trace.trace_index),
                "frameTree": [_frame_tree_node(trace.trace_index, frame_id) for frame_id in frame_ids],
                "selectedFrameId": selected_frame_id,
                "selectedEventIndex": selected_event_index,
                "frameDetail": _frame_payload(
                    trace,
                    selected_frame_id,
                    selected_event_index,
                    detail_mode="raw",
                    top_view_mode="events",
                    breakpoints=set(),
                ),
            }
        )

    @app.get("/api/trace/<path:trace_name>/frame/<int:frame_id>")
    def frame_detail(trace_name: str, frame_id: int):
        trace = _load_trace(app, trace_name)
        event_index = _optional_int(request.args.get("event"))
        detail_mode = request.args.get("detail", "raw")
        top_view_mode = request.args.get("top", "events")
        search = request.args.get("search", "")
        breakpoints = _breakpoints_from_values(request.args.getlist("breakpoint"))
        preferred = event_index if event_index is not None else trace.navigator.first_frame_event(frame_id)
        payload = _frame_payload(
            trace,
            frame_id,
            preferred,
            detail_mode=detail_mode,
            top_view_mode=top_view_mode,
            search=search,
            breakpoints=breakpoints,
        )
        return jsonify(payload)

    @app.post("/api/trace/<path:trace_name>/navigate")
    def navigate(trace_name: str):
        trace = _load_trace(app, trace_name)
        payload = request.get_json(silent=True) or {}
        current_event_index = payload.get("eventIndex")
        action = str(payload.get("action", "next"))
        breakpoints = _breakpoints_from_values(payload.get("breakpoints"))
        next_event_index = trace.navigator.move(current_event_index, action, breakpoints)
        if next_event_index is None:
            return jsonify(
                {
                    "eventIndex": current_event_index,
                    "frameId": trace.navigator.frame_for_event(current_event_index),
                    "targets": _targets_payload(trace.navigator, current_event_index, breakpoints),
                }
            )
        frame_id = trace.navigator.frame_for_event(next_event_index)
        return jsonify(
            {
                "eventIndex": next_event_index,
                "frameId": frame_id,
                "targets": _targets_payload(trace.navigator, next_event_index, breakpoints),
            }
        )

    return app


def run_web(trace: str | None, traces_dir: Path, *, host: str = "127.0.0.1", port: int = 5000) -> int:
    app = create_app(traces_dir=traces_dir, initial_trace=trace)
    app.run(host=host, port=port, debug=False)
    return 0


def _load_trace(app: Flask, trace_name: str) -> LoadedTrace:
    traces_dir: Path = app.config["TRACES_DIR"]
    project_root: Path = app.config["PROJECT_ROOT"]
    trace_path = resolve_trace_path(trace_name, traces_dir).resolve()
    cache: dict[Path, LoadedTrace] = app.config["TRACE_CACHE"]
    cached = cache.get(trace_path)
    if cached is not None:
        return cached

    trace_index = build_trace_index(trace_path)
    loaded = LoadedTrace(
        trace_path=trace_path,
        project_root=project_root,
        trace_index=trace_index,
        renderer=TraceRenderer(trace_index, project_root=project_root),
        navigator=DebugNavigator(trace_index),
    )
    cache[trace_path] = loaded
    return loaded


def _frame_payload(
    trace: LoadedTrace,
    frame_id: int | None,
    event_index: int | None,
    *,
    detail_mode: str,
    top_view_mode: str,
    search: str = "",
    breakpoints: set[int] | None = None,
) -> dict[str, Any]:
    if frame_id is None:
        return {
            "frame": None,
            "events": [],
            "detail": "No frame selected",
            "topContent": "",
            "bytecodeContent": "",
            "sourceContent": "",
            "bytecodeHtml": "",
            "sourceHtml": "",
            "targets": _targets_payload(trace.navigator, None, breakpoints),
        }

    if frame_id not in trace.trace_index.frames:
        abort(404, f"frame not found: {frame_id}")
    frame = trace.trace_index.frames[frame_id]
    events = _frame_events(trace.trace_index, frame_id, search=search)
    if event_index not in {row["index"] for row in events}:
        event_index = events[0]["index"] if events else None

    event = trace.trace_index.events[event_index] if event_index is not None else None
    bytecode_content = "\n".join(trace.renderer.render_bytecode_lines(frame, event_index, event, width=110))
    source_content = "\n".join(trace.renderer.render_source_lines(frame, event_index, event))
    bytecode_html = trace.renderer.render_bytecode_html(frame, event_index, event)
    source_html = trace.renderer.render_source_html(frame, event_index, event)
    if top_view_mode == "source":
        top_content = source_content
    elif top_view_mode == "bytecode":
        top_content = bytecode_content
    else:
        top_content = ""

    detail = (
        trace.renderer.render_pretty_detail(frame_id=frame_id, event_index=event_index, width=96)
        if detail_mode == "pretty"
        else trace.renderer.render_raw_detail(frame_id=frame_id, event_index=event_index)
    )
    return {
        "frame": _frame_summary(frame),
        "events": events,
        "selectedEventIndex": event_index,
        "detail": detail,
        "topContent": top_content,
        "bytecodeContent": bytecode_content,
        "sourceContent": source_content,
        "bytecodeHtml": bytecode_html,
        "sourceHtml": source_html,
        "targets": _targets_payload(trace.navigator, event_index, breakpoints),
    }


def _frame_events(trace_index: TraceIndex, frame_id: int, *, search: str) -> list[dict[str, Any]]:
    frame = trace_index.frames[frame_id]
    query = search.strip().lower()
    rows: list[dict[str, Any]] = []
    for event_index in frame.event_indices:
        event = trace_index.events[event_index]
        if query and query not in _event_search_text(event):
            continue
        rows.append(
            {
                "index": event_index,
                "kind": next(iter(event)),
                "summary": summarize_event(event),
                "raw": event,
            }
        )
    return rows


def _frame_tree_node(trace_index: TraceIndex, frame_id: int) -> dict[str, Any]:
    frame = trace_index.frames[frame_id]
    return {
        "frameId": frame_id,
        "label": frame_label(frame),
        "name": frame.name,
        "children": [_frame_tree_node(trace_index, child_id) for child_id in frame.child_ids],
    }


def _frame_summary(frame) -> dict[str, Any]:
    return {
        "frameId": frame.frame_id,
        "name": frame.name,
        "module": frame.module,
        "function": frame.function,
        "depth": frame.depth,
        "parentId": frame.parent_id,
        "childIds": frame.child_ids,
        "eventCount": len(frame.event_indices),
        "gasDelta": frame.gas_delta,
    }


def _trace_summary(trace_index: TraceIndex) -> dict[str, Any]:
    return {
        "path": trace_index.path.name,
        "version": trace_index.version,
        "frames": len(trace_index.frames),
        "events": len(trace_index.events),
    }


def _targets_payload(
    navigator: DebugNavigator,
    event_index: int | None,
    breakpoints: set[int] | None = None,
) -> dict[str, Any]:
    targets = navigator.targets_for_event(event_index, breakpoints)
    return {
        "back": navigator.event_for_cursor(targets.back),
        "next": navigator.event_for_cursor(targets.next),
        "stepInto": navigator.event_for_cursor(targets.step_into),
        "stepOver": navigator.event_for_cursor(targets.step_over),
        "stepOut": navigator.event_for_cursor(targets.step_out),
        "runToBreakpoint": navigator.event_for_cursor(targets.run_to_breakpoint),
    }


def _optional_int(raw: str | None) -> int | None:
    if raw is None or raw == "":
        return None
    return int(raw)


def _breakpoints_from_values(raw_values: Any) -> set[int]:
    if raw_values is None:
        return set()
    if isinstance(raw_values, (str, int)):
        raw_values = [raw_values]
    breakpoints: set[int] = set()
    for raw in raw_values:
        if raw is None or raw == "":
            continue
        breakpoints.add(int(raw))
    return breakpoints


def _event_search_text(event: dict[str, Any]) -> str:
    return json.dumps(event, ensure_ascii=True).lower()
