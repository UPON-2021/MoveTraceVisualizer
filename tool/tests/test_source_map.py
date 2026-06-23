from __future__ import annotations

import json
from pathlib import Path

from trace_debugger.model import build_trace_index
from trace_debugger.source_map import DebugInfoIndex


def write_trace(path: Path, events: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(event, ensure_ascii=True) for event in events) + "\n",
        encoding="utf-8",
    )


def test_debug_info_index_resolves_function_and_pc_snippets(tmp_path: Path) -> None:
    project_root = tmp_path / "repo"
    source_dir = project_root / "sources"
    debug_dir = project_root / "build" / "sample_pkg" / "debug_info"
    source_dir.mkdir(parents=True)
    debug_dir.mkdir(parents=True)

    source_path = source_dir / "sample.move"
    source_text = """module sample::sample {
    public fun helper(value: u64): u64 {
        let doubled = value + value;
        doubled
    }
}
"""
    source_path.write_text(source_text, encoding="utf-8")

    function_start = source_text.index("public fun helper")
    function_end = source_text.index("    }\n") + len("    }\n")
    definition_start = function_start
    definition_end = function_start + len("public fun helper")
    pc_start = source_text.index("        let doubled = value + value;")
    pc_end = pc_start + len("        let doubled = value + value;")

    debug_payload = {
        "version": 1,
        "from_file_path": str(source_path),
        "definition_location": {"file_hash": "x", "start": 0, "end": 0},
        "module_name": ["0x0", "sample"],
        "struct_map": {},
        "enum_map": {},
        "constant_map": {},
        "function_map": {
            "7": {
                "location": {"file_hash": "x", "start": function_start, "end": function_end},
                "definition_location": {"file_hash": "x", "start": definition_start, "end": definition_end},
                "type_parameters": [],
                "parameters": [["value#0#0", {"file_hash": "x", "start": source_text.index("value: u64"), "end": source_text.index("value: u64") + len("value")}]],
                "returns": [],
                "locals": [["doubled#1#0", {"file_hash": "x", "start": source_text.index("doubled ="), "end": source_text.index("doubled =") + len("doubled")}]],
                "nops": {},
                "labels": {"0": 0},
                "code_map": {
                    "0": {"file_hash": "x", "start": pc_start, "end": pc_end},
                },
                "is_native": False,
            }
        },
    }
    (debug_dir / "sample.json").write_text(json.dumps(debug_payload), encoding="utf-8")

    trace_path = project_root / "traces" / "sample.json"
    trace_path.parent.mkdir()
    write_trace(
        trace_path,
        [
            {"version": 3},
            {
                "OpenFrame": {
                    "frame": {
                        "frame_id": 0,
                        "function_name": "helper",
                        "module": {"name": "sample", "address": "0x0"},
                        "binary_member_index": 7,
                    },
                    "gas_left": 100,
                }
            },
            {"Instruction": {"instruction": "MOVE_LOC", "pc": 0}},
            {"Effect": {"Read": {"location": {"Local": [0, 0]}}}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    index = build_trace_index(trace_path)
    frame = index.frames[0]
    event = index.events[2]
    read_event = index.events[3]

    debug_index = DebugInfoIndex(project_root)
    function_info = debug_index.lookup_frame(frame)
    assert function_info is not None
    assert function_info.path == source_path
    assert function_info.function_index == 7

    frame_snippet = debug_index.snippet_for_frame(frame)
    assert frame_snippet is not None
    assert frame_snippet.highlighted_line == 2
    assert any("public fun helper" in line.text for line in frame_snippet.lines)

    event_snippet = debug_index.snippet_for_event(frame, event)
    assert event_snippet is not None
    assert event_snippet.highlighted_line == 3
    assert any("let doubled = value + value;" in line.text for line in event_snippet.lines)
    assert event_snippet.primary_span is not None

    read_snippet = debug_index.snippet_for_event(frame, read_event)
    assert read_snippet is not None
    assert read_snippet.secondary_spans
    assert read_snippet.secondary_spans[0].label == "value#0#0"
