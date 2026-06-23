from __future__ import annotations

import json
import textwrap
from pathlib import Path

from textual import events
from textual.app import App, ComposeResult
from textual.geometry import clamp
from textual.containers import Horizontal, Vertical, VerticalScroll
from textual.reactive import reactive
from textual.widget import Widget
from textual.widgets import Button, DataTable, Footer, Header, Input, Static, Tree

from trace_debugger.model import (
    TraceIndex,
    build_trace_index,
    event_search_text,
    frame_display_path,
    frame_label,
    summarize_event,
)
from trace_debugger.paths import resolve_trace_path
from trace_debugger.source_map import DebugInfoIndex, RenderedSourceSnippet


class PaneResizeHandle(Widget):
    DEFAULT_CSS = """
    PaneResizeHandle {
        width: 1;
        min-width: 1;
        background: $surface;
    }

    PaneResizeHandle.-dragging {
        background: $accent;
    }
    """

    def on_mouse_down(self, event: events.MouseDown) -> None:
        self.capture_mouse()
        self.add_class("-dragging")
        self.post_message(ResizeDragStarted(self, event.screen_x or 0))
        event.stop()

    def on_mouse_move(self, event: events.MouseMove) -> None:
        if self.has_class("-dragging"):
            self.post_message(ResizeDragged(self, event.screen_x or 0))
            event.stop()

    def on_mouse_up(self, event: events.MouseUp) -> None:
        if self.has_class("-dragging"):
            self.release_mouse()
            self.remove_class("-dragging")
            self.post_message(ResizeDragEnded(self, event.screen_x or 0))
            event.stop()


class ResizeDragStarted(events.Message):
    def __init__(self, sender: Widget, screen_x: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_x = screen_x


class ResizeDragged(events.Message):
    def __init__(self, sender: Widget, screen_x: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_x = screen_x


class ResizeDragEnded(events.Message):
    def __init__(self, sender: Widget, screen_x: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_x = screen_x


class HorizontalResizeHandle(Widget):
    DEFAULT_CSS = """
    HorizontalResizeHandle {
        height: 1;
        min-height: 1;
        background: $surface;
    }

    HorizontalResizeHandle.-dragging {
        background: $accent;
    }
    """

    def on_mouse_down(self, event: events.MouseDown) -> None:
        self.capture_mouse()
        self.add_class("-dragging")
        self.post_message(VerticalResizeDragStarted(self, event.screen_y or 0))
        event.stop()

    def on_mouse_move(self, event: events.MouseMove) -> None:
        if self.has_class("-dragging"):
            self.post_message(VerticalResizeDragged(self, event.screen_y or 0))
            event.stop()

    def on_mouse_up(self, event: events.MouseUp) -> None:
        if self.has_class("-dragging"):
            self.release_mouse()
            self.remove_class("-dragging")
            self.post_message(VerticalResizeDragEnded(self, event.screen_y or 0))
            event.stop()


class VerticalResizeDragStarted(events.Message):
    def __init__(self, sender: Widget, screen_y: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_y = screen_y


class VerticalResizeDragged(events.Message):
    def __init__(self, sender: Widget, screen_y: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_y = screen_y


class VerticalResizeDragEnded(events.Message):
    def __init__(self, sender: Widget, screen_y: float) -> None:
        super().__init__()
        self.sender = sender
        self.screen_y = screen_y


class TraceTUI(App[None]):
    CSS = """
    Screen {
        layout: vertical;
    }

    #body {
        height: 1fr;
    }

    #left-pane {
        width: 1fr;
        min-width: 28;
    }

    #tree-page,
    #split-page {
        height: 1fr;
    }

    #tree-page {
        border: solid $panel;
    }

    #split-left-pane {
        width: 34;
        min-width: 28;
        border: solid $panel;
    }

    #split-resize-handle {
        height: 1fr;
    }

    #right-pane,
    #split-right-pane {
        width: 1fr;
    }

    #split-right-pane {
        border: solid $panel;
        padding: 0 0 0 1;
    }

    #frame-tree {
        height: 1fr;
    }

    #split-frame-tree {
        height: 1fr;
    }

    #event-table {
        height: 1fr;
        border: solid $panel;
    }

    #top-pane-toolbar {
        height: 3;
        margin: 0 0 1 0;
    }

    #top-view-events,
    #top-view-bytecode,
    #top-view-source {
        width: 14;
        margin: 0 1 0 0;
    }

    #top-events-pane,
    #top-code-pane {
        height: 1fr;
    }

    #top-code-pane {
        border: solid $panel;
    }

    #top-code-content {
        width: 100%;
    }

    #vertical-resize-handle {
        width: 1fr;
    }

    #detail-pane {
        height: 16;
        border: solid $panel;
    }

    #detail-toolbar {
        height: 3;
        margin: 0 0 1 0;
    }

    #detail-raw-toggle,
    #detail-pretty-toggle {
        width: 14;
        margin: 0 1 0 0;
    }

    #detail-content {
        width: 100%;
    }

    #search {
        margin: 0 0 1 0;
    }

    #summary {
        height: 7;
        border: solid $panel;
        margin: 1 0 0 0;
    }

    #close-events {
        width: 18;
        margin: 0 0 1 0;
    }
    """

    BINDINGS = [
        ("q", "quit", "Quit"),
        ("f", "focus_search", "Focus Search"),
        ("escape", "clear_search", "Clear Search"),
    ]

    selected_frame_id: reactive[int | None] = reactive(None)
    selected_event_index: reactive[int | None] = reactive(None)
    event_panel_visible: reactive[bool] = reactive(False)
    detail_view_mode: reactive[str] = reactive("raw")
    top_view_mode: reactive[str] = reactive("events")

    def __init__(self, trace_path: Path, *, project_root: Path | None = None) -> None:
        super().__init__()
        self.trace_path = trace_path
        self.trace_index: TraceIndex | None = None
        self.current_event_rows: list[int] = []
        self.split_left_width = 34
        self.top_pane_height = 18
        self.project_root = project_root.resolve() if project_root is not None else self._guess_project_root(trace_path)
        self.debug_info = DebugInfoIndex(self.project_root, artifact_dir="debug_info")
        self.bytecode_info = DebugInfoIndex(self.project_root, artifact_dir="disassembly")

    def compose(self) -> ComposeResult:
        yield Header(show_clock=True)
        with Horizontal(id="body"):
            with Vertical(id="left-pane"):
                with Vertical(id="tree-page"):
                    yield Tree("frames", id="frame-tree")
                    yield Static(id="summary")
                with Horizontal(id="split-page"):
                    with Vertical(id="split-left-pane"):
                        yield Tree("frames", id="split-frame-tree")
                        yield Static(id="summary-split")
                    yield PaneResizeHandle(id="split-resize-handle")
                    with Vertical(id="split-right-pane"):
                        yield Button("Hide Events", id="close-events", compact=True)
                        with Horizontal(id="top-pane-toolbar"):
                            yield Button("Events", id="top-view-events", compact=True)
                            yield Button("Bytecode", id="top-view-bytecode", compact=True)
                            yield Button("Source", id="top-view-source", compact=True)
                        with Vertical(id="top-events-pane"):
                            yield Input(
                                placeholder="Filter current frame events by kind/opcode/effect/text",
                                id="search",
                            )
                            yield DataTable(id="event-table", zebra_stripes=True, cursor_type="row")
                        with VerticalScroll(id="top-code-pane"):
                            yield Static(id="top-code-content")
                        yield HorizontalResizeHandle(id="vertical-resize-handle")
                        with VerticalScroll(id="detail-pane"):
                            with Horizontal(id="detail-toolbar"):
                                yield Button("Raw", id="detail-raw-toggle", compact=True)
                                yield Button("Pretty", id="detail-pretty-toggle", compact=True)
                            yield Static(id="detail-content")
        yield Footer()

    def on_mount(self) -> None:
        self.trace_index = build_trace_index(self.trace_path)
        self.title = f"trace-debugger: {self.trace_path.name}"
        self.sub_title = "Double-click a frame to open its event browser"

        table = self.query_one("#event-table", DataTable)
        table.add_columns("idx", "kind", "summary")

        self._populate_tree()
        self._update_summary()
        self._sync_view_mode()
        self._sync_top_view_mode()
        self._update_top_view_buttons()
        self._update_detail_toggle_buttons()

        if self.trace_index.root_frame_ids:
            self.select_frame(self.trace_index.root_frame_ids[0], populate_events=False)

    def action_focus_search(self) -> None:
        if self.event_panel_visible and self.top_view_mode == "events":
            self.query_one("#search", Input).focus()

    def action_clear_search(self) -> None:
        if not self.event_panel_visible:
            return
        search = self.query_one("#search", Input)
        search.value = ""
        if self.selected_frame_id is not None:
            self._populate_event_table(self.selected_frame_id, "")

    def on_tree_node_selected(self, event: Tree.NodeSelected[int]) -> None:
        if event.node.data is not None:
            self.select_frame(event.node.data, populate_events=self.event_panel_visible)

    def on_tree_node_highlighted(self, event: Tree.NodeHighlighted[int]) -> None:
        if event.node.data is not None:
            self._show_frame_detail(event.node.data)

    def on_click(self, event: events.Click) -> None:
        if event.widget is None or event.chain != 2:
            return
        if event.widget.id not in {"frame-tree", "split-frame-tree"}:
            return
        tree = self.query_one(f"#{event.widget.id}", Tree)
        node = self._select_tree_node_from_click(tree, event)
        if node is None or node.data is None:
            return
        self.open_event_panel(node.data)

    def _select_tree_node_from_click(self, tree: Tree, event: events.Click):
        target_line = event.y
        node = tree.get_node_at_line(target_line)
        if node is None:
            return None
        tree.select_node(node)
        try:
            tree.move_cursor_to_line(target_line)
        except Exception:
            pass
        return node

    def on_data_table_row_selected(self, event: DataTable.RowSelected) -> None:
        self._select_event_row(event.cursor_row)

    def on_data_table_row_highlighted(self, event: DataTable.RowHighlighted) -> None:
        self._select_event_row(event.cursor_row, move_cursor=False)

    def on_input_changed(self, event: Input.Changed) -> None:
        if event.input.id != "search":
            return
        if self.selected_frame_id is not None:
            self._populate_event_table(self.selected_frame_id, event.value)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "close-events":
            self.close_event_panel()
        elif event.button.id == "top-view-events":
            self.top_view_mode = "events"
            self._update_top_view_buttons()
            self._sync_top_view_mode()
            self._refresh_top_pane()
        elif event.button.id == "top-view-bytecode":
            self.top_view_mode = "bytecode"
            self._update_top_view_buttons()
            self._sync_top_view_mode()
            self._refresh_top_pane()
        elif event.button.id == "top-view-source":
            self.top_view_mode = "source"
            self._update_top_view_buttons()
            self._sync_top_view_mode()
            self._refresh_top_pane()
        elif event.button.id == "detail-raw-toggle":
            self.detail_view_mode = "raw"
            self._update_detail_toggle_buttons()
            self._show_frame_detail(self.selected_frame_id)
        elif event.button.id == "detail-pretty-toggle":
            self.detail_view_mode = "pretty"
            self._update_detail_toggle_buttons()
            self._show_frame_detail(self.selected_frame_id)

    def on_resize_drag_started(self, event: ResizeDragStarted) -> None:
        self._apply_split_width(event.screen_x)

    def on_resize_dragged(self, event: ResizeDragged) -> None:
        self._apply_split_width(event.screen_x)

    def on_resize_drag_ended(self, event: ResizeDragEnded) -> None:
        self._apply_split_width(event.screen_x)

    def on_vertical_resize_drag_started(self, event: VerticalResizeDragStarted) -> None:
        self._apply_split_height(event.screen_y)

    def on_vertical_resize_dragged(self, event: VerticalResizeDragged) -> None:
        self._apply_split_height(event.screen_y)

    def on_vertical_resize_drag_ended(self, event: VerticalResizeDragEnded) -> None:
        self._apply_split_height(event.screen_y)

    def on_resize(self, event: events.Resize) -> None:
        if self.event_panel_visible:
            self._set_top_pane_height(self.top_pane_height)
        self._refresh_top_pane()
        self._refresh_detail_view()

    def select_frame(self, frame_id: int, *, populate_events: bool) -> None:
        self.selected_frame_id = frame_id
        self._refresh_top_pane()
        self._show_frame_detail(frame_id)
        if populate_events:
            search_value = self.query_one("#search", Input).value
            self._populate_event_table(frame_id, search_value)

    def open_event_panel(self, frame_id: int) -> None:
        self.event_panel_visible = True
        self._sync_view_mode()
        self.call_after_refresh(lambda: self._set_top_pane_height(self.top_pane_height))
        self.select_frame(frame_id, populate_events=True)
        if self.top_view_mode == "events":
            self.query_one("#event-table", DataTable).focus()

    def close_event_panel(self) -> None:
        self.event_panel_visible = False
        self._sync_view_mode()
        self.query_one("#frame-tree", Tree).focus()

    def _populate_tree(self) -> None:
        assert self.trace_index is not None
        for tree_id in ("#frame-tree", "#split-frame-tree"):
            tree = self.query_one(tree_id, Tree)
            tree.show_root = False
            tree.root.expand()
            tree.root.remove_children()
            for frame_id in self.trace_index.root_frame_ids:
                self._add_frame_node(tree.root, frame_id)

    def _add_frame_node(self, parent_node, frame_id: int) -> None:
        assert self.trace_index is not None
        frame = self.trace_index.frames[frame_id]
        node = parent_node.add(
            frame_label(frame),
            data=frame_id,
            expand=frame.depth < 1,
            allow_expand=bool(frame.child_ids),
        )
        for child_id in frame.child_ids:
            self._add_frame_node(node, child_id)

    def _populate_event_table(self, frame_id: int, search_value: str) -> None:
        assert self.trace_index is not None
        table = self.query_one("#event-table", DataTable)
        table.clear(columns=False)
        frame = self.trace_index.frames[frame_id]
        query = search_value.strip().lower()
        self.current_event_rows = []
        for event_index in frame.event_indices:
            event = self.trace_index.events[event_index]
            if query and query not in event_search_text(event):
                continue
            row_number = len(self.current_event_rows)
            self.current_event_rows.append(event_index)
            table.add_row(
                str(event_index),
                next(iter(event)),
                summarize_event(event),
                key=str(row_number),
            )

        if self.current_event_rows:
            table.move_cursor(row=0, column=0)
            self._select_event_row(0, move_cursor=False)
        else:
            self.selected_event_index = None
            self._render_detail_text(frame_id=frame_id, event_index=None)

    def _select_event_row(self, row_index: int, *, move_cursor: bool = True) -> None:
        if row_index < 0 or row_index >= len(self.current_event_rows):
            return
        event_index = self.current_event_rows[row_index]
        self.selected_event_index = event_index
        if move_cursor:
            table = self.query_one("#event-table", DataTable)
            table.move_cursor(row=row_index, column=0)
        self._render_detail_text(frame_id=self.selected_frame_id, event_index=event_index)

    def _show_frame_detail(self, frame_id: int) -> None:
        self._render_detail_text(frame_id=frame_id, event_index=self.selected_event_index)

    def _render_detail_text(self, *, frame_id: int | None, event_index: int | None) -> None:
        assert self.trace_index is not None
        detail = self.query_one("#detail-content", Static)
        if frame_id is None:
            detail.update("No frame selected")
            return

        frame = self.trace_index.frames[frame_id]
        selected_event = None
        if event_index is not None and 0 <= event_index < len(self.trace_index.events):
            selected_event = self.trace_index.events[event_index]
        if self.detail_view_mode == "pretty":
            detail.update(self._render_pretty_detail(frame_id=frame_id, event_index=event_index))
            return

        event_kind_counts: dict[str, int] = {}
        for event_index in frame.event_indices:
            name = next(iter(self.trace_index.events[event_index]))
            event_kind_counts[name] = event_kind_counts.get(name, 0) + 1
        counts_text = ", ".join(f"{name}={count}" for name, count in sorted(event_kind_counts.items()))
        lines = [
            f"frame {frame.frame_id}: {frame.name}",
            f"depth: {frame.depth}",
            f"parent: {frame.parent_id}",
            f"children: {len(frame.child_ids)}",
            f"event count: {len(frame.event_indices)}",
            f"gas delta: {frame.gas_delta}",
            f"event kinds: {counts_text or '<none>'}",
            "",
            "open event:",
            json.dumps(frame.open_event, ensure_ascii=True, indent=2) if frame.open_event else "<none>",
        ]

        if selected_event is not None:
            lines.extend(
                [
                    "",
                    f"selected event #{event_index}:",
                    json.dumps(selected_event, ensure_ascii=True, indent=2),
                ]
            )

        detail.update("\n".join(lines))

    def _render_pretty_detail(self, *, frame_id: int, event_index: int | None) -> str:
        assert self.trace_index is not None
        frame = self.trace_index.frames[frame_id]
        content_width = self._detail_content_width()
        blocks = [
            self._render_box_block(
                "Frame Object",
                self._render_frame_summary_lines(frame, content_width),
                width=content_width,
            ),
            self._render_box_block(
                "Input",
                self._render_sequence_lines(frame.inputs, width=content_width),
                width=content_width,
            ),
            self._render_box_block(
                "Output",
                self._render_sequence_lines(frame.outputs, width=content_width),
                width=content_width,
            ),
        ]

        event = None
        if event_index is not None and 0 <= event_index < len(self.trace_index.events):
            event = self.trace_index.events[event_index]
            blocks.append(
                self._render_box_block(
                    "Selected Event",
                    self._render_mapping_lines(event, width=content_width),
                    width=content_width,
                )
            )

        return "\n\n".join("\n".join(block) for block in blocks)

    def _update_summary(self) -> None:
        assert self.trace_index is not None
        lines = [
            f"path: {self.trace_index.path.name}",
            f"version: {self.trace_index.version}",
            f"frames: {len(self.trace_index.frames)}",
            f"events: {len(self.trace_index.events)}",
            "mouse: double-click frame to open events",
            "keys: q quit | f search | esc clear",
        ]
        for summary_id in ("#summary", "#summary-split"):
            self.query_one(summary_id, Static).update("\n".join(lines))

    def _sync_view_mode(self) -> None:
        tree_page = self.query_one("#tree-page", Vertical)
        split_page = self.query_one("#split-page", Horizontal)
        tree_page.display = not self.event_panel_visible
        split_page.display = self.event_panel_visible
        self._set_split_left_width(self.split_left_width)

    def _sync_top_view_mode(self) -> None:
        events_pane = self.query_one("#top-events-pane", Vertical)
        code_pane = self.query_one("#top-code-pane", VerticalScroll)
        events_pane.display = self.top_view_mode == "events"
        code_pane.display = self.top_view_mode != "events"

    def _update_detail_toggle_buttons(self) -> None:
        raw_button = self.query_one("#detail-raw-toggle", Button)
        pretty_button = self.query_one("#detail-pretty-toggle", Button)
        raw_button.variant = "primary" if self.detail_view_mode == "raw" else "default"
        pretty_button.variant = "primary" if self.detail_view_mode == "pretty" else "default"

    def _update_top_view_buttons(self) -> None:
        events_button = self.query_one("#top-view-events", Button)
        bytecode_button = self.query_one("#top-view-bytecode", Button)
        source_button = self.query_one("#top-view-source", Button)
        events_button.variant = "primary" if self.top_view_mode == "events" else "default"
        bytecode_button.variant = "primary" if self.top_view_mode == "bytecode" else "default"
        source_button.variant = "primary" if self.top_view_mode == "source" else "default"

    def _apply_split_width(self, screen_x: float) -> None:
        left_pane = self.query_one("#split-left-pane", Vertical)
        split_page = self.query_one("#split-page", Horizontal)
        page_region = split_page.region
        if page_region.width <= 0:
            return
        target_width = int(screen_x - page_region.x)
        self._set_split_left_width(target_width)

    def _set_split_left_width(self, width: int) -> None:
        left_pane = self.query_one("#split-left-pane", Vertical)
        split_page = self.query_one("#split-page", Horizontal)
        page_width = max(split_page.region.width, 80)
        clamped = clamp(width, 28, max(40, page_width - 36))
        self.split_left_width = clamped
        left_pane.styles.width = clamped
        self.call_after_refresh(self._refresh_top_pane)
        self.call_after_refresh(self._refresh_detail_view)

    def _apply_split_height(self, screen_y: float) -> None:
        right_pane = self.query_one("#split-right-pane", Vertical)
        page_region = right_pane.region
        if page_region.height <= 0:
            return
        target_height = int(screen_y - page_region.y - 4)
        self._set_top_pane_height(target_height)

    def _set_top_pane_height(self, height: int) -> None:
        top_events = self.query_one("#top-events-pane", Vertical)
        top_code = self.query_one("#top-code-pane", VerticalScroll)
        right_pane = self.query_one("#split-right-pane", Vertical)
        page_height = max(right_pane.region.height, 24)
        clamped = clamp(height, 8, max(12, page_height - 12))
        self.top_pane_height = clamped
        top_events.styles.height = clamped
        top_code.styles.height = clamped
        self.query_one("#detail-pane", VerticalScroll).styles.height = max(8, page_height - clamped - 8)
        self.call_after_refresh(self._refresh_top_pane)
        self.call_after_refresh(self._refresh_detail_view)

    def _refresh_detail_view(self) -> None:
        if self.trace_index is None or self.selected_frame_id is None:
            return
        self._render_detail_text(frame_id=self.selected_frame_id, event_index=self.selected_event_index)

    def _refresh_top_pane(self) -> None:
        if self.trace_index is None:
            return
        top_content = self.query_one("#top-code-content", Static)
        if self.selected_frame_id is None:
            top_content.update("No frame selected")
            return
        if self.top_view_mode == "events":
            return

        frame = self.trace_index.frames[self.selected_frame_id]
        event = None
        if self.selected_event_index is not None and 0 <= self.selected_event_index < len(self.trace_index.events):
            event = self.trace_index.events[self.selected_event_index]

        if self.top_view_mode == "source":
            lines = self._render_source_lines(frame, self.selected_event_index, event)
            top_content.update("\n".join(lines) if lines else "No source mapping available")
            return

        lines = self._render_bytecode_lines(frame, self.selected_event_index, event)
        top_content.update("\n".join(lines) if lines else "No bytecode mapping available")

    def _detail_content_width(self) -> int:
        detail = self.query_one("#detail-content", Static)
        width = detail.region.width
        if width <= 0:
            width = detail.size.width
        return max(36, width - 4)

    def _top_code_content_width(self) -> int:
        content = self.query_one("#top-code-content", Static)
        width = content.region.width
        if width <= 0:
            width = content.size.width
        return max(36, width - 2)

    def _render_source_lines(self, frame, event_index: int | None, event: dict | None) -> list[str]:
        snippet = self._resolve_source_snippet(frame, event_index, event)
        if snippet is None:
            return []

        lines = [str(snippet.path)]
        if snippet.highlighted_line is not None:
            lines.append(f"highlighted_line: {snippet.highlighted_line}")
        lines.append("")
        lines.extend(snippet.lines)
        return lines

    def _resolve_source_snippet(self, frame, event_index: int | None, event: dict | None) -> RenderedSourceSnippet | None:
        if event is not None:
            snippet = self.debug_info.snippet_for_event(frame, event)
            if snippet is not None:
                return snippet
        if event_index is not None and self.trace_index is not None:
            instruction_event = self._previous_instruction_event(frame, event_index)
            if instruction_event is not None:
                snippet = self.debug_info.snippet_for_event(frame, instruction_event)
                if snippet is not None:
                    return snippet
        return self.debug_info.snippet_for_frame(frame)

    def _render_bytecode_lines(self, frame, event_index: int | None, event: dict | None) -> list[str]:
        snippet = self._resolve_bytecode_snippet(frame, event_index, event)
        if snippet is None:
            return []

        width = self._top_code_content_width()
        lines = [str(snippet.path)]
        if snippet.highlighted_line is not None:
            lines.append(f"highlighted_line: {snippet.highlighted_line}")
        lines.append("")
        for line in snippet.lines:
            lines.extend(self._wrap_line(line, width))
        return lines

    def _resolve_bytecode_snippet(self, frame, event_index: int | None, event: dict | None) -> RenderedSourceSnippet | None:
        if event is not None:
            snippet = self.bytecode_info.snippet_for_event(frame, event)
            if snippet is not None:
                return snippet
        if event_index is not None and self.trace_index is not None:
            instruction_event = self._previous_instruction_event(frame, event_index)
            if instruction_event is not None:
                snippet = self.bytecode_info.snippet_for_event(frame, instruction_event)
                if snippet is not None:
                    return snippet
        return self.bytecode_info.snippet_for_frame(frame)

    def _previous_instruction_event(self, frame, event_index: int) -> dict | None:
        assert self.trace_index is not None
        for current_index in reversed(frame.event_indices):
            if current_index > event_index:
                continue
            event = self.trace_index.events[current_index]
            if next(iter(event)) == "Instruction":
                return event
        return None

    def _guess_project_root(self, trace_path: Path) -> Path:
        resolved = trace_path.resolve()
        for candidate in [resolved.parent, *resolved.parents]:
            if (candidate / "build").exists():
                return candidate
        return Path.cwd().resolve()

    def _render_frame_summary_lines(self, frame, width: int) -> list[str]:
        rows = [
            ("frame_path", frame_display_path(frame)),
            ("function_name", frame.function),
            ("frame_id", str(frame.frame_id)),
            ("depth", str(frame.depth)),
            ("parent", str(frame.parent_id)),
            ("children", str(len(frame.child_ids))),
            ("event_count", str(len(frame.event_indices))),
            ("gas_delta", str(frame.gas_delta)),
        ]
        lines: list[str] = []
        for label, value in rows:
            lines.extend(self._wrap_key_value(label, value, width))
        return lines

    def _render_box_block(
        self,
        title: str,
        body_lines: list[str],
        *,
        width: int,
        sections: list[tuple[str, list[str]]] | None = None,
    ) -> list[str]:
        output = [self._box_top(title, width)]
        for line in body_lines or ["<none>"]:
            output.append(self._box_line(line, width))

        for section_title, section_lines in sections or []:
            output.append(self._box_divider(section_title, width))
            for line in section_lines or ["<none>"]:
                output.append(self._box_line(line, width))

        output.append(self._box_bottom(width))
        return output

    def _render_sequence_lines(self, values, *, width: int) -> list[str]:
        if not values:
            return ["<none>"]
        if len(values) == 1:
            return self._render_pretty_value(values[0], width=width)

        lines: list[str] = []
        child_width = max(24, width - 2)
        for index, value in enumerate(values):
            lines.append(f"[{index}]")
            lines.extend(self._indent_lines(self._render_pretty_value(value, width=child_width), 2))
            if index != len(values) - 1:
                lines.append("")
        return lines

    def _render_pretty_value(self, value, *, width: int) -> list[str]:
        normalized = self._unwrap_runtime_value(value)
        struct_value = self._extract_struct_value(normalized)
        if struct_value is not None:
            return self._render_struct_box(struct_value, width=width)
        if self._is_typed_value(normalized):
            return self._wrap_key_value(str(normalized.get("type", "value")), self._format_scalar(normalized.get("value")), width)
        if isinstance(normalized, dict):
            return self._render_mapping_lines(normalized, width=width)
        if isinstance(normalized, list):
            return self._render_sequence_lines(normalized, width=width)
        return self._wrap_line(self._format_scalar(normalized), width)

    def _render_mapping_lines(self, mapping: dict, *, width: int) -> list[str]:
        if not mapping:
            return ["{}"]

        lines: list[str] = []
        for index, (name, value) in enumerate(mapping.items()):
            lines.extend(self._render_named_value(str(name), value, width=width))
            if index != len(mapping) - 1:
                lines.append("")
        return lines

    def _render_named_value(self, name: str, value, *, width: int) -> list[str]:
        normalized = self._unwrap_runtime_value(value)
        struct_value = self._extract_struct_value(normalized)
        if struct_value is not None:
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_struct_box(struct_value, width=self._nested_box_width(width)), 2))
            return lines

        if self._is_typed_value(normalized):
            return self._wrap_key_value(name, self._format_typed_value(normalized), width)

        if isinstance(normalized, dict):
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_mapping_lines(normalized, width=max(18, width - 2)), 2))
            return lines

        if isinstance(normalized, list):
            if self._list_is_scalar(normalized):
                return self._wrap_key_value(name, self._format_scalar(normalized), width)
            lines = self._wrap_line(f"{name}:", width)
            lines.extend(self._indent_lines(self._render_sequence_lines(normalized, width=max(18, width - 2)), 2))
            return lines

        return self._wrap_key_value(name, self._format_scalar(normalized), width)

    def _render_struct_box(self, struct_value: dict, *, width: int) -> list[str]:
        type_lines = self._wrap_line(self._format_struct_type(struct_value.get("type_")), width)
        field_lines = self._render_struct_fields(struct_value.get("fields", []), width=width)
        return self._render_box_block("type", type_lines, width=width, sections=[("fields", field_lines)])

    def _render_struct_fields(self, fields, *, width: int) -> list[str]:
        if not fields:
            return ["<none>"]

        lines: list[str] = []
        for index, field in enumerate(fields):
            if not isinstance(field, (list, tuple)) or len(field) != 2:
                lines.extend(self._wrap_line(self._format_scalar(field), width))
            else:
                field_name, field_value = field
                lines.extend(self._render_named_value(str(field_name), field_value, width=width))
            if index != len(fields) - 1:
                lines.append("")
        return lines

    def _unwrap_runtime_value(self, value):
        current = value
        while isinstance(current, dict) and set(current) == {"RuntimeValue"}:
            runtime_value = current.get("RuntimeValue")
            if not isinstance(runtime_value, dict) or "value" not in runtime_value:
                break
            current = runtime_value["value"]
        return current

    def _extract_struct_value(self, value) -> dict | None:
        if isinstance(value, dict) and value.get("type") == "Struct" and isinstance(value.get("value"), dict):
            return value["value"]
        if isinstance(value, dict) and "type_" in value and "fields" in value:
            return value
        return None

    def _is_typed_value(self, value) -> bool:
        return isinstance(value, dict) and "type" in value and "value" in value and value.get("type") != "Struct"

    def _format_typed_value(self, value: dict) -> str:
        return f"{value.get('type', 'value')}: {self._format_scalar(value.get('value'))}"

    def _format_struct_type(self, type_info) -> str:
        target = type_info
        if isinstance(target, dict) and isinstance(target.get("struct"), dict):
            target = target["struct"]
        if not isinstance(target, dict):
            return self._format_scalar(target)

        address = target.get("address", "<address>")
        module = target.get("module", "<module>")
        name = target.get("name", "<name>")
        base = f"{address}::{module}::{name}"
        type_args = target.get("type_args") or []
        if not type_args:
            return base

        rendered_args = ", ".join(self._format_type_arg(arg) for arg in type_args)
        return f"{base}<{rendered_args}>"

    def _format_type_arg(self, value) -> str:
        if isinstance(value, str):
            return value
        if isinstance(value, dict):
            if "struct" in value:
                return self._format_struct_type(value["struct"])
            if "type_" in value:
                return self._format_type_arg(value["type_"])
            if "reference" in value:
                return f"&{self._format_type_arg(value['reference'])}"
        return self._format_scalar(value)

    def _format_scalar(self, value) -> str:
        if isinstance(value, str):
            return value
        return json.dumps(value, ensure_ascii=True)

    def _wrap_key_value(self, key: str, value: str, width: int) -> list[str]:
        prefix = f"{key}: "
        available_width = max(8, width - len(prefix))
        wrapped = self._wrap_line(value, available_width)
        return [prefix + wrapped[0], *[(" " * len(prefix)) + line for line in wrapped[1:]]]

    def _indent_lines(self, lines: list[str], spaces: int) -> list[str]:
        prefix = " " * spaces
        return [prefix + line if line else "" for line in lines]

    def _nested_box_width(self, width: int) -> int:
        return max(24, width - 6)

    def _list_is_scalar(self, values: list) -> bool:
        return all(not isinstance(value, (dict, list, tuple)) for value in values)

    def _wrap_line(self, line: str, width: int) -> list[str]:
        if not line:
            return [""]
        return textwrap.wrap(
            line,
            width=width,
            replace_whitespace=False,
            drop_whitespace=False,
            break_long_words=True,
            break_on_hyphens=False,
        ) or [line]

    def _box_top(self, title: str, width: int) -> str:
        fill = max(0, width - len(title) - 2)
        return f"╭─ {title} " + ("─" * fill) + "╮"

    def _box_divider(self, title: str, width: int) -> str:
        fill = max(0, width - len(title) - 2)
        return f"├─ {title} " + ("─" * fill) + "┤"

    def _box_line(self, line: str, width: int) -> str:
        return f"│ {line.ljust(width)} │"

    def _box_bottom(self, width: int) -> str:
        return "╰" + ("─" * (width + 2)) + "╯"


def run_tui(trace: str, traces_dir: Path) -> int:
    trace_path = resolve_trace_path(trace, traces_dir)
    app = TraceTUI(trace_path, project_root=traces_dir.resolve().parent)
    app.run()
    return 0
