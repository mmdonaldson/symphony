defmodule SymphonyElixirWeb.ConsoleLiveTest do
  use SymphonyElixir.TestSupport
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias SymphonyElixir.{SessionControl, SessionHistory}
  @endpoint SymphonyElixirWeb.Endpoint

  setup do
    options = Application.fetch_env!(:symphony_elixir, @endpoint)

    on_exit(fn ->
      Application.delete_env(:symphony_elixir, :console_password)
      Application.put_env(:symphony_elixir, @endpoint, options)
    end)

    :ok
  end

  test "console is opt-in" do
    start_supervised!({HttpServer, port: 0})
    assert {:error, {:redirect, %{to: "/"}}} = live(build_conn(), "/sessions")
  end

  test "control access requires loopback, a password, and an active matching turn" do
    password = Base.url_encode64(:crypto.strong_rand_bytes(24))
    Application.put_env(:symphony_elixir, :console_password, password)
    assert {:error, :console_requires_loopback} = HttpServer.start_link(port: 0, host: "0.0.0.0")
    assert {:error, :console_requires_port} = HttpServer.start_link(port: nil)
    start_supervised!({HttpServer, port: 0})
    assert get(build_conn(), "/sessions").status == 401
    assert get(build_conn(), "/api/v1/state").status == 401

    id = "session-test"
    SessionHistory.start_run(id, "TEST-1", "Console test", "Exercise controls")
    SessionHistory.record(id, %{payload: %{"method" => "turn/diff/updated", "params" => %{"turnId" => "active", "diff" => "token=never-render-this"}}})
    conn = Plug.Conn.put_req_header(build_conn(), "authorization", "Basic " <> Base.encode64("operator:" <> password))
    {:ok, view, html} = live(conn, "/sessions")
    assert html =~ "mountConsole"
    refute html =~ password
    render_hook(view, "ready")
    assert_push_event(view, "runs", %{changed: changed})
    refute inspect(changed) =~ "never-render-this"
    assert Enum.any?(changed, &(&1.id == id))
    render_hook(view, "control", %{})
    assert_reply(view, %{error: "Invalid request."})
    payload = %{run: id, turn: "active", action: "steer", value: "Check the tests"}
    render_hook(view, "control", payload)
    assert_reply(view, %{error: "This session" <> _})
    # Exercise reply rendering independently of the port-level protocol tests.
    parent = self()

    worker =
      Task.async(fn ->
        control = SessionControl.open(id, "thread", "active", "on-request")
        send(parent, :ready)

        for reply <- [:ok, {:error, :busy}, {:error, :not_confirmed}, {:error, :invalid_input}, {:error, :rejected}] do
          receive do
            {:"$gen_call", from, {SessionControl, ^id, "active", _, "steer", "Check the tests"}} -> GenServer.reply(from, reply)
          end
        end

        SessionControl.close(control)
      end)

    assert_receive :ready

    for expected <- [
          %{ok: true},
          %{error: "A request is already in progress."},
          %{error: "No confirmation from Codex. Check the session before retrying."},
          %{error: "Enter a shorter, non-empty message."},
          %{error: "Codex rejected the request."}
        ] do
      render_hook(view, "control", payload)
      assert_reply(view, ^expected)
    end

    Task.await(worker)
    SessionHistory.finish(id, "completed")
    send(view.pid, :snapshot)
    assert_push_event(view, "runs", %{changed: [%{status: "completed"} | _]})
  end
end
