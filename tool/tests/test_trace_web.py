from __future__ import annotations

import json
from pathlib import Path

from trace_debugger.web import create_app


def write_trace(path: Path, events: list[dict]) -> None:
    path.write_text(
        "\n".join(json.dumps(event, ensure_ascii=True) for event in events) + "\n",
        encoding="utf-8",
    )


def runtime_scalar(type_name: str, value):
    return {"RuntimeValue": {"value": {"type": type_name, "value": value}}}


def sample_trace_events() -> list[dict]:
    address = "0000000000000000000000000000000000000000000000000000000000000000"
    return [
        {"version": 3},
        {
            "OpenFrame": {
                "frame": {
                    "frame_id": 0,
                    "function_name": "entry",
                    "module": {"name": "sample", "address": address},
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
                    "module": {"name": "sample", "address": address},
                },
                "gas_left": 95,
            }
        },
        {"Instruction": {"instruction": "CALL", "pc": 1}},
        {"Effect": {"Write": {"location": {"Local": [1, 0]}}}},
        {"CloseFrame": {"frame_id": 1, "gas_left": 90}},
        {"Instruction": {"instruction": "RET", "pc": 2}},
        {"CloseFrame": {"frame_id": 0, "gas_left": 80}},
    ]


def test_web_bootstrap_and_frame_payload(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()

    bootstrap = client.get("/api/trace/sample.json/bootstrap")
    assert bootstrap.status_code == 200
    payload = bootstrap.get_json()
    assert payload["trace"] == "sample.json"
    assert payload["selectedFrameId"] == 0
    assert payload["selectedEventIndex"] == 2
    assert payload["frameDetail"]["events"][0]["index"] == 2

    frame_detail = client.get("/api/trace/sample.json/frame/1?detail=raw&top=events")
    assert frame_detail.status_code == 200
    frame_payload = frame_detail.get_json()
    assert frame_payload["frame"]["frameId"] == 1
    assert len(frame_payload["events"]) == 2
    assert frame_payload["selectedEventIndex"] == 5
    assert "frame 1: sample::helper" in frame_payload["detail"]


def test_web_navigation_api_moves_between_frames(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()

    next_response = client.post("/api/trace/sample.json/navigate", json={"action": "next", "eventIndex": 5})
    assert next_response.status_code == 200
    next_payload = next_response.get_json()
    assert next_payload["eventIndex"] == 6
    assert next_payload["frameId"] == 1

    step_out_response = client.post("/api/trace/sample.json/navigate", json={"action": "step_out", "eventIndex": 6})
    assert step_out_response.status_code == 200
    step_out_payload = step_out_response.get_json()
    assert step_out_payload["eventIndex"] == 8
    assert step_out_payload["frameId"] == 0


def test_web_navigation_step_over_steps_out_when_current_frame_has_no_later_instruction(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()

    next_response = client.post("/api/trace/sample.json/navigate", json={"action": "next", "eventIndex": 5})
    assert next_response.status_code == 200
    next_payload = next_response.get_json()
    assert next_payload["eventIndex"] == 6
    assert next_payload["frameId"] == 1

    step_over_response = client.post("/api/trace/sample.json/navigate", json={"action": "step_over", "eventIndex": 5})
    assert step_over_response.status_code == 200
    step_over_payload = step_over_response.get_json()
    assert step_over_payload["eventIndex"] == 8
    assert step_over_payload["frameId"] == 0


def test_web_navigation_run_to_breakpoint_uses_next_later_breakpoint(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()

    response = client.post(
        "/api/trace/sample.json/navigate",
        json={"action": "run_to_breakpoint", "eventIndex": 2, "breakpoints": [2, 8]},
    )
    assert response.status_code == 200
    payload = response.get_json()
    assert payload["eventIndex"] == 8
    assert payload["frameId"] == 0
    assert payload["targets"]["runToBreakpoint"] is None


def test_web_frame_payload_preserves_breakpoint_targets(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()

    response = client.get("/api/trace/sample.json/frame/0?detail=raw&top=events&event=2&breakpoint=8")
    assert response.status_code == 200
    payload = response.get_json()
    assert payload["selectedEventIndex"] == 2
    assert payload["targets"]["runToBreakpoint"] == 8


def test_web_index_page_renders_shell(tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()
    response = client.get("/")
    assert response.status_code == 200
    html = response.get_data(as_text=True)
    assert "trace-debugger" in html
    assert "左栏栈帧树" in html
    assert "右下详情栏" in html


def test_web_frame_payload_keeps_source_and_bytecode_content_for_all_top_modes(monkeypatch, tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)

    def fake_source_lines(_frame, _event_index, _event):
        return ["SOURCE-LINE-1", "SOURCE-LINE-2"]

    def fake_bytecode_lines(_frame, _event_index, _event, *, width=96):
        return [f"BYTECODE-WIDTH-{width}", "BYTECODE-LINE-2"]

    with app.app_context():
        loaded = app.config["TRACE_CACHE"]
        assert loaded == {}

    client = app.test_client()

    bootstrap = client.get("/api/trace/sample.json/bootstrap")
    assert bootstrap.status_code == 200

    cached = next(iter(app.config["TRACE_CACHE"].values()))
    monkeypatch.setattr(cached.renderer, "render_source_lines", fake_source_lines)
    monkeypatch.setattr(cached.renderer, "render_bytecode_lines", fake_bytecode_lines)

    for top_mode in ("events", "source", "bytecode"):
        response = client.get(f"/api/trace/sample.json/frame/1?detail=raw&top={top_mode}")
        assert response.status_code == 200
        payload = response.get_json()
        assert payload["sourceContent"] == "SOURCE-LINE-1\nSOURCE-LINE-2"
        assert payload["bytecodeContent"] == "BYTECODE-WIDTH-110\nBYTECODE-LINE-2"


def test_web_frame_payload_includes_highlight_html(monkeypatch, tmp_path: Path) -> None:
    traces_dir = tmp_path / "traces"
    traces_dir.mkdir()
    trace_path = traces_dir / "sample.json"
    write_trace(trace_path, sample_trace_events())

    app = create_app(traces_dir=traces_dir, initial_trace="sample.json", project_root=tmp_path)
    client = app.test_client()
    bootstrap = client.get("/api/trace/sample.json/bootstrap")
    assert bootstrap.status_code == 200

    cached = next(iter(app.config["TRACE_CACHE"].values()))
    monkeypatch.setattr(cached.renderer, "render_source_html", lambda *_args, **_kwargs: '<div class="snippet-highlight snippet-highlight--secondary">value</div>')
    monkeypatch.setattr(cached.renderer, "render_bytecode_html", lambda *_args, **_kwargs: '<div class="snippet-highlight snippet-highlight--primary">CALL</div>')

    response = client.get("/api/trace/sample.json/frame/1?detail=raw&top=source")
    assert response.status_code == 200
    payload = response.get_json()
    assert "snippet-highlight--secondary" in payload["sourceHtml"]
    assert "snippet-highlight--primary" in payload["bytecodeHtml"]
