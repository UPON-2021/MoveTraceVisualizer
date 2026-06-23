from __future__ import annotations

import json
from pathlib import Path

import pytest

from textual.containers import Horizontal, Vertical, VerticalScroll

from trace_debugger.tui import TraceTUI


def write_trace(path: Path, events: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(event, ensure_ascii=True) for event in events) + "\n",
        encoding="utf-8",
    )


def runtime_scalar(type_name: str, value):
    return {"RuntimeValue": {"value": {"type": type_name, "value": value}}}


def runtime_struct(address: str, module: str, name: str, fields: list[list]):
    return {
        "RuntimeValue": {
            "value": {
                "type": "Struct",
                "value": {
                    "type_": {
                        "address": address,
                        "module": module,
                        "name": name,
                        "type_args": [],
                    },
                    "fields": fields,
                },
            }
        }
    }


def sample_trace_events() -> list[dict]:
    address = "0000000000000000000000000000000000000000000000000000000000000000"
    return [
        {"version": 3},
        {
            "OpenFrame": {
                "frame": {
                    "frame_id": 0,
                    "function_name": "entry",
                    "module": {
                        "name": "sample",
                        "address": address,
                    },
                },
                "gas_left": 100,
            }
        },
        {"Instruction": {"instruction": "LD_U64", "pc": 0}},
        {"Effect": {"Push": runtime_scalar("U64", 7)}},
        {
            "OpenFrame": {
                "frame": {
                    "frame_id": 1,
                    "function_name": "helper",
                    "module": {
                        "name": "sample",
                        "address": address,
                    },
                    "parameters": [
                        runtime_struct(
                            address,
                            "outer",
                            "Outer",
                            [
                                ["count", {"type": "U64", "value": 7}],
                                [
                                    "inner",
                                    {
                                        "type": "Struct",
                                        "value": {
                                            "type_": {
                                                "address": address,
                                                "module": "inner",
                                                "name": "Inner",
                                                "type_args": [],
                                            },
                                            "fields": [["flag", {"type": "Bool", "value": True}]],
                                        },
                                    },
                                ],
                            ],
                        )
                    ],
                },
                "gas_left": 95,
            }
        },
        {"Instruction": {"instruction": "CALL", "pc": 1}},
        {"Effect": {"Write": {"location": {"Local": [1, 0]}}}},
        {
            "CloseFrame": {
                "frame_id": 1,
                "gas_left": 90,
                "return_": [
                    runtime_struct(
                        address,
                        "result",
                        "Result",
                        [
                            ["ok", {"type": "Bool", "value": True}],
                            [
                                "payload",
                                {
                                    "type": "Struct",
                                    "value": {
                                        "type_": {
                                            "address": address,
                                            "module": "decimal",
                                            "name": "Decimal",
                                            "type_args": [],
                                        },
                                        "fields": [
                                            [
                                                "value",
                                                {"type": "U256", "value": [1, 0, 0, 0]},
                                            ]
                                        ],
                                    },
                                },
                            ],
                        ],
                    )
                ],
            }
        },
        {"Instruction": {"instruction": "RET", "pc": 2}},
        {"CloseFrame": {"frame_id": 0, "gas_left": 80}},
    ]


@pytest.mark.asyncio
async def test_tui_starts_in_tree_only_mode(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.event_panel_visible is False
        assert app.query_one("#tree-page", Vertical).display is True
        assert app.query_one("#split-page", Horizontal).display is False


@pytest.mark.asyncio
async def test_tui_double_click_opens_event_panel(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()

        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.event_panel_visible is True
        assert app.selected_frame_id == 1
        assert app.top_view_mode == "events"
        assert len(app.current_event_rows) == 2
        assert app.query_one("#tree-page", Vertical).display is False
        assert app.query_one("#split-page", Horizontal).display is True
        assert app.query_one("#top-events-pane", Vertical).display is True

        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert "frame 1: sample::helper" in rendered


@pytest.mark.asyncio
async def test_tui_close_button_hides_event_panel(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.event_panel_visible is True

        await pilot.click("#close-events")
        await pilot.pause()

        assert app.event_panel_visible is False
        assert app.query_one("#tree-page", Vertical).display is True
        assert app.query_one("#split-page", Horizontal).display is False


@pytest.mark.asyncio
async def test_tui_event_panel_filters_and_updates_detail(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert len(app.current_event_rows) == 2

        search = app.query_one("#search")
        search.value = "write"
        await pilot.pause()
        assert len(app.current_event_rows) == 1

        search.value = ""
        await pilot.pause()
        assert len(app.current_event_rows) == 2

        table = app.query_one("#event-table")
        table.move_cursor(row=1, column=0)
        await pilot.press("enter")
        await pilot.pause()

        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert '"Write"' in rendered


@pytest.mark.asyncio
async def test_tui_pretty_detail_view_shows_formatted_frame_data(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        await pilot.click("#detail-pretty-toggle")
        await pilot.pause()

        assert app.detail_view_mode == "pretty"
        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert "Frame Object" in rendered
        assert "frame_path:" in rendered
        assert "0000000000000000000000000000000000000000000000000000000000000000::sample::helper" in rendered
        assert "function_name:" in rendered
        assert "Input" in rendered
        assert "Output" in rendered
        assert "╭─ type" in rendered
        assert "├─ fields" in rendered
        assert "0000000000000000000000000000000000000000000000000000000000000000::outer::Outer" in rendered
        assert "0000000000000000000000000000000000000000000000000000000000000000::result::Result" in rendered
        assert "0000000000000000000000000000000000000000000000000000000000000000::decimal::Decimal" in rendered
        assert "payload:" in rendered


@pytest.mark.asyncio
async def test_tui_pretty_detail_shows_source_snippet(tmp_path: Path) -> None:
    project_root = tmp_path / "repo"
    source_dir = project_root / "sources"
    debug_dir = project_root / "build" / "sample_pkg" / "debug_info"
    traces_dir = project_root / "traces"
    source_dir.mkdir(parents=True)
    debug_dir.mkdir(parents=True)
    traces_dir.mkdir()

    source_path = source_dir / "sample.move"
    source_text = """module sample::sample {
    public fun helper(): u64 {
        7
    }
}
"""
    source_path.write_text(source_text, encoding="utf-8")
    function_start = source_text.index("public fun helper")
    function_end = source_text.index("    }\n") + len("    }\n")
    definition_end = function_start + len("public fun helper")
    pc_start = source_text.index("        7")
    pc_end = pc_start + len("        7")
    (debug_dir / "sample.json").write_text(
        json.dumps(
            {
                "version": 1,
                "from_file_path": str(source_path),
                "definition_location": {"file_hash": "x", "start": 0, "end": 0},
                "module_name": ["0x0", "sample"],
                "struct_map": {},
                "enum_map": {},
                "constant_map": {},
                "function_map": {
                    "3": {
                        "location": {"file_hash": "x", "start": function_start, "end": function_end},
                        "definition_location": {"file_hash": "x", "start": function_start, "end": definition_end},
                        "type_parameters": [],
                        "parameters": [],
                        "returns": [],
                        "locals": [],
                        "nops": {},
                        "labels": {"0": 0},
                        "code_map": {"0": {"file_hash": "x", "start": pc_start, "end": pc_end}},
                        "is_native": False,
                    }
                },
            }
        ),
        encoding="utf-8",
    )

    trace_path = traces_dir / "sample.json"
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
                        "binary_member_index": 3,
                    },
                    "gas_left": 100,
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    app = TraceTUI(trace_path, project_root=project_root)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()
        await pilot.click("#top-view-source")
        await pilot.pause()

        assert app.top_view_mode == "source"
        assert app.query_one("#top-events-pane", Vertical).display is False
        top_code = app.query_one("#top-source-content")
        rendered = str(top_code.visual)
        assert str(source_path) in rendered
        assert "public fun helper" in rendered
        assert ">   3         7" in rendered

        await pilot.click("#detail-pretty-toggle")
        await pilot.pause()
        detail = app.query_one("#detail-content")
        detail_rendered = str(detail.visual)
        assert "Source" not in detail_rendered


@pytest.mark.asyncio
async def test_tui_top_pane_can_switch_to_bytecode(tmp_path: Path) -> None:
    project_root = tmp_path / "repo"
    disassembly_dir = project_root / "build" / "sample_pkg" / "disassembly"
    traces_dir = project_root / "traces"
    disassembly_dir.mkdir(parents=True)
    traces_dir.mkdir(parents=True)

    bytecode_path = disassembly_dir / "sample.mvb"
    bytecode_text = """module 0x0.sample {
public fun helper(): u64 {
B0:
\t0: LdU64(7)
\t1: Ret
}
}
"""
    bytecode_path.write_text(bytecode_text, encoding="utf-8")
    function_start = bytecode_text.index("public fun helper")
    function_end = bytecode_text.index("}\n}") + 2
    definition_end = function_start + len("helper")
    pc_start = bytecode_text.index("\t0: LdU64(7)")
    pc_end = pc_start + len("\t0: LdU64(7)")
    (disassembly_dir / "sample.json").write_text(
        json.dumps(
            {
                "version": 1,
                "from_file_path": str(bytecode_path),
                "definition_location": {"file_hash": "x", "start": 0, "end": 0},
                "module_name": ["0x0", "sample"],
                "struct_map": {},
                "enum_map": {},
                "constant_map": {},
                "function_map": {
                    "3": {
                        "location": {"file_hash": "x", "start": function_start, "end": function_end},
                        "definition_location": {"file_hash": "x", "start": function_start, "end": definition_end},
                        "type_parameters": [],
                        "parameters": [],
                        "returns": [],
                        "locals": [],
                        "nops": {},
                        "labels": {"0": 0},
                        "code_map": {"0": {"file_hash": "x", "start": pc_start, "end": pc_end}},
                        "is_native": False,
                    }
                },
            }
        ),
        encoding="utf-8",
    )

    trace_path = traces_dir / "sample.json"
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
                        "binary_member_index": 3,
                    },
                    "gas_left": 100,
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    app = TraceTUI(trace_path, project_root=project_root)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()
        await pilot.click("#top-view-bytecode")
        await pilot.pause()

        assert app.top_view_mode == "bytecode"
        rendered = str(app.query_one("#top-bytecode-content").visual)
        assert str(bytecode_path) in rendered
        assert "LdU64(7)" in rendered


@pytest.mark.asyncio
async def test_tui_bytecode_and_source_keep_independent_scroll_positions(tmp_path: Path) -> None:
    project_root = tmp_path / "repo"
    source_dir = project_root / "sources"
    debug_dir = project_root / "build" / "sample_pkg" / "debug_info"
    disassembly_dir = project_root / "build" / "sample_pkg" / "disassembly"
    traces_dir = project_root / "traces"
    source_dir.mkdir(parents=True)
    debug_dir.mkdir(parents=True)
    disassembly_dir.mkdir(parents=True)
    traces_dir.mkdir()

    source_body = "\n".join(f"        let x{i} = {i};" for i in range(80))
    source_text = f"""module sample::sample {{
    public fun helper(): u64 {{
{source_body}
        7
    }}
}}
"""
    source_path = source_dir / "sample.move"
    source_path.write_text(source_text, encoding="utf-8")
    function_start = source_text.index("public fun helper")
    function_end = source_text.rindex("    }\n") + len("    }\n")
    definition_end = function_start + len("public fun helper")
    pc_start = source_text.rindex("        7")
    pc_end = pc_start + len("        7")
    (debug_dir / "sample.json").write_text(
        json.dumps(
            {
                "version": 1,
                "from_file_path": str(source_path),
                "definition_location": {"file_hash": "x", "start": 0, "end": 0},
                "module_name": ["0x0", "sample"],
                "struct_map": {},
                "enum_map": {},
                "constant_map": {},
                "function_map": {
                    "3": {
                        "location": {"file_hash": "x", "start": function_start, "end": function_end},
                        "definition_location": {"file_hash": "x", "start": function_start, "end": definition_end},
                        "type_parameters": [],
                        "parameters": [],
                        "returns": [],
                        "locals": [],
                        "nops": {},
                        "labels": {"0": 0},
                        "code_map": {"0": {"file_hash": "x", "start": pc_start, "end": pc_end}},
                        "is_native": False,
                    }
                },
            }
        ),
        encoding="utf-8",
    )

    bytecode_lines = "\n".join(f"\t{i}: LdU64({i})" for i in range(120))
    bytecode_text = f"""module 0x0.sample {{
public fun helper(): u64 {{
B0:
{bytecode_lines}
\t121: Ret
}}
}}
"""
    bytecode_path = disassembly_dir / "sample.mvb"
    bytecode_path.write_text(bytecode_text, encoding="utf-8")
    bytecode_function_start = bytecode_text.index("public fun helper")
    bytecode_function_end = bytecode_text.index("}\n}") + 2
    bytecode_definition_end = bytecode_function_start + len("helper")
    bytecode_pc_start = bytecode_text.index("\t0: LdU64(0)")
    bytecode_pc_end = bytecode_pc_start + len("\t0: LdU64(0)")
    (disassembly_dir / "sample.json").write_text(
        json.dumps(
            {
                "version": 1,
                "from_file_path": str(bytecode_path),
                "definition_location": {"file_hash": "x", "start": 0, "end": 0},
                "module_name": ["0x0", "sample"],
                "struct_map": {},
                "enum_map": {},
                "constant_map": {},
                "function_map": {
                    "3": {
                        "location": {
                            "file_hash": "x",
                            "start": bytecode_function_start,
                            "end": bytecode_function_end,
                        },
                        "definition_location": {
                            "file_hash": "x",
                            "start": bytecode_function_start,
                            "end": bytecode_definition_end,
                        },
                        "type_parameters": [],
                        "parameters": [],
                        "returns": [],
                        "locals": [],
                        "nops": {},
                        "labels": {"0": 0},
                        "code_map": {"0": {"file_hash": "x", "start": bytecode_pc_start, "end": bytecode_pc_end}},
                        "is_native": False,
                    }
                },
            }
        ),
        encoding="utf-8",
    )

    trace_path = traces_dir / "sample.json"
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
                        "binary_member_index": 3,
                    },
                    "gas_left": 100,
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    app = TraceTUI(trace_path, project_root=project_root)
    async with app.run_test(size=(140, 35)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()

        await pilot.click("#top-view-bytecode")
        await pilot.pause()
        bytecode_pane = app.query_one("#top-bytecode-pane", VerticalScroll)
        assert bytecode_pane.max_scroll_y > 0
        await pilot.click("#top-bytecode-pane", offset=(5, 5))
        await pilot.press("pagedown")
        await pilot.pause()
        bytecode_scroll = bytecode_pane.scroll_y
        assert bytecode_scroll > 0

        await pilot.click("#top-view-source")
        await pilot.pause()
        source_pane = app.query_one("#top-source-pane", VerticalScroll)
        assert source_pane.scroll_y == 0
        assert source_pane.max_scroll_y > 0
        await pilot.click("#top-source-pane", offset=(5, 5))
        await pilot.press("pagedown")
        await pilot.pause()
        source_scroll = source_pane.scroll_y
        assert source_scroll > 0

        await pilot.click("#top-view-bytecode")
        await pilot.pause()
        assert bytecode_pane.scroll_y == bytecode_scroll

        await pilot.click("#top-view-source")
        await pilot.pause()
        assert source_pane.scroll_y == source_scroll


@pytest.mark.asyncio
async def test_tui_can_switch_back_to_raw_detail_view(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        await pilot.click("#detail-pretty-toggle")
        await pilot.pause()
        await pilot.click("#detail-raw-toggle")
        await pilot.pause()

        assert app.detail_view_mode == "raw"
        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert "frame 1: sample::helper" in rendered
        assert "open event:" in rendered


@pytest.mark.asyncio
async def test_tui_detail_pane_is_scrollable_for_long_content(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    huge_payload = {"blob": "x" * 12000}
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
                }
            },
            {"Effect": {"Push": huge_payload}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 40)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()

        detail_container = app.query_one("#detail-pane", VerticalScroll)
        assert detail_container.max_scroll_y > 0

        before = detail_container.scroll_y
        await pilot.click("#detail-pane", offset=(5, 5))
        await pilot.press("pagedown")
        await pilot.pause()

        assert detail_container.scroll_y > before


@pytest.mark.asyncio
async def test_tui_split_handle_resizes_frame_tree_width(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        left_pane = app.query_one("#split-left-pane", Vertical)
        before = app.split_left_width

        await pilot.mouse_down("#split-resize-handle", offset=(0, 5))
        await pilot.hover("#split-resize-handle", offset=(12, 5))
        await pilot.mouse_up("#split-resize-handle", offset=(12, 5))
        await pilot.pause()

        assert app.split_left_width != before
        assert app.split_left_width > before
        assert left_pane.styles.width is not None
        assert int(left_pane.styles.width.value) == app.split_left_width


@pytest.mark.asyncio
async def test_tui_pretty_detail_width_tracks_detail_pane_width(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()
        await pilot.click("#detail-pretty-toggle")
        await pilot.pause()

        detail_content = app.query_one("#detail-content")
        before_width = detail_content.region.width
        before_rendered = str(detail_content.visual).splitlines()[0]

        await pilot.mouse_down("#split-resize-handle", offset=(0, 5))
        await pilot.hover("#split-resize-handle", offset=(20, 5))
        await pilot.mouse_up("#split-resize-handle", offset=(20, 5))
        await pilot.pause()

        after_width = detail_content.region.width
        after_rendered = str(detail_content.visual).splitlines()[0]

        assert after_width != before_width
        assert len(after_rendered) != len(before_rendered)


@pytest.mark.asyncio
async def test_tui_vertical_resize_handle_resizes_top_and_bottom_panes(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        top_events = app.query_one("#top-events-pane", Vertical)
        detail_pane = app.query_one("#detail-pane", VerticalScroll)
        before_top = app.top_pane_height
        before_detail_height = int(detail_pane.styles.height.value)

        await pilot.mouse_down("#vertical-resize-handle", offset=(5, 0))
        await pilot.hover("#vertical-resize-handle", offset=(5, 2))
        await pilot.mouse_up("#vertical-resize-handle", offset=(5, 2))
        await pilot.pause()

        after_top = app.top_pane_height
        after_detail_height = int(detail_pane.styles.height.value)

        assert after_top != before_top
        assert after_detail_height != before_detail_height
        assert top_events.styles.height is not None
        assert int(top_events.styles.height.value) == app.top_pane_height


@pytest.mark.asyncio
async def test_tui_debug_next_and_back_follow_global_event_order(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert app.selected_event_index == 5

        await pilot.click("#debug-next")
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert app.selected_event_index == 6

        await pilot.click("#debug-back")
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert app.selected_event_index == 5


@pytest.mark.asyncio
async def test_tui_debug_step_out_moves_to_parent_frame(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert app.selected_event_index == 5

        await pilot.click("#debug-step-out")
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 8


@pytest.mark.asyncio
async def test_tui_debug_step_over_stays_in_same_frame(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 2

        await pilot.click("#debug-step-over")
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 8


@pytest.mark.asyncio
async def test_tui_debug_step_over_inside_child_frame_steps_out_when_no_later_instruction_exists(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert app.selected_event_index == 5

        await pilot.click("#debug-step-over")
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 8


@pytest.mark.asyncio
async def test_tui_debug_step_into_advances_visible_timeline(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 2

        await pilot.click("#debug-step-into")
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 3


@pytest.mark.asyncio
async def test_tui_debug_shortcuts_work_from_selected_event(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        table = app.query_one("#event-table")
        table.move_cursor(row=1, column=0)
        await pilot.press("enter")
        await pilot.pause()

        assert app.selected_event_index == 6

        await pilot.press("u")
        await pilot.pause()
        assert app.selected_frame_id == 0
        assert app.selected_event_index == 8

        await pilot.press("[")
        await pilot.pause()
        assert app.selected_frame_id == 1
        assert app.selected_event_index == 6


@pytest.mark.asyncio
async def test_tui_can_toggle_breakpoint_and_run_to_it(tmp_path: Path) -> None:
    trace_path = tmp_path / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = TraceTUI(trace_path)
    async with app.run_test(size=(160, 50)) as pilot:
        await pilot.pause()
        await pilot.double_click("#frame-tree", offset=(3, 0))
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 2
        assert app.breakpoints == set()

        table = app.query_one("#event-table")
        table.move_cursor(row=1, column=0)
        await pilot.press("enter")
        await pilot.pause()

        assert app.selected_event_index == 3

        await pilot.press("b")
        await pilot.pause()

        assert app.breakpoints == {3}

        table_rendered = str(table)
        assert app.query_one("#debug-run-to-breakpoint",).disabled is True

        table.move_cursor(row=0, column=0)
        await pilot.press("enter")
        await pilot.pause()

        assert app.selected_event_index == 2
        assert app.query_one("#debug-run-to-breakpoint").disabled is False

        await pilot.press("r")
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert app.selected_event_index == 3

        await pilot.press("b")
        await pilot.pause()

        assert app.breakpoints == set()
        assert app.query_one("#debug-run-to-breakpoint").disabled is True
