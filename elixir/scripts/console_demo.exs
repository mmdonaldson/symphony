# Run with mix run --no-start scripts/console_demo.exs. No network or Codex account required.
alias SymphonyElixir.{HttpServer, Workflow}
alias SymphonyElixir.Tracker.Issue

root = Path.join(System.tmp_dir!(), "symphony-demo-" <> Base.encode16(:crypto.strong_rand_bytes(12)))
File.mkdir!(root)
File.chmod!(root, 0o700)
File.cp!(Path.join(__DIR__, "demo_worker.py"), Path.join(root, "worker.py"))
workflow = Path.join(root, "WORKFLOW.md")

File.write!(workflow, """
---
tracker:
  kind: memory
workspace:
  root: #{Jason.encode!(Path.join(root, "workspaces"))}
observability:
  dashboard_enabled: false
server:
  port: 0
polling:
  interval_ms: 1000
codex:
  approval_policy: on-request
  command: python3 ../../worker.py
---
{{ issue.description }}
""")

tasks = [
  {"Retry webhooks", "Retry HTTP 429 responses with bounded backoff."},
  {"Build index", "Rebuild the local search index and verify its record count."},
  {"Validate exports", "Keep local dates intact on export."},
  {"Check cache expiry", "Check that expired records are never returned."},
  {"Test navigation", "Allow keyboard navigation between search results."}
]

issues =
  for {{title, description}, n} <- Enum.with_index(tasks, 1) do
    id = "DEMO-#{n}"
    %Issue{id: id, identifier: id, title: title, description: description, state: "Todo", dispatchable: true}
  end

password = Base.url_encode64(:crypto.strong_rand_bytes(24))
System.put_env("SYMPHONY_CONSOLE_PASSWORD", password)
System.put_env("SYMPHONY_CONSOLE_HISTORY", Path.join(root, "history.json"))
Workflow.set_workflow_file_path(workflow)
Application.put_env(:symphony_elixir, :memory_tracker_issues, issues)
Application.put_env(:symphony_elixir, :log_file, Path.join(root, "demo.log"))
{:ok, _} = Application.ensure_all_started(:symphony_elixir)
IO.puts("Simulated workers at http://127.0.0.1:#{HttpServer.bound_port()}/sessions")
IO.puts("Username operator\nPassword #{password}")
IO.puts("Temporary logs and history in #{root}")
Process.sleep(:infinity)
