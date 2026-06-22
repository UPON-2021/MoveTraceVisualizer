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

## Notes

- `.zst` support currently shells out to system `zstd -dc`.
- This keeps the tool dependency-light and avoids forcing a Python decompression dependency.
- If later traces need richer decoding, the next place to extend is `tool/src/trace_debugger/analyzer.py`.

## Development

Run the tool:

```bash
uv run --project tool trace-debugger --help
```

Run tests:

```bash
uv run --project tool python -m pytest
```

Continuation notes live in [CONTEXT.md](./CONTEXT.md).
