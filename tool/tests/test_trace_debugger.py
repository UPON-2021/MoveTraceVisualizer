from __future__ import annotations

import json
from pathlib import Path

from trace_debugger.analyzer import summarize_trace
from trace_debugger.cli import matches_event
from trace_debugger.parser import iter_trace_events


def write_trace(path: Path, events: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(event, ensure_ascii=True) for event in events) + "\n",
        encoding="utf-8",
    )


def test_summarize_trace_counts_events(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(
        trace_path,
        [
            {"version": 3},
            {
                "OpenFrame": {
                    "frame": {
                        "frame_id": 0,
                        "function_name": "entry",
                        "module": {"name": "sample"},
                    },
                    "gas_left": 100,
                },
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"Effect": {"Push": {"RuntimeValue": {"value": {"type": "U64", "value": 7}}}}},
            {"Instruction": {"instruction": "ST_LOC", "pc": 1}},
            {"Effect": {"Write": {"location": {"Local": [0, 0]}}}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 91}},
        ],
    )

    summary = summarize_trace(trace_path, tail_size=3)

    assert summary.version == 3
    assert summary.total_events == 7
    assert summary.event_counts["Instruction"] == 2
    assert summary.effect_counts["Push"] == 1
    assert summary.effect_counts["Write"] == 1
    assert summary.frame_counts["sample::entry"] == 1
    assert summary.frame_gas_spent["sample::entry"] == 9
    assert summary.write_locations["Local[0,0]"] == 1
    assert summary.max_depth == 1
    assert len(summary.last_events) == 3


def test_iter_trace_events_rejects_invalid_shape(tmp_path: Path) -> None:
    trace_path = tmp_path / "bad.json"
    trace_path.write_text('{"a":1,"b":2}\n', encoding="utf-8")

    with iter_trace_events(trace_path) as events:
        try:
            list(events)
        except ValueError as exc:
            assert "single-key JSON object" in str(exc)
        else:
            raise AssertionError("expected ValueError")


def test_matches_event_filters_open_frame() -> None:
    event = {
        "OpenFrame": {
            "frame": {
                "frame_id": 2,
                "function_name": "from_u64",
                "module": {"name": "decimal"},
            }
        }
    }

    assert matches_event(
        event,
        kind="OpenFrame",
        module="decimal",
        function="from_u64",
        opcode=None,
        effect=None,
    )
    assert not matches_event(
        event,
        kind="OpenFrame",
        module="agg_price",
        function="from_u64",
        opcode=None,
        effect=None,
    )


def test_format_nested_write_locations(tmp_path: Path) -> None:
    trace_path = tmp_path / "nested.json"
    write_trace(
        trace_path,
        [
            {"version": 3},
            {
                "Effect": {
                    "Write": {
                        "location": {
                            "Indexed": [
                                {"Indexed": [{"Local": [0, 27]}, 9]},
                                0,
                            ]
                        }
                    }
                }
            },
        ],
    )

    summary = summarize_trace(trace_path)

    assert summary.write_locations["Indexed[Indexed[Local[0,27],9],0]"] == 1
