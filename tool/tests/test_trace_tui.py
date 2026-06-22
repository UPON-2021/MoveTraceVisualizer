from __future__ import annotations

import json
from pathlib import Path

import pytest

from textual.containers import VerticalScroll

from trace_debugger.tui import TraceTUI


def write_trace(path: Path, events: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(event, ensure_ascii=True) for event in events) + "\n",
        encoding="utf-8",
    )


@pytest.mark.asyncio
async def test_tui_loads_frames_and_filters_events(tmp_path: Path) -> None:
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
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"Effect": {"Push": {"RuntimeValue": {"value": {"type": "U64", "value": 7}}}}},
            {
                "OpenFrame": {
                    "frame": {
                        "frame_id": 1,
                        "function_name": "helper",
                        "module": {"name": "sample"},
                    },
                    "gas_left": 95,
                }
            },
            {"Instruction": {"instruction": "CALL", "pc": 1}},
            {"Effect": {"Write": {"location": {"Local": [1, 0]}}}},
            {"CloseFrame": {"frame_id": 1, "gas_left": 90}},
            {"Instruction": {"instruction": "RET", "pc": 2}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 80}},
        ],
    )

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()

        assert app.selected_frame_id == 0
        assert len(app.current_event_rows) == 3

        search = app.query_one("#search")
        search.value = "ret"
        await pilot.pause()
        assert len(app.current_event_rows) == 1

        search.value = ""
        await pilot.pause()
        assert len(app.current_event_rows) == 3

        tree = app.query_one("#frame-tree")
        helper_node = tree.root.children[0].children[0]
        tree.select_node(helper_node)
        await pilot.pause()

        assert app.selected_frame_id == 1
        assert len(app.current_event_rows) == 2

        table = app.query_one("#event-table")
        table.move_cursor(row=1, column=0)
        await pilot.press("enter")
        await pilot.pause()

        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert "frame 1: sample::helper" in rendered
        assert '"Write"' in rendered


@pytest.mark.asyncio
async def test_tui_mouse_click_selects_event_table(tmp_path: Path) -> None:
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
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {"Effect": {"Push": {"RuntimeValue": {"value": {"type": "U64", "value": 7}}}}},
            {"Instruction": {"instruction": "RET", "pc": 1}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 90}},
        ],
    )

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 50)) as pilot:
        await pilot.pause()
        assert len(app.current_event_rows) == 3

        await pilot.click("#event-table", offset=(10, 3))
        await pilot.pause()

        assert app.selected_event_index is not None
        detail = app.query_one("#detail-content")
        rendered = str(detail.visual)
        assert "selected event #" in rendered


@pytest.mark.asyncio
async def test_tui_mouse_click_selects_child_frame(tmp_path: Path) -> None:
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
                }
            },
            {"Instruction": {"instruction": "LD_U64", "pc": 0}},
            {
                "OpenFrame": {
                    "frame": {
                        "frame_id": 1,
                        "function_name": "helper",
                        "module": {"name": "sample"},
                    },
                    "gas_left": 95,
                }
            },
            {"Instruction": {"instruction": "CALL", "pc": 1}},
            {"CloseFrame": {"frame_id": 1, "gas_left": 90}},
            {"CloseFrame": {"frame_id": 0, "gas_left": 80}},
        ],
    )

    app = TraceTUI(trace_path)
    async with app.run_test(size=(140, 40)) as pilot:
        await pilot.pause()
        assert app.selected_frame_id == 0

        await pilot.click("#frame-tree", offset=(3, 1))
        await pilot.pause()

        assert app.selected_frame_id == 1
        detail = app.query_one("#detail-content")
        assert "frame 1: sample::helper" in str(detail.visual)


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

        detail_container = app.query_one("#detail-pane", VerticalScroll)
        assert detail_container.max_scroll_y > 0

        before = detail_container.scroll_y
        await pilot.click("#detail-pane", offset=(5, 5))
        await pilot.press("pagedown")
        await pilot.pause()

        assert detail_container.scroll_y > before
