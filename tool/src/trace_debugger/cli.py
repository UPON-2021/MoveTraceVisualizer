from __future__ import annotations

import argparse
import json
from pathlib import Path

from trace_debugger.analyzer import summarize_trace
from trace_debugger.parser import event_body, event_kind, iter_trace_events
from trace_debugger.paths import list_all_traces, resolve_trace_path, resolve_trace_paths
from trace_debugger.tui import run_tui
from trace_debugger.web import run_web


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="trace-debugger",
        description="Inspect sudo-core execution traces under the traces directory.",
    )
    parser.add_argument(
        "--traces-dir",
        type=Path,
        default=Path("traces"),
        help="Directory containing trace files. Defaults to ./traces",
    )

    subparsers = parser.add_subparsers(dest="command", required=True)

    list_parser = subparsers.add_parser("list", help="List trace files")
    list_parser.add_argument("pattern", nargs="?", default="*", help="Glob pattern inside traces dir")

    summary_parser = subparsers.add_parser("summary", help="Summarize one trace or all traces")
    summary_parser.add_argument("trace", nargs="?", help="Trace file name or path")
    summary_parser.add_argument("--top", type=int, default=10, help="Rows to show in each top list")

    tail_parser = subparsers.add_parser("tail", help="Show the last parsed events from a trace")
    tail_parser.add_argument("trace", help="Trace file name or path")
    tail_parser.add_argument("-n", "--lines", type=int, default=20, help="Event count to show")

    find_parser = subparsers.add_parser("find", help="Filter events in a trace")
    find_parser.add_argument("trace", help="Trace file name or path")
    find_parser.add_argument("--kind", choices=["version", "OpenFrame", "Instruction", "Effect", "CloseFrame"])
    find_parser.add_argument("--module", help="Match module name on OpenFrame events")
    find_parser.add_argument("--function", help="Match function name on OpenFrame events")
    find_parser.add_argument("--opcode", help="Match opcode on Instruction events")
    find_parser.add_argument("--effect", help="Match effect kind on Effect events")
    find_parser.add_argument("--limit", type=int, default=20, help="Maximum matching events to print")

    tui_parser = subparsers.add_parser("tui", help="Open the interactive trace browser")
    tui_parser.add_argument("trace", help="Trace file name or path")

    web_parser = subparsers.add_parser("web", help="Open the web UI trace browser")
    web_parser.add_argument("trace", nargs="?", help="Trace file name or path")
    web_parser.add_argument("--host", default="127.0.0.1", help="Host to bind the Flask server")
    web_parser.add_argument("--port", type=int, default=5000, help="Port to bind the Flask server")

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    if args.command == "list":
        for path in resolve_trace_paths(args.traces_dir, args.pattern):
            print(path)
        return 0

    if args.command == "summary":
        paths = [resolve_trace_path(args.trace, args.traces_dir)] if args.trace else list_all_traces(args.traces_dir)
        if not paths:
            raise SystemExit(f"no trace files found under {args.traces_dir}")
        for index, path in enumerate(paths):
            if index:
                print()
            print(render_summary(path, top=args.top))
        return 0

    if args.command == "tail":
        path = resolve_trace_path(args.trace, args.traces_dir)
        summary = summarize_trace(path, tail_size=args.lines)
        for event in summary.last_events:
            print(json.dumps(event, ensure_ascii=True))
        return 0

    if args.command == "find":
        path = resolve_trace_path(args.trace, args.traces_dir)
        matches = 0
        with iter_trace_events(path) as events:
            for event in events:
                if not matches_event(
                    event,
                    kind=args.kind,
                    module=args.module,
                    function=args.function,
                    opcode=args.opcode,
                    effect=args.effect,
                ):
                    continue
                print(json.dumps(event, ensure_ascii=True))
                matches += 1
                if matches >= args.limit:
                    break
        return 0

    if args.command == "tui":
        return run_tui(args.trace, args.traces_dir)

    if args.command == "web":
        return run_web(args.trace, args.traces_dir, host=args.host, port=args.port)

    raise SystemExit(f"unknown command: {args.command}")


def render_summary(path: Path, *, top: int) -> str:
    summary = summarize_trace(path)
    lines = [
        f"trace: {path}",
        f"version: {summary.version}",
        f"events: {summary.total_events}",
        f"frames: open={summary.open_frames} close={summary.close_frames} max_depth={summary.max_depth}",
        "event kinds:",
        *format_counter(summary.event_counts, top=None),
        "effect kinds:",
        *format_counter(summary.effect_counts, top=top),
        "top instructions:",
        *format_counter(summary.instruction_counts, top=top),
        "top frames:",
        *format_counter(summary.frame_counts, top=top),
        "top frame gas deltas:",
        *format_counter(summary.frame_gas_spent, top=top),
        "write locations:",
        *format_counter(summary.write_locations, top=top),
    ]
    return "\n".join(lines)


def format_counter(counter: dict[str, int], *, top: int | None) -> list[str]:
    if not counter:
        return ["  <none>"]
    items = list(counter.items())
    items.sort(key=lambda item: (-item[1], item[0]))
    if top is not None:
        items = items[:top]
    return [f"  {name}: {count}" for name, count in items]


def matches_event(
    event: dict,
    *,
    kind: str | None,
    module: str | None,
    function: str | None,
    opcode: str | None,
    effect: str | None,
) -> bool:
    event_name = event_kind(event)
    body = event_body(event)

    if kind and event_name != kind:
        return False

    if module or function:
        if event_name != "OpenFrame":
            return False
        frame = body["frame"]
        if module and frame.get("module", {}).get("name") != module:
            return False
        if function and frame.get("function_name") != function:
            return False

    if opcode:
        if event_name != "Instruction":
            return False
        if body.get("instruction") != opcode:
            return False

    if effect:
        if event_name != "Effect":
            return False
        if next(iter(body)) != effect:
            return False

    return True
