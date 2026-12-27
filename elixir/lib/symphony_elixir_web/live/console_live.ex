defmodule SymphonyElixirWeb.ConsoleLive do
  @moduledoc """
  Single-operator console. Poll bounded snapshots independently of the scheduler,
  and send only runs that changed since the last successful connection.
  """
  use Phoenix.LiveView, log: false

  alias SymphonyElixir.{Config, SessionControl, SessionHistory}

  @impl true
  def mount(_params, _session, socket) do
    if Config.console_password() do
      {:ok, assign(socket, previous: %{}, ready: false)}
    else
      {:ok, redirect(socket, to: "/")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main id="console" phx-hook="Console" phx-update="ignore">Connecting to Symphony…</main>
    """
  end

  @impl true
  def handle_event("ready", _, socket) do
    unless socket.assigns.ready, do: send(self(), :snapshot)
    {:noreply, assign(socket, ready: true, previous: %{}, initialized: false)}
  end

  def handle_event("control", %{"run" => id, "turn" => turn, "action" => action, "value" => value}, socket)
      when is_binary(id) and is_binary(turn) and is_binary(value) and action in ["steer", "approve", "decline", "interrupt"] do
    result = SessionControl.dispatch(id, turn, action, value)
    {:reply, reply(result), refresh(socket)}
  end

  def handle_event(_, _, socket), do: {:reply, %{error: "Invalid request."}, socket}

  @impl true
  def handle_info(:snapshot, socket) do
    socket = refresh(socket)
    Process.send_after(self(), :snapshot, 750)
    {:noreply, socket}
  end

  defp refresh(socket) do
    previous = socket.assigns.previous
    runs = Enum.map(SessionHistory.list(), &Map.merge(&1, SessionControl.state(&1.id)))
    current = Map.new(runs, &{&1.id, &1})

    if current == previous && socket.assigns[:initialized] do
      socket
    else
      changed = Enum.reject(runs, &(Map.get(previous, &1.id) == &1))

      socket
      |> push_event("runs", %{order: Enum.map(runs, & &1.id), changed: changed})
      |> assign(previous: current, initialized: true)
    end
  end

  defp reply(:ok), do: %{ok: true}
  defp reply({:error, :not_confirmed}), do: %{error: "No confirmation from Codex. Check the session before retrying."}
  defp reply({:error, :invalid_input}), do: %{error: "Enter a shorter, non-empty message."}
  defp reply({:error, :rejected}), do: %{error: "Codex rejected the request."}
  defp reply({:error, :busy}), do: %{error: "A request is already in progress."}
  defp reply({:error, _}), do: %{error: "This session or request has changed. Review it before retrying."}
end
