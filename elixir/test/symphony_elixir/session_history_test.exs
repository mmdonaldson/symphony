defmodule SymphonyElixir.SessionHistoryTest do
  use ExUnit.Case, async: true

  alias SymphonyElixir.SessionHistory, as: History

  defp start_history(path \\ nil) do
    start_supervised!({History, path: path, name: nil})
  end

  defp record(pid, method, params) do
    History.record("one", %{payload: %{"method" => method, "params" => Map.put(params, "turnId", "t")}}, pid)
  end

  test "five simultaneous workers keep chronological transcripts and separate terminal states" do
    pid = start_history()

    ~w(completed blocked failed stopped running)
    |> Task.async_stream(fn id ->
      History.start_run(id, "Issue-#{id}", "Task", "Run tests", pid)
      for i <- 1..10, do: History.append(id, :system, "#{id} #{i}", pid)
      if id != "running", do: History.finish(id, id, pid)
      History.append(id, "assistant", "after finish", pid)
      History.list(pid)
    end)
    |> Enum.each(fn {:ok, _} -> :ok end)

    records = History.list(pid)
    assert length(records) == 5

    for run <- records do
      assert run.id == run.status
      assert hd(run.events).text == "Run tests"
      assert Enum.at(run.events, 10).text == "#{run.id} 10"
      assert length(run.events) == if(run.id == "running", do: 12, else: 11)
    end
  end

  test "interleaved deltas merge by item, canonical completions replace them, hidden events stay hidden" do
    pid = start_history()
    History.start_run("one", "S-1", "title", "prompt", pid)
    History.record("one", %{raw: "unstructured data"}, pid)
    record(pid, "item/started", %{"item" => %{"type" => "commandExecution", "id" => "c", "command" => "ls"}})
    record(pid, "item/commandExecution/outputDelta", %{"itemId" => "c", "delta" => "a"})
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "Read"})
    record(pid, "item/commandExecution/outputDelta", %{"itemId" => "c", "delta" => "b"})
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "ing"})
    [run] = History.list(pid)
    assert Enum.map(run.events, & &1.text) == ["prompt", "ls", "ab", "Reading"]
    record(pid, "item/completed", %{"item" => %{"type" => "commandExecution", "id" => "c", "command" => "ls", "aggregatedOutput" => "abc"}})
    record(pid, "item/completed", %{"item" => %{"type" => "agentMessage", "id" => "a", "text" => "Read!"}})
    record(pid, "item/completed", %{"item" => %{"type" => "reasoning", "text" => "not visible"}})
    record(pid, "arbitrary/method", %{"delta" => "unrecognized"})
    record(pid, "turn/diff/updated", %{"diff" => "first"})
    record(pid, "turn/diff/updated", %{"diff" => "latest"})
    record(pid, "turn/plan/updated", %{"plan" => [%{"step" => "Build", "status" => "completed"}]})
    record(pid, "thread/tokenUsage/updated", %{"tokenUsage" => %{"total" => %{"totalTokens" => 56}}})
    record(pid, "turn/completed", %{"usage" => %{"total_tokens" => 23}})
    record(pid, "turn/completed", %{"usage" => %{}})
    [run] = History.list(pid)
    assert run.tokens == 56
    assert Enum.map(run.events, &{&1.kind, &1.text}) == [{"user", "prompt"}, {"command", "ls"}, {"output", "abc"}, {"assistant", "Read!"}, {"diff", "latest"}, {"plan", "[completed] Build"}]
  end

  @tag :tmp_dir
  test "atomic snapshots are private, bounded to public data and recovered without reviving runs", %{tmp_dir: dir} do
    path = Path.join(dir, "history.json")
    File.write!(path, "bad data")
    pid = start_history(path)
    assert History.list(pid) == []

    History.start_run("one", "S-1", "title", "Bearer secret123", pid)
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "GITHUB_TO"})
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "KEN=secret123"})
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "secret456"})
    send(pid, :flush)
    [run] = History.list(pid)
    refute JSON.encode!(run) =~ "secret"
    refute File.read!(path) =~ "secret"
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    History.start_run("two", "S-2", "second", "test", pid)
    History.finish("two", :completed, pid)
    [completed, _] = History.list(pid)
    stop_supervised!(History)
    assert [completed, %{run | status: "stopped"}] == History.list(start_history(path))
  end

  @tag :tmp_dir
  test "persistence failure does not prevent live monitoring", %{tmp_dir: dir} do
    pid = start_history(dir)
    History.start_run("one", "S-1", "task", "run", pid)
    send(pid, :flush)
    assert [%{id: "one"}] = History.list(pid)
  end

  test "secrets and escaped credentials are masked" do
    for value <- [
          "API_KEY=secret123",
          "cli --token secret123",
          "Authorization: Bearer secret123",
          "ghp_secret123",
          "https://user:secret123@localhost",
          "-----BEGIN OPENSSH PRIVATE KEY-----\nsecret123\n-----END OPENSSH PRIVATE KEY-----",
          ~s({"password":"secret123"}),
          JSON.encode!(~s({"token":"secret123"})),
          "\e[32mPASSWORD\e[0m=secret123"
        ] do
      refute History.redact(value) =~ "secret123"
    end

    assert History.redact(nil) == ""
  end

  test "scheduler restart closes only orphaned workers and ignores late messages" do
    pid = start_history()
    History.start_run("one", "S-1", "Job", "input", pid)
    History.start_run("two", "S-2", "Job", "input", pid)
    History.finish("two", "completed", pid)
    History.stop_running(pid)
    record(pid, "item/agentMessage/delta", %{"itemId" => "a", "delta" => "late"})
    assert [%{status: "completed"}, %{status: "stopped", events: [%{text: "input"}]}] = History.list(pid)
    History.start_run("three", "S-3", "Job", "input", pid)
    assert [%{status: "running"} | _] = History.list(pid)
  end

  test "a burst of short jobs does not evict an older running worker" do
    pid = start_history()
    History.start_run("old", "S-0", "long-running", "run", pid)

    for i <- 1..40 do
      History.start_run("#{i}", "S-#{i}", "short", "run", pid)
      History.finish("#{i}", :completed, pid)
    end

    assert List.last(History.list(pid)).id == "old"
  end

  test "newest runs win, events stay bounded and truncation preserves UTF-8" do
    pid = start_history()
    for i <- 1..35, do: History.start_run("#{i}", "S-#{i}", "task", "", pid)
    for _ <- 1..150, do: History.append("35", :assistant, "yes", pid)
    for _ <- 1..11, do: History.append("34", :output, String.duplicate("寿", 6_000), pid)
    [a, b | other] = History.list(pid)
    assert length(other) == 30
    assert a.id == "35" and length(a.events) == 128
    assert b.id == "34" and length(b.events) == 8
    assert Enum.all?(b.events, &(String.valid?(&1.text) and String.ends_with?(&1.text, "[truncated]")))
    History.start_run("34", "S-34", "new", "input", pid)
    assert [%{id: "34", title: "new", events: [%{text: "input"}]} | _] = History.list(pid)
  end
end
