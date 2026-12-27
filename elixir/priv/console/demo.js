// Standalone simulation. No commands, credentials, or remote services.
(() => {
  const root = document.getElementById("console");
  root.dataset.demo = "true";
  const start = Date.now();
  const examples = [
    ["Webhook delivery retries", "running", 3, 12846, [
      ["user", "Retry webhook delivery when an endpoint returns 429. Honour Retry-After and cap the wait at one minute."],
      ["assistant", "The dispatcher currently treats every 4xx response as final. I’ll keep that behaviour for other errors and handle rate limits separately."],
      ["command", "rg -n 'retryAfter|429' src/webhooks"],
      ["output", "src/webhooks/delivery.test.ts:74:  it('does not retry other 4xx errors')"],
      ["diff", "diff --git a/src/webhooks/delivery.ts b/src/webhooks/delivery.ts\n--- a/src/webhooks/delivery.ts\n+++ b/src/webhooks/delivery.ts\n@@ -32,3 +32,6 @@\n   const response = await send(event);\n+  if (response.status === 429) {\n+    return retry(event, Math.min(retryAfter(response), 60));\n+  }\n   if (response.status >= 400) return failed(event);\n   return delivered(event);"],
      ["assistant", "The retry delay now has a 60-second ceiling. I’m checking both date and numeric headers against the existing backoff tests."],
      ["command", "pnpm test webhooks/delivery"],
      ["output", "✓ handles 429 with numeric Retry-After\n✓ respects the 60s cap\n✓ does not retry other 4xx errors"]
    ]],
    ["Refresh search index", "running", 5, 8140, [
      ["user", "Verify the local index rebuild against the sample catalogue."],
      ["assistant", "The test catalogue is ready. The rebuild command needs permission to write to the local fixture directory."]
    ]],
    ["Cache invalidation on sign-out", "running", 7, 17124, [
      ["user", "Clear cached account data when a user signs out."],
      ["plan", "[completed] Locate the session cache\n[inProgress] Add a sign-out regression test\n[pending] Verify cross-tab behaviour"],
      ["command", "pnpm test auth/cache"],
      ["output", "✓ clears the token\n✓ resets the account cache"],
      ["assistant", "The local cache clears correctly. I’ll check the second tab now."]
    ]],
    ["CSV export date formats", "running", 10, 25753, [
      ["user", "Preserve the account time zone when exporting dates."],
      ["command", "pnpm test reports/csv"],
      ["output", "Running 18 test cases across 6 time zones…"],
      ["assistant", "I found a UTC conversion in the export mapper. I’m testing dates on both sides of midnight."]
    ]],
    ["Keyboard navigation", "running", 14, 36954, [
      ["user", "Allow arrow keys to move between search results."],
      ["assistant", "I’m extending the listbox tests to handle empty results, first and last positions, and Escape."],
      ["command", "pnpm test search/listbox"],
      ["output", "✓ returns focus to search on Escape"]
    ]],
    ["Remove legacy feature flag", "completed", 45, 30518, [
      ["user", "Remove the obsolete compact layout flag."],
      ["command", "pnpm test layouts"], ["output", "12 passed · 0 failed"],
      ["assistant", "Removed the old branch and the flag definition. All 12 layout tests passed."]
    ]],
    ["Billing test fixtures", "failed", 70, 1807, [
      ["user", "Validate the billing fixtures using a clean database."],
      ["command", "pnpm test billing --fixtures"], ["output", "Connection refused at localhost:5432"],
      ["system", "The fixture database was unavailable. No records were changed."]
    ]]
  ];
  const runs = examples.map(([title, status, age, tokens, entries], i) => {
    const started = start - age * 60000;
    return {
      title, status, tokens, id: "demo-" + i, identifier: "ENG-" + (348 - i),
      started_at: new Date(started).toISOString(), turn: status === "running" ? "turn-" + i : null,
      approval: i === 1 ? {id: "request-01", text: "pnpm index:rebuild --fixture ./tmp/catalogue"} : null,
      events: entries.map(([kind, text], j) => ({kind, text,
        at: new Date(started + j * 15000).toISOString()}))
    };
  });
  function append(run, kind, text) {
    run.events.push({kind, text, at: new Date().toISOString()});
    run.tokens += text.length;
  }

  const update = window.mountConsole(root, async ({run: id, action, value}) => {
    const run = runs.find(item => item.id === id);
    if (action === "interrupt") {
      append(run, "system", "Interrupted by the operator.");
      run.status = "stopped";
      run.turn = null;
    } else if (action === "steer") {
      append(run, "user", value);
      update(runs);
      await new Promise(resolve => setTimeout(resolve, 450));
      append(run, "assistant", "Instruction received. In a live session, Codex would now use this guidance for the current turn.");
    } else {
      const approved = action === "approve";
      append(run, "system", approved ? "Approved once." : "Request declined.");
      if (approved) {
        append(run, "command", run.approval.text);
        append(run, "output", "Indexed 120 sample records in 0.2s");
        append(run, "assistant", "The rebuilt index contains all 120 sample records.");
      }
      run.approval = null;
      run.status = approved ? "completed" : "stopped";
      run.turn = null;
    }
    update(runs);
  });
  root.querySelector(".sc-reset").onclick = () => location.reload();
  update(runs);
  const active = runs[0];
  setTimeout(() => {
    if (!active.turn) return;
    append(active, "output", "✓ parses HTTP dates\n4 passed · 0 failed");
    append(active, "assistant", "All four tests passed. I’ll check how the dispatcher handles a missing header next.");
    update(runs);
  }, 9500);
})();
