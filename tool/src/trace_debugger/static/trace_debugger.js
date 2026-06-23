(() => {
  const state = {
    trace: window.TRACE_DEBUGGER_BOOTSTRAP?.initialTrace || "",
    selectedFrameId: null,
    selectedEventIndex: null,
    topViewMode: "events",
    detailMode: "raw",
    search: "",
    targets: {},
  };

  const el = {
    summary: document.getElementById("trace-summary-text"),
    traceSelector: document.getElementById("trace-selector"),
    frameTree: document.getElementById("frame-tree"),
    eventSearch: document.getElementById("event-search"),
    eventTable: document.getElementById("event-table-body"),
    detail: document.getElementById("detail-content"),
    bytecodePanel: document.getElementById("bytecode-panel"),
    sourcePanel: document.getElementById("source-panel"),
    bytecodeContent: document.getElementById("bytecode-content"),
    sourceContent: document.getElementById("source-content"),
    eventsPanel: document.getElementById("events-panel"),
    topViewButtons: {
      events: document.getElementById("top-view-events"),
      bytecode: document.getElementById("top-view-bytecode"),
      source: document.getElementById("top-view-source"),
    },
    detailButtons: {
      raw: document.getElementById("detail-raw"),
      pretty: document.getElementById("detail-pretty"),
    },
    navButtons: {
      back: document.getElementById("nav-back"),
      next: document.getElementById("nav-next"),
      stepInto: document.getElementById("nav-step-into"),
      stepOver: document.getElementById("nav-step-over"),
      stepOut: document.getElementById("nav-step-out"),
    },
  };

  async function fetchJson(url, options) {
    const response = await fetch(url, options);
    if (!response.ok) {
      throw new Error(`${response.status} ${response.statusText}`);
    }
    return response.json();
  }

  function setButtonState(group, activeKey) {
    Object.entries(group).forEach(([key, button]) => {
      button.classList.toggle("is-active", key === activeKey);
    });
  }

  function setPaneMode() {
    el.eventsPanel.classList.toggle("is-hidden", state.topViewMode !== "events");
    el.bytecodePanel.classList.toggle("is-hidden", state.topViewMode !== "bytecode");
    el.sourcePanel.classList.toggle("is-hidden", state.topViewMode !== "source");
    setButtonState(el.topViewButtons, state.topViewMode);
    setButtonState(el.detailButtons, state.detailMode);
  }

  function updateNavButtons() {
    el.navButtons.back.disabled = !state.targets.back && state.targets.back !== 0;
    el.navButtons.next.disabled = !state.targets.next && state.targets.next !== 0;
    el.navButtons.stepInto.disabled = !state.targets.stepInto && state.targets.stepInto !== 0;
    el.navButtons.stepOver.disabled = !state.targets.stepOver && state.targets.stepOver !== 0;
    el.navButtons.stepOut.disabled = !state.targets.stepOut && state.targets.stepOut !== 0;
  }

  function renderTree(nodes) {
    el.frameTree.innerHTML = "";
    const fragment = document.createDocumentFragment();
    nodes.forEach((node) => fragment.appendChild(renderTreeNode(node)));
    el.frameTree.appendChild(fragment);
  }

  function renderTreeNode(node) {
    const wrapper = document.createElement("div");
    const button = document.createElement("button");
    button.className = "tree-node";
    button.textContent = node.label;
    button.dataset.frameId = String(node.frameId);
    if (node.frameId === state.selectedFrameId) {
      button.classList.add("is-selected");
    }
    button.addEventListener("click", () => selectFrame(node.frameId));
    wrapper.appendChild(button);
    if (node.children.length) {
      const children = document.createElement("div");
      children.className = "tree-children";
      node.children.forEach((child) => children.appendChild(renderTreeNode(child)));
      wrapper.appendChild(children);
    }
    return wrapper;
  }

  function renderEvents(rows) {
    el.eventTable.innerHTML = "";
    rows.forEach((row) => {
      const tr = document.createElement("tr");
      if (row.index === state.selectedEventIndex) {
        tr.classList.add("is-selected");
      }
      tr.innerHTML = `<td>${row.index}</td><td>${escapeHtml(row.kind)}</td><td>${escapeHtml(row.summary)}</td>`;
      tr.addEventListener("click", () => selectEvent(row.index));
      el.eventTable.appendChild(tr);
    });
  }

  function escapeHtml(value) {
    return String(value)
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;");
  }

  async function bootstrap() {
    if (!state.trace) {
      return;
    }
    const payload = await fetchJson(`/api/trace/${encodeURIComponent(state.trace)}/bootstrap`);
    el.summary.textContent = `${payload.summary.path} | version ${payload.summary.version} | frames ${payload.summary.frames} | events ${payload.summary.events}`;
    state.selectedFrameId = payload.selectedFrameId;
    state.selectedEventIndex = payload.selectedEventIndex;
    renderTree(payload.frameTree);
    applyFramePayload(payload.frameDetail);
  }

  function applyFramePayload(payload) {
    state.selectedEventIndex = payload.selectedEventIndex ?? null;
    state.targets = payload.targets || {};
    updateNavButtons();
    renderEvents(payload.events || []);
    el.detail.textContent = payload.detail || "";
    el.bytecodeContent.textContent = payload.bytecodeContent || "";
    el.sourceContent.textContent = payload.sourceContent || "";
    renderTreeSelection();
  }

  function renderTreeSelection() {
    document.querySelectorAll(".tree-node").forEach((button) => {
      button.classList.toggle("is-selected", Number(button.dataset.frameId) === state.selectedFrameId);
    });
  }

  async function selectFrame(frameId, preferredEventIndex = state.selectedEventIndex) {
    state.selectedFrameId = frameId;
    const params = new URLSearchParams({
      detail: state.detailMode,
      top: state.topViewMode,
      search: state.search,
    });
    if (preferredEventIndex !== null && preferredEventIndex !== undefined) {
      params.set("event", String(preferredEventIndex));
    }
    const payload = await fetchJson(`/api/trace/${encodeURIComponent(state.trace)}/frame/${frameId}?${params.toString()}`);
    applyFramePayload(payload);
  }

  async function selectEvent(eventIndex) {
    state.selectedEventIndex = eventIndex;
    await selectFrame(state.selectedFrameId, eventIndex);
  }

  async function navigate(action) {
    const payload = await fetchJson(`/api/trace/${encodeURIComponent(state.trace)}/navigate`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action, eventIndex: state.selectedEventIndex }),
    });
    if (payload.frameId === null || payload.frameId === undefined) {
      return;
    }
    await selectFrame(payload.frameId, payload.eventIndex);
  }

  function bindEvents() {
    el.traceSelector?.addEventListener("change", async (event) => {
      state.trace = event.target.value;
      state.selectedFrameId = null;
      state.selectedEventIndex = null;
      await bootstrap();
    });

    el.eventSearch?.addEventListener("input", async (event) => {
      state.search = event.target.value;
      if (state.selectedFrameId !== null) {
        await selectFrame(state.selectedFrameId, state.selectedEventIndex);
      }
    });

    Object.entries(el.topViewButtons).forEach(([key, button]) => {
      button.addEventListener("click", async () => {
        state.topViewMode = key;
        setPaneMode();
        if (state.selectedFrameId !== null && key === "events") {
          await selectFrame(state.selectedFrameId, state.selectedEventIndex);
        }
      });
    });

    Object.entries(el.detailButtons).forEach(([key, button]) => {
      button.addEventListener("click", async () => {
        state.detailMode = key;
        setPaneMode();
        if (state.selectedFrameId !== null) {
          await selectFrame(state.selectedFrameId, state.selectedEventIndex);
        }
      });
    });

    el.navButtons.back.addEventListener("click", () => navigate("back"));
    el.navButtons.next.addEventListener("click", () => navigate("next"));
    el.navButtons.stepInto.addEventListener("click", () => navigate("step_into"));
    el.navButtons.stepOver.addEventListener("click", () => navigate("step_over"));
    el.navButtons.stepOut.addEventListener("click", () => navigate("step_out"));
  }

  bindEvents();
  setPaneMode();
  bootstrap().catch((error) => {
    el.summary.textContent = `Failed to load trace: ${error.message}`;
  });
})();
