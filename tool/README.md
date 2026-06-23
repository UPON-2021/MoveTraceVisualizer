# trace-debugger

Small `uv`-managed Python CLI for inspecting `sudo-core` trace files under the repository `traces/` directory.

It is built around the trace format currently present in this repo:

- files are plain NDJSON or `.zst`-compressed NDJSON
- each line is one JSON event
- the sample trace uses `version`, `OpenFrame`, `Instruction`, `Effect`, and `CloseFrame`

## Quick Start

From the repository root:

```bash
cd tool
uv run trace-debugger list
uv run trace-debugger summary ../traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst
```

Or stay at repo root and point `uv` at the project:

```bash
uv run --project tool trace-debugger list
uv run --project tool trace-debugger summary traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst
```

## Commands

### `list`

List trace files under a traces directory.

```bash
uv run --project tool trace-debugger list
uv run --project tool trace-debugger list '*.zst'
```

### `summary`

Summarize one trace or all traces.

```bash
uv run --project tool trace-debugger summary
uv run --project tool trace-debugger summary traces/foo.json.zst
uv run --project tool trace-debugger summary sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst
```

Current summary includes:

- total event counts
- frame depth
- top opcodes
- top frame calls
- approximate gas delta by frame
- write target locations

### `tail`

Show the last parsed events as JSON lines.

```bash
uv run --project tool trace-debugger tail traces/foo.json.zst -n 30
```

### `find`

Filter events by kind or execution attributes.

```bash
uv run --project tool trace-debugger find traces/foo.json.zst --kind Instruction --opcode CALL
uv run --project tool trace-debugger find traces/foo.json.zst --kind Effect --effect Write
uv run --project tool trace-debugger find traces/foo.json.zst --kind OpenFrame --module decimal --function from_u64
```

### `tui`

Open a mouse-supported terminal UI for browsing stack frames and frame-local events.

```bash
uv run --project tool trace-debugger tui traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst
```

Current TUI workflow:

- left pane: clickable frame tree for call-stack navigation
- top right: switchable work area for the selected frame
- bottom right: frame metadata plus full JSON / pretty object detail for the selected event
- search box: filter the current frame's events by kind, opcode, effect name, or free text
- top-right pane can switch between:
  - `Events`: event table for the selected frame
  - `Bytecode`: bytecode/disassembly view from `build/*/disassembly`
  - `Source`: source view from `build/*/debug_info`
- detail pane can switch between:
  - `Raw`: original JSON-oriented detail
  - `Pretty`: formatted frame view showing `frame_path`, `function_name`, and recursive Sui CLI style object boxes for `Input` / `Output`
- debug toolbar supports trace navigation in execution order:
  - `Back`: go to the previous event in the global trace timeline
  - `Next`: go to the next event in the global trace timeline
  - `Step Into`: advance to the next visible trace event
  - `Step Over`: jump to the next visible event in the current frame
  - `Step Out`: jump to the parent frame's next visible event after the current frame returns

Code views:

- `Source` highlights the mapped source line from `build/*/debug_info/**/*.json`
- `Bytecode` highlights the mapped bytecode line from `build/*/disassembly/**/*.json`
- `Source` and `Bytecode` keep independent scroll positions when switching between them
- both local modules and dependencies are supported when the referenced files are readable
- non-instruction events fall back to the nearest prior instruction in the same frame

The current page names used in the TUI are:

- `左栏栈帧树`
- `右上代码区`
- `右下详情栏`
- `顶部搜索框`
- `左下概览`

Tree-first mode:

- default page shows only `左栏栈帧树`
- double-clicking a stack frame opens the split page
- `Hide Events` collapses the split page back to tree-first mode
- the divider between `左栏栈帧树` and the right side can be resized with the mouse
- the divider between `右上代码区` and `右下详情栏` can also be resized with the mouse

Mouse and keyboard:

- click a frame in the tree to switch stack frame
- click an event row to inspect it
- debug keys:
  - `[` back
  - `]` next
  - `i` step into
  - `o` step over
  - `u` step out
- `f` focuses search
- `Esc` clears search
- `q` quits

### `web`

Open a Flask-based Web UI that mirrors the TUI workflow in a browser.

```bash
uv run --project tool trace-debugger web traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst
uv run --project tool trace-debugger web --host 127.0.0.1 --port 5050
```

Current Web UI workflow:

- left pane: stack frame tree
- top-right pane:
  - `Events`
  - `Bytecode`
  - `Source`
- bottom-right pane:
  - `Raw`
  - `Pretty`
- debug toolbar:
  - `Back`
  - `Next`
  - `Step Into`
  - `Step Over`
  - `Step Out`
- event search filters only the current frame's events
- `Source` and `Bytecode` preserve independent scroll positions
- `Source` / `Bytecode` switching is local in the browser and does not clear the other pane's content
- the page is viewport-locked, so code and detail panes scroll inside their own panels

The Web UI reuses the same trace index, pretty renderer, source mapping, bytecode mapping, and debug navigation logic as the TUI.

## Notes

- `.zst` support currently shells out to system `zstd -dc`.
- This keeps the tool dependency-light and avoids forcing a Python decompression dependency.
- If later traces need richer decoding, the next place to extend is `tool/src/trace_debugger/analyzer.py`.

## Development

Run the tool:

```bash
uv run --project tool trace-debugger --help
uv run --project tool trace-debugger tui traces/<trace-file>.json.zst
uv run --project tool trace-debugger web traces/<trace-file>.json.zst --port 5050
```

Run tests:

```bash
uv run --project tool python -m pytest
```

Continuation notes live in [CONTEXT.md](./CONTEXT.md).
