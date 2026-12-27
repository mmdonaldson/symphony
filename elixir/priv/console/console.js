// Shared by the LiveView hook and the offline demo. Only static markup enters
// innerHTML. All model output and issue metadata are treated as untrusted text.
(() => {
  const paths = {
    mark: "M2 9v6m5-10v14M12 2v20m5-17v14m5-10v6",
    menu: "M3 4h18v16H3zM9 4v16",
    search: "M18 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0Zm-2 5 5 6",
    clock: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM12 7v6l3 1",
    tokens: "M12 2 2 7l10 5 10-5ZM2 12l10 5 10-5M2 17l10 5 10-5",
    conversation: "M3 4h18v13H9l-6 4Z",
    terminal: "m4 6 6 6-6 6m9 0h7",
    diff: "M14 3H5v18h14V8ZM14 3v5h5m-11 5h3m-1.5-1.5v3M8 17h3",
    plan: "m3 6 2 2 3-4m-5 9 2 2 3-4m3-5h10m-10 7h10M3 20h18",
    stop: "M6 6h12v12H6z",
    up: "M12 20V4m-7 7 7-7 7 7",
    history: "M4 11a8 8 0 1 1 1.5 6M4 5v6h6",
    arrow: "M4 12h16m-6-6 6 6-6 6",
    running: "M12 3a9 9 0 1 1-9 9",
    blocked: "M12 3 2 20h20ZM12 9v4m0 3v.2",
    completed: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM8 12l3 3 5-6",
    failed: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM9 9l6 6m0-6-6 6",
    stopped: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM7 12h10",
    system: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM12 11v5m0-9v.1",
    user: "M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0ZM4 21a8 7 0 0 1 16 0",
    assistant: "M3 5h18v14H3ZM7 9l3 3-3 3m6 0h4",
    close: "M6 6l12 12M6 18 18 6"
  };
  function icon(name) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("aria-hidden", "true");
    const path = document.createElementNS(svg.namespaceURI, "path");
    path.setAttribute("d", paths[name] || paths.stopped);
    svg.append(path);
    return svg;
  }
  function node(tag, className, ...children) {
    const element = document.createElement(tag);
    element.className = className;
    element.append(...children);
    return element;
  }
  const time = value => new Date(value).toLocaleTimeString([], {hour: "2-digit", minute: "2-digit"});
  const running = run => run.status === "running" || !!run.approval;
  const status = run => run.approval ? "blocked" : run.status;
  const labels = {running: "Running", blocked: "Needs input", completed: "Completed", failed: "Failed", stopped: "Stopped"};
  function statusLabel(run, compact = false) {
    const key = status(run);
    const badge = node("span", "sc-status " + key, icon(key));
    badge.title = labels[key] || key;
    if (!compact) badge.append(badge.title);
    else badge.setAttribute("aria-label", badge.title);
    return badge;
  }

  function transcriptItem({kind, text, at}) {
    const names = {assistant: "Codex", user: "Instruction", plan: "Plan", system: "Session"};
    if (kind === "command") return node("div", "sc-cmd", icon("terminal"), node("code", "", text));
    const line = node("article", "sc-event " + kind);
    const author = node("strong", "", names[kind] || kind);
    const header = node("div", "sc-event-head", author, node("time", "", time(at)));
    const content = node("div", "", header);
    if (kind === "plan") {
      const steps = {completed: "completed", inProgress: "running", pending: "stopped"};
      for (const step of text.split("\n")) {
        const match = /^\[(completed|inProgress|pending)\] (.*)$/.exec(step);
        if (match) {
          const [, state, label] = match;
          const badge = node("span", "sc-status " + steps[state], icon(steps[state]));
          badge.title = state;
          content.append(node("p", "", badge, label));
        } else content.append(node("p", "", step));
      }
    } else content.append(node("p", "", text));
    line.append(node("span", "sc-avatar", icon(kind)), content);
    return line;
  }
  function tabContent(tab, events) {
    const box = node("div", "sc-content " + tab);
    if (tab === "conversation") {
      for (const event of events) {
        box.append(transcriptItem(event));
      }
    } else if (tab === "terminal") {
      for (const event of events) {
        if (event.kind === "command") box.append(node("pre", "sc-command", "$ " + event.text));
        if (event.kind === "output") box.append(node("pre", "", event.text));
      }
    } else {
      for (const event of events) {
        box.append(node("h3", "", "Turn diff · " + time(event.at)));
        const diff = node("pre", "sc-patch");
        for (const line of event.text.split("\n")) {
          const style = /^(@@|diff --git|--- |\+\+\+ )/.test(line) ? "meta" :
            line.startsWith("+") ? "add" : line.startsWith("-") ? "del" : "";
          diff.append(node("span", style, line + "\n"));
        }
        box.append(diff);
      }
    }
    if (!box.childElementCount) {
      const empty = {conversation: "No messages yet", terminal: "No commands recorded", diff: "No file changes recorded"};
      box.append(node("div", "sc-empty", icon(tab), empty[tab]));
    }
    return box;
  }

  window.mountConsole = (root, send) => {
    const demo = root.hasAttribute("data-demo");
    root.classList.add("sc");
    root.innerHTML = `
      <button class="sc-scrim" aria-label="Close sessions"></button>
      <aside>
        <div class="sc-brand"><i data-icon="mark"></i>Symphony
          <button data-icon="close" aria-label="Close sidebar"></button>
        </div>
        <label class="sc-search"><i data-icon="search"></i><input type="search" placeholder="Find a session" aria-label="Find a session"><kbd>/</kbd></label>
        <nav aria-label="Sessions"></nav>
        <a href="/"><i data-icon="tokens"></i>Operations dashboard<i data-icon="arrow"></i></a>
      </aside>
      <section class="sc-pane">
        <div class="sc-bar">
          <button data-icon="menu" aria-label="Sessions" aria-expanded="false"></button>
          <span>Sessions</span><span class="sc-id"></span>
          <span class="sc-mode"></span>
          <button class="sc-reset" data-icon="history" aria-label="Reset demo" title="Reset demo">Reset</button>
        </div>
        <div class="sc-no-run">No sessions recorded yet</div>
        <section class="sc-detail" hidden>
          <header>
            <div class="sc-heading"><h1></h1><button class="sc-stop" data-icon="stop">Interrupt</button></div>
            <div class="sc-meta"></div>
            <div class="sc-tabs" role="group" aria-label="Session views">
              <button data-icon="conversation">Conversation</button>
              <button data-icon="diff">Diff</button>
              <button data-icon="terminal">Terminal</button>
            </div>
          </header>
          <section class="sc-stream" aria-label="Session content" tabindex="0"></section>
          <footer>
            <div class="sc-notice" role="status"></div>
            <div class="sc-approval" hidden>
              <strong>Approval requested</strong><pre tabindex="0"></pre>
              <div><button class="sc-decline">Decline</button><button class="sc-approve">Approve once</button></div>
            </div>
            <form>
              <textarea rows="1" aria-label="Steer Codex" placeholder="Send a follow-up to Codex…" maxlength="4000"></textarea>
              <button type="submit" data-icon="up" aria-label="Send instruction"></button>
            </form>
            <div class="sc-help"></div>
          </footer>
        </section>
      </section>
      <dialog aria-label="Interrupt session">
        <h2>Interrupt this session?</h2><p></p>
        <div><button class="sc-cancel">Cancel</button><button class="sc-confirm">Interrupt session</button></div>
      </dialog>`;
    const $ = selector => root.querySelector(selector);
    root.querySelectorAll("[data-icon]").forEach(el => el.prepend(icon(el.dataset.icon)));
    const search = $("input"), input = $("textarea"), stream = $(".sc-stream");
    const menu = $('button[data-icon="menu"]'), dialog = $("dialog"), nav = $("nav");
    const drafts = new Map(), pending = new Set();
    let runs = [], current, tab = "conversation", connected = true;
    let listKey, streamKey, approvalKey;
    const selected = () => runs.find(item => item.id === current);
    const notice = text => $(".sc-notice").textContent = text || "";
    $(".sc-reset").hidden = !demo;
    $("aside a").hidden = demo;
    const compact = matchMedia("(max-width: 760px)");
    function resetLayout() {
      root.classList.remove("sc-open");
      $(".sc-pane").inert = false;
      menu.setAttribute("aria-expanded", "false");
    }
    compact.addEventListener("change", resetLayout);
    function showMenu(show) {
      $(".sc-pane").inert = compact.matches && show;
      root.classList.toggle("sc-open", show);
      menu.setAttribute("aria-expanded", String(show));
      if (show) search.focus();
      else if (compact.matches) menu.focus();
      else if (document.activeElement === search) search.blur();
    }
    menu.onclick = () => showMenu(true);
    $(".sc-scrim").onclick = $("aside button").onclick = () => showMenu(false);
    function shortcuts(event) {
      if (event.key === "Escape" && !dialog.open) {
        if (document.activeElement === search && search.value) {
          event.preventDefault();
          search.value = "";
          sidebar();
        } else showMenu(false);
      }
      if (event.key === "/" && !dialog.open && !event.target.matches("textarea,input")) {
        event.preventDefault();
        showMenu(true);
      }
    }
    document.addEventListener("keydown", shortcuts);
    function select(id) {
      if (current && selected()) drafts.set(current, input.value);
      current = id;
      input.value = drafts.get(id) || "";
      notice("");
      if (root.classList.contains("sc-open")) showMenu(false);
      render();
    }
    function sidebar() {
      const term = search.value.trim().toLowerCase();
      const key = JSON.stringify([current, term, runs.map(r => [r.id, running(r), status(r), r.title, r.identifier])]);
      if (listKey === key) return;
      listKey = key;
      const filtered = runs.filter(r => [r.identifier, r.title, status(r)].join(" ").toLowerCase().includes(term));
      const groups = [
        ["Active", filtered.filter(running)],
        ["History", filtered.filter(r => !running(r))]
      ];
      const previous = nav.scrollTop;
      nav.replaceChildren();
      for (const [name, rows] of groups) {
        if (!rows.length) continue;
        nav.append(node("h2", "", name, node("span", "", String(rows.length))));
        for (const run of rows) {
          const row = node("button", "sc-row", statusLabel(run, true),
            node("span", "", node("strong", "", run.title), node("small", "", run.identifier, " · ", time(run.started_at))));
          row.setAttribute("aria-current", String(run.id === current));
          row.onclick = () => select(run.id);
          nav.append(row);
        }
      }
      if (!filtered.length) nav.append(node("p", "", term ? "No matching sessions" : "No sessions yet"));
      nav.scrollTop = previous;
    }
    search.oninput = sidebar;
    function renderStream(run) {
      const relevant = run.events.filter(event => {
        if (tab === "terminal") return event.kind === "command" || event.kind === "output";
        if (tab === "diff") return event.kind === "diff";
        return event.kind !== "diff" && event.kind !== "output";
      });
      const key = JSON.stringify([current, tab, relevant]);
      if (streamKey === key) return;
      const prev = stream.firstChild;
      const sameView = prev?.dataset.run === current && prev.classList.contains(tab);
      const follow = tab !== "diff" && (!sameView || stream.scrollHeight - stream.scrollTop - stream.clientHeight < 45);
      const top = sameView ? stream.scrollTop : 0;
      const content = tabContent(tab, relevant);
      content.dataset.run = current;
      stream.replaceChildren(content);
      stream.scrollTop = follow ? stream.scrollHeight : top;
      streamKey = key;
    }
    function renderControls(run) {
      const busy = pending.has(current);
      const canSend = connected && !busy && run.turn && running(run);
      $(".sc-stop").hidden = !running(run);
      $(".sc-stop").disabled = !canSend || !!run.approval;
      $(".sc-approval").hidden = !run.approval;
      const request = run.approval;
      const key = request && JSON.stringify([run.id, run.turn, request.id]);
      if (key !== approvalKey) {
        // Never retarget a focused or pressed button to a different approval.
        approvalKey = key;
        $(".sc-approval pre").textContent = request?.text || "";
        for (const action of ["approve", "decline"]) {
          const button = $(".sc-" + action);
          const next = button.cloneNode(true);
          next.onclick = () => {
            if (key && key === approvalKey) act(action, request.id);
          };
          button.replaceWith(next);
        }
      }
      $(".sc-approve").disabled = $(".sc-decline").disabled = !canSend;
      $("form").hidden = !!run.approval || !running(run);
      input.disabled = !canSend || !!run.approval;
      $("form button").disabled = input.disabled || !input.value.trim();
      $(".sc-help").textContent = !connected ? "Disconnected. Waiting for the server…" :
        busy ? "Sending…" : run.approval ? "" :
        run.status === "blocked" ? "This run is blocked. Resolve the issue in your tracker before retrying." :
        !running(run) ? "Read-only session history" :
        !run.turn ? "Waiting for an active turn" : "Enter to send · Shift + Enter for a new line";
    }
    function render() {
      const run = selected();
      sidebar();
      $(".sc-mode").textContent = demo ? "Simulated runs" : connected ? "Live" : "Disconnected";
      $(".sc-mode").classList.toggle("online", connected && !demo);
      $(".sc-no-run").hidden = !!run;
      $(".sc-detail").hidden = !run;
      $(".sc-id").textContent = run ? run.identifier : "";
      if (!run) {
        stream.replaceChildren();
        streamKey = approvalKey = null;
        $(".sc-approval pre").textContent = "";
        return;
      }
      $("h1").textContent = run.title;
      const timestamp = node("time", "", icon("clock"), "Started " + time(run.started_at));
      timestamp.title = new Date(run.started_at).toLocaleString();
      $(".sc-meta").replaceChildren(statusLabel(run), timestamp,
        node("span", "", icon("tokens"), Number(run.tokens || 0).toLocaleString() + " tokens"));
      root.querySelectorAll(".sc-tabs button").forEach(button => {
        button.setAttribute("aria-pressed", String(button.dataset.icon === tab));
      });
      renderControls(run);
      renderStream(run);
    }
    root.querySelectorAll(".sc-tabs button").forEach(button => {
      button.onclick = () => { tab = button.dataset.icon; render(); };
    });
    input.oninput = () => {
      input.style.height = "auto";
      input.style.height = input.scrollHeight + "px";
      renderControls(selected());
    };
    async function act(action, value) {
      const run = selected();
      if (!connected || !run?.turn || pending.has(current)) return;
      const id = run.id;
      pending.add(id);
      notice("");
      renderControls(run);
      try {
        await send({run: id, turn: run.turn, action, value});
        if (action === "steer") {
          drafts.delete(id);
          if (id === current) {
            input.value = "";
            input.style.height = "auto";
            tab = "conversation";
          }
        }
      } catch (error) {
        if (current === id) notice(error.message || "Could not reach this session.");
      } finally {
        pending.delete(id);
        render();
        if (action === "steer" && id === current) input.focus();
      }
    }
    $("form").onsubmit = event => {
      event.preventDefault();
      if (!input.disabled && input.value.trim()) act("steer", input.value.trim());
    };
    input.onkeydown = event => {
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
        event.preventDefault();
        $("form").requestSubmit();
      }
    };
    $(".sc-stop").onclick = () => {
      const {identifier, title} = selected();
      $("dialog p").textContent = identifier + " · " + title + " will stop. Changes already made will remain in the workspace.";
      dialog.showModal();
    };
    $(".sc-cancel").onclick = () => dialog.close();
    $(".sc-confirm").onclick = () => { dialog.close(); act("interrupt", ""); };

    function update(next, message) {
      const previous = selected();
      runs = next;
      if (dialog.open && (!selected()?.turn || selected().turn !== previous.turn || selected().approval)) dialog.close();
      for (const id of drafts.keys()) if (!runs.some(run => run.id === id)) drafts.delete(id);
      if (!selected() && (runs.length || current)) select(runs[0]?.id);
      else render();
      if (message) notice(message);
    }
    update.connected = online => { connected = online; render(); };
    update.destroy = () => {
      document.removeEventListener("keydown", shortcuts);
      compact.removeEventListener("change", resetLayout);
    };
    return update;
  };
})();
