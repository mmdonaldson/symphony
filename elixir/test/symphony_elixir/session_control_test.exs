defmodule SymphonyElixir.SessionControlTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.SessionControl

  @turn "turn-1"

  setup do
    root = Path.dirname(Workflow.workflow_file_path())
    %{root: root, id: "test-#{System.unique_integer([:positive])}"}
  end

  test "the worker interleaves steering, an unrelated notification and an interrupt", ctx do
    task =
      run(ctx, ~S"""
      read_rpc
      echo '{"method":"item/agentMessage/delta","params":{"delta":"still here"}}'
      echo "{\"id\":\"$id\",\"result\":{\"turnId\":\"turn-1\"}}"
      read_rpc
      echo "{\"id\":\"$id\",\"result\":{}}"
      echo '{"method":"turn/completed","params":{"turn":{"status":"interrupted"}}}'
      """)

    assert %{turn: @turn} = wait_state(ctx.id)
    assert {:error, :stale_turn} = SessionControl.dispatch(ctx.id, "earlier", "interrupt", "")
    assert {:error, :invalid_input} = dispatch(ctx, "steer", "  ")
    assert :ok = dispatch(ctx, "steer", "Focus on tests")
    assert_receive %{payload: %{"method" => "item/agentMessage/delta"}}
    assert :ok = dispatch(ctx, "interrupt")
    assert {:error, :operator_stopped} = Task.await(task)
    assert %{turn: nil} = SessionControl.state(ctx.id)

    assert [
             %{
               "method" => "turn/steer",
               "params" => %{
                 "threadId" => "thread",
                 "expectedTurnId" => @turn,
                 "input" => [%{"text" => "Focus on tests", "type" => "text"}]
               }
             },
             %{"method" => "turn/interrupt", "params" => %{"turnId" => @turn, "threadId" => "thread"}}
           ] = trace(ctx)
  end

  test "a rejected steer does not end the session", ctx do
    task =
      run(ctx, ~S"""
      read_rpc
      echo "{\"id\":\"$id\",\"error\":{\"code\":-32600}}"
      echo '{"method":"turn/completed"}'
      """)

    wait_state(ctx.id)
    assert {:error, :rejected} = dispatch(ctx, "steer", "hello")
    assert {:ok, _} = Task.await(task)
  end

  test "command and file approvals are scoped, queued and single use", ctx do
    task =
      run(ctx, ~S"""
      echo '{"id":42,"method":"item/commandExecution/requestApproval","params":{"command":"mix test","threadId":"thread","turnId":"turn-1","availableDecisions":["accept","decline"]}}'
      echo '{"id":"f","method":"item/fileChange/requestApproval","params":{"itemId":"patch-2","grantRoot":"src","threadId":"thread","turnId":"turn-1"}}'
      read_rpc
      read_rpc
      echo '{"method":"turn/completed"}'
      """)

    assert %{approval: %{id: command, text: text}} = wait_state(ctx.id, & &1.approval)
    assert text =~ "mix test"
    assert {:error, :stale_approval} = dispatch(ctx, "approve", "42")
    assert :ok = dispatch(ctx, "approve", command)
    assert %{approval: %{id: file, text: desc}} = wait_state(ctx.id, & &1.approval)
    assert desc =~ ~s(Allow file changes under "src")
    assert {:error, :stale_approval} = dispatch(ctx, "approve", command)
    assert :ok = dispatch(ctx, "decline", file)
    assert {:ok, _} = Task.await(task)

    assert [
             %{"id" => 42, "result" => %{"decision" => "accept"}},
             %{"id" => "f", "result" => %{"decision" => "decline"}}
           ] = trace(ctx)
  end

  test "foreign turns, redacted commands and reject policy do not become actionable", ctx do
    control = SessionControl.open(ctx.id, "thread", @turn, "on-request")

    request = %{
      "id" => 12,
      "method" => "item/commandExecution/requestApproval",
      "params" => %{"threadId" => "thread", "turnId" => @turn, "command" => "mix test"}
    }

    file = %{request | "method" => "item/fileChange/requestApproval", "params" => Map.put(request["params"], "itemId", "file-1")}
    assert :blocked = SessionControl.request(control, file)
    assert :blocked = SessionControl.request(control, put_in(file, ["params", "grantRoot"], " "))
    assert :blocked = SessionControl.request(control, put_in(file, ["params", "grantRoot"], "src/\u202Efolder"))
    assert :blocked = SessionControl.request(control, %{"method" => "execCommandApproval"})
    assert :blocked = SessionControl.request(control, put_in(request, ["params", "command"], "echo sk-secret"))
    assert :blocked = SessionControl.request(control, put_in(request, ["params", "threadId"], "other"))
    assert :blocked = SessionControl.request(control, put_in(request, ["params", "availableDecisions"], ["cancel"]))
    assert :blocked = SessionControl.request(%{control | policy: %{reject: %{sandbox_approval: true}}}, request)
    assert {:ok, pending} = SessionControl.request(control, request)
    assert :blocked = SessionControl.request(pending, request)
    assert pending == SessionControl.resolved(pending, %{"threadId" => "other", "requestId" => 12})
    assert control == SessionControl.resolved(pending, %{"threadId" => "thread", "requestId" => 12})
    assert %{approval: nil} = SessionControl.state(ctx.id)
    SessionControl.close(control)
  end

  test "an unanswered approval times out blocked rather than triggering retry", ctx do
    task =
      run(
        ctx,
        ~S"""
        echo '{"id":42,"method":"item/commandExecution/requestApproval","params":{"command":"mix test","threadId":"thread","turnId":"turn-1"}}'
        read_rpc
        """,
        120
      )

    assert {:error, {:approval_required, %{"reason" => "Approval timed out"}}} = Task.await(task)
    assert_receive %{event: :approval_required, reason: {:approval_required, _}}
    assert %{turn: nil, approval: nil} = SessionControl.state(ctx.id)
  end

  test "a worker lost during a request does not report success", ctx do
    task =
      Task.async(fn ->
        SessionControl.open(ctx.id, "thread", @turn, "on-request")

        receive do
          {:"$gen_call", _, _} -> :closed
        end
      end)

    wait_state(ctx.id)
    assert {:error, :not_confirmed} = dispatch(ctx, "steer", "Continue")
    assert :closed = Task.await(task)
  end

  test "a cancelled worker leaves no active control target", ctx do
    task =
      run(ctx, ~S"""
      read_rpc
      """)

    wait_state(ctx.id)
    Task.shutdown(task, :brutal_kill)
    assert %{turn: nil} = wait_state(ctx.id, &is_nil(&1.turn))
    assert {:error, :stale_turn} = dispatch(ctx, "interrupt")
  end

  test "timed-out and stale controls never leak across turns", ctx do
    control = SessionControl.open(ctx.id, "thread", @turn, "on-request")
    ref = make_ref()
    from = {self(), ref}
    now = System.monotonic_time(:millisecond)
    command = {SessionControl, ctx.id, @turn, now - 1, "interrupt", ""}
    assert ^control = SessionControl.handle(control, from, command, &flunk(inspect(&1)))
    assert_received {^ref, {:error, :stale_turn}}
    pending = %{control | pending: %{id: "r", action: "steer", from: from}}
    assert pending == SessionControl.handle(pending, from, put_elem(command, 3, now + 3000), &flunk(inspect(&1)))
    assert_received {^ref, {:error, :busy}}
    assert pending == SessionControl.timeout(pending, "older")
    assert pending == SessionControl.response(pending, %{"id" => "earlier"})
    assert control == SessionControl.timeout(pending, "r")
    assert_received {^ref, {:error, :not_confirmed}}
    interrupt = put_in(pending.pending.action, "interrupt")
    assert :stop = SessionControl.timeout(interrupt, "r")
    assert {:error, :operator_stopped} = SessionControl.outcome(interrupt, :ok)
    assert_received {^ref, {:error, :not_confirmed}}
    assert :stop = SessionControl.timeout(%{control | stopping: "r"}, "r")
    SessionControl.close(control)
  end

  defp run(ctx, script, timeout \\ 5000) do
    parent = self()
    workspace = Path.join(ctx.root, "workspace")
    binary = Path.join(ctx.root, "fake-codex")
    File.mkdir_p!(workspace)

    File.write!(
      binary,
      ~S"""
      #!/bin/sh
      set -eu
      read_rpc() {
        IFS= read -r line
        printf '%s\n' "$line" >>trace
        id=$(printf '%s' "$line" | sed 's/.*"id":"\([^"]*\)".*/\1/')
      }
      read -r init
      echo '{"id":1,"result":{}}'
      read -r initialized
      read -r thread
      echo '{"id":2,"result":{"thread":{"id":"thread"}}}'
      read -r turn
      echo '{"id":3,"result":{"turn":{"id":"turn-1"}}}'
      """ <> script
    )

    File.chmod!(binary, 0o700)

    write_workflow_file!(Workflow.workflow_file_path(),
      workspace_root: ctx.root,
      codex_command: binary,
      codex_approval_policy: "on-request",
      codex_turn_timeout_ms: timeout
    )

    issue = %Issue{id: "77", identifier: "MT-77", title: "Review"}
    Task.async(fn -> AppServer.run(workspace, "hello", issue, run_id: ctx.id, on_message: &send(parent, &1)) end)
  end

  defp trace(ctx) do
    Path.join(ctx.root, "workspace/trace") |> File.stream!() |> Enum.map(&Jason.decode!/1)
  end

  defp dispatch(ctx, action, value \\ ""), do: SessionControl.dispatch(ctx.id, @turn, action, value)

  defp wait_state(id, ready \\ & &1.turn) do
    Enum.find_value(1..200, fn _ ->
      state = SessionControl.state(id)

      if ready.(state) do
        state
      else
        Process.sleep(10)
        nil
      end
    end) || flunk("No matching turn state")
  end
end
