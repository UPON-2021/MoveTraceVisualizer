# Trace Debugger Context

This file is the continuation anchor for the `tool/` work so later turns do not need to rediscover the same facts.

## Scope

- Create a small Python tool under `tool/` with `uv`.
- The tool is for inspecting traces under the repository `traces/` directory.
- Keep changes scoped to `tool/` unless a later step truly needs a repo-level change.

## Confirmed Repository Facts

- Repository root: `/Users/upon/Desktop/Audit/2026-06-SUDO/06-18/sudo-contracts-theo-pyth-pro-support/sudo-core`
- Current branch when work started: `main`
- `git` worktree was already dirty before this task. Do not touch unrelated modified files.
- `uv init` succeeded on `2026-06-22` and created `tool/`.
- `.git` writes are sandbox-restricted here, so branch creation / staging / commit likely need escalation.

## Confirmed Trace Format

Sample file:

- `traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst`

Observed facts:

- Compression: Zstandard
- Payload format: NDJSON, one JSON object per line
- Event stream starts with `{"version": 3}`
- Main event kinds seen in the sample:
  - `OpenFrame`
  - `Instruction`
  - `Effect`
  - `CloseFrame`

Observed counts in the sample:

- `Effect`: 3811
- `Instruction`: 2299
- `OpenFrame`: 198
- `CloseFrame`: 198
- `version`: 1

Observed effect kinds in the sample:

- `Push`
- `Pop`
- `Read`
- `Write`

Observed instruction patterns:

- Frequent opcodes include `MOVE_LOC`, `READ_REF`, `RET`, `COPY_LOC`, `IMM_BORROW_FIELD`, `CALL`, `ST_LOC`, `BR_FALSE`, `BRANCH`, `PACK`.

## Implementation Direction

Build a small streaming parser and CLI with no third-party Python dependencies if possible.

Planned commands:

- `list`: list trace files under a directory
- `summary`: summarize one trace or all traces
- `tail`: show the last N parsed events
- `find`: filter events by function/module/opcode/effect

Design preference:

- Stream events line-by-line
- Support both plain `.json`/`.ndjson` and `.zst`
- For `.zst`, use system `zstd -dc` to avoid pulling Python packages unless later needed

## Implemented

- `tool/` created with `uv init`
- Local package name: `trace-debugger`
- CLI commands implemented:
  - `list`
  - `summary`
  - `tail`
  - `find`
  - `tui`
  - `web`
- Parsing is streaming and line-oriented
- Supported input formats:
  - `.json`
  - `.ndjson`
  - `.json.zst`
  - `.ndjson.zst`
- `.zst` decompression uses system `zstd -dc`
- TUI built with `Textual`
- Web UI built with `Flask`

## TUI Design

- Left pane: `左栏栈帧树` from the reconstructed call graph
- Top-right pane: `右上代码区` for the currently selected frame
- Bottom-right pane: `右下详情栏` for the selected frame / event
- Search input filters only the current frame's event list
- Mouse support is provided through Textual widgets:
  - click frame tree nodes
  - click event rows

Current navigation / layout behavior:

- default mode is tree-first: only `左栏栈帧树`
- double-click a frame to open the split page with `右上代码区` and `右下详情栏`
- `Hide Events` collapses the split page
- the divider between the frame tree and event/detail side is mouse-draggable
- the divider between `右上代码区` and `右下详情栏` is also mouse-draggable
- `右上代码区` supports:
  - `Events`
  - `Bytecode`
  - `Source`
- `右下详情栏` supports:
  - `Raw`
  - `Pretty`
- 调试导航工具条已经实现：
  - `Back`: 全局时间线回退到上一个事件
  - `Next`: 全局时间线前进到下一个事件
  - `Step Into`: 前进到下一条可见 trace 事件
  - `Step Over`: 跳到当前 frame 的下一条 `Instruction`；如果当前 frame 后面已无更多指令，则等价于从当前调用点退回父 frame 继续
  - `Step Out`: 跳回父 frame 在当前调用返回后的下一条可见事件
  - `Run To BP`: 沿全局事件时间线前进，停在当前事件之后的下一个断点
- 断点当前按“事件级”实现：
  - 断点 key 是 `event_index`
  - 不会停在当前已选中的断点上，只会找后面的下一个断点
- 快捷键：
  - `[` back
  - `]` next
  - `i` step into
  - `o` step over
  - `u` step out
  - `b` toggle breakpoint
  - `r` run to breakpoint

Current `Pretty` detail rendering:

- frame metadata uses key/value rows like `frame_path`, `function_name`, `frame_id`
- `Input` and `Output` try to decode Move runtime values
- struct values render recursively in a Sui CLI inspired style:
  - outer box title: `type`
  - nested section: `fields`
  - nested struct fields become nested boxes
- target shape comes from real traces such as:
  - `RuntimeValue -> value -> type == "Struct" -> value.type_ + value.fields`
- `右上代码区/Source` uses build debug info:
  - module lookup comes from `build/*/debug_info/**/*.json`
  - frame lookup key is `OpenFrame.frame.binary_member_index`
  - function source span comes from `function_map[member_index].location`
  - highlighted function signature comes from `definition_location`
  - instruction highlight comes from `Instruction.pc -> function_map[].code_map[pc]`
  - parameter/local variable highlight can come from `function_map[].parameters` and `function_map[].locals`
  - `Effect.Read/Write` locations with `Local` / nested `Indexed(Local, ...)` can be mapped back to those spans
  - non-instruction events fall back to the nearest prior instruction inside the same frame
- `右上代码区/Bytecode` uses disassembly info:
  - module lookup comes from `build/*/disassembly/**/*.json`
  - rendered file usually points at `.mvb`
  - function and instruction mapping use the same `binary_member_index` and `pc -> code_map` pattern
  - `Bytecode` and `Source` now use separate scroll containers, so switching views preserves each view's own scroll position

## Web UI Design

- Flask app lives in `tool/src/trace_debugger/web.py`
- static assets:
  - `tool/src/trace_debugger/templates/trace_debugger.html`
  - `tool/src/trace_debugger/static/trace_debugger.css`
  - `tool/src/trace_debugger/static/trace_debugger.js`
- shared logic extracted from TUI:
  - `tool/src/trace_debugger/rendering.py` for raw/pretty/source/bytecode rendering
  - `tool/src/trace_debugger/navigation.py` for debug step navigation
- Web UI currently mirrors the same conceptual layout:
  - left: frame tree
  - top-right: `Events` / `Bytecode` / `Source`
  - bottom-right: `Raw` / `Pretty`
  - debug toolbar: `Back` / `Next` / `Step Into` / `Step Over` / `Step Out` / `Run To BP`
  - event table has a breakpoint column; clicking `BP` toggles that event's breakpoint
- Web top pane behavior:
  - frame payloads now always include both `bytecodeContent` and `sourceContent`
  - switching `Events` / `Bytecode` / `Source` is now a front-end display switch
  - `Bytecode` and `Source` keep separate DOM containers and separate scroll positions
  - the page shell is viewport-locked so the top code panes scroll internally instead of stretching the whole page
- API endpoints:
  - `/api/traces`
  - `/api/trace/<trace>/bootstrap`
  - `/api/trace/<trace>/frame/<frame_id>`
  - `/api/trace/<trace>/navigate`

## Validation Performed

Commands run successfully against the real sample trace:

- `uv run --project tool trace-debugger list`
- `uv run --project tool trace-debugger summary traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst --top 5`
- `uv run --project tool trace-debugger find traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst --kind OpenFrame --module decimal --function from_u64 --limit 3`
- `uv run --project tool trace-debugger tail traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst -n 3`
- `uv run --project tool trace-debugger tui traces/sudo_core__position_tests_audit__test_user_trade_open_to_close_flow_audit.json.zst`

Observed summary values for the sample trace:

- total events: 6507
- max frame depth: 6
- top frame by call count: `balance::value` with 16 calls
- top frame gas delta: `position_tests_audit::test_user_trade_open_to_close_flow_audit` with 20199

Tests run:

- `uv run --project tool python -m pytest tool/tests`
- Result before TUI: 4 tests passed
- Result after TUI: 6 tests passed

TUI-specific test coverage:

- default frame selection loads events
- search filters the current frame event list
- selecting a child frame updates the event table
- event selection updates the detail pane
- mouse click on the event table updates selection
- debug toolbar follows global trace order and frame boundaries
- step over stays inside the current frame when possible
- step out returns to the parent frame
- keyboard shortcuts drive the same debug navigation actions

Web-specific test coverage:

- bootstrap API returns frame tree, summary, selected frame, and selected event
- frame API returns events and detail payload
- frame API keeps `bytecodeContent` and `sourceContent` populated across top-view modes
- navigation API moves across frame boundaries
- index page renders the web shell

## Fixes Applied During Validation

- Accept early-terminated `zstd` pipe exit `-13` when a consumer intentionally stops reading early, such as `find --limit 3`
- Correct `OpenFrame` gas extraction to read from the event body instead of the nested `frame` payload
- Improve nested write-location formatting for summary output
- Web UI fix on 2026-06-23:
  - `Bytecode` / `Source` used to refetch frame payloads on every top-view switch
  - the backend only populated one top-view payload at a time, so the other code pane got cleared and lost its scroll state
  - fix was:
    - always compute both `bytecodeContent` and `sourceContent` in `web.py`
    - make top-view switching in `trace_debugger.js` local unless switching back to `Events`
    - constrain the Web layout to the viewport in CSS so code panes scroll internally
- Navigation fix on 2026-06-23:
  - shared `step over` behavior used to advance to the next same-frame event, so it often looked identical to `next`
  - `step over` now advances to the next same-frame `Instruction`
  - if the current frame has no later instruction, `step over` falls back to stepping out
- Highlighting upgrade on 2026-06-23:
  - source/bytecode snippets now carry character-level highlight spans instead of line-only markers
  - primary highlight shows the current function definition or current instruction-mapped expression
  - secondary highlight shows the mapped parameter/local name when an event targets `Local` storage
  - Web renders these spans as HTML; TUI renders them with Rich text styling
  - some compiler-generated temporaries still appear as `%#...` names because that is what debug info exposes
- Breakpoint support on 2026-06-23:
  - shared navigation now understands `run_to_breakpoint`
  - TUI:
    - event table adds a `bp` marker column
    - `Toggle BP` button and `Run To BP` button were added
    - keyboard shortcuts: `b` and `r`
  - Web:
    - event table adds a `BP` toggle button column
    - debug toolbar adds `Run To BP`
    - selected breakpoints are sent to `/navigate` and `/frame` so button enabled state stays correct

## Remaining Work

- Real-trace TUI smoke verification should be rerun after any major UI refactor
- If needed later, add cross-frame navigation from an event row to child frame / parent frame
