defmodule SymphonyElixir.SessionControl do
  @moduledoc """
  Address live turns without sharing the Codex port or persisting control handles.

  Registry exposes only a snapshot for the UI. The worker that owns the port
  serializes operator actions with Codex notifications and validates them again
  at execution time. Killing the worker removes its registration automatically.
  """

  alias SymphonyElixir.SessionHistory

  @empty %{turn: nil, approval: nil}
  @wait_ms 3_000
  @command "item/commandExecution/requestApproval"
  @files "item/fileChange/requestApproval"

  defstruct [:id, :thread, :turn, :policy, :pending, :stopping, approvals: []]
  @type t :: %__MODULE__{}

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :supervisor}

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(_opts), do: Registry.start_link(keys: :unique, name: __MODULE__)

  @spec state(String.t()) :: map()
  def state(id) do
    case Registry.lookup(__MODULE__, id) do
      [{_, snapshot}] -> snapshot
      [] -> @empty
    end
  end

  @spec dispatch(String.t(), String.t(), String.t(), String.t()) :: :ok | {:error, atom()}
  def dispatch(id, turn, action, value) do
    case Registry.lookup(__MODULE__, id) do
      [{pid, %{turn: ^turn}}] when is_binary(turn) ->
        deadline = System.monotonic_time(:millisecond) + @wait_ms
        GenServer.call(pid, {__MODULE__, id, turn, deadline, action, value}, @wait_ms + 500)

      _ ->
        {:error, :stale_turn}
    end
  catch
    # A worker can exit before replying even if Codex saw the request.
    :exit, _ -> {:error, :not_confirmed}
  end

  @doc false
  @spec open(String.t() | nil, String.t(), String.t(), term()) :: t()
  def open(id, thread, turn, policy) do
    control = %__MODULE__{id: id, thread: thread, turn: turn, policy: policy}
    if id, do: {:ok, _} = Registry.register(__MODULE__, id, %{turn: turn, approval: nil})
    control
  end

  @doc false
  @spec close(t()) :: :ok
  def close(%{id: nil}), do: :ok
  def close(%{id: id}), do: Registry.unregister(__MODULE__, id)

  @doc false
  @spec request(t(), map()) :: {:ok, t()} | :blocked
  def request(control, %{"method" => method, "id" => raw, "params" => params})
      when method in [@command, @files] and is_map(params) and (is_integer(raw) or is_binary(raw)) do
    with %{id: id, thread: thread, turn: turn, policy: policy} when is_binary(id) <- control,
         true <- policy in ["on-request", "untrusted", "on-failure"],
         %{"threadId" => ^thread, "turnId" => ^turn} <- params,
         true <- valid_choices?(params["availableDecisions"]),
         true <- length(control.approvals) < 16,
         false <- Enum.any?(control.approvals, &(&1.raw == raw)),
         {:ok, text} <- describe(method, params) do
      approval = %{raw: raw, id: nonce(), text: text}
      {:ok, publish(%{control | approvals: control.approvals ++ [approval]})}
    else
      _ -> :blocked
    end
  end

  def request(_, _), do: :blocked

  defp valid_choices?(nil), do: true
  defp valid_choices?(choices), do: is_list(choices) and "accept" in choices and "decline" in choices

  # Do not ask the operator to authorize a truncated, secret-bearing or ambiguous command.
  defp describe(method, params) do
    {label, target, keys} =
      if method == @command do
        {"Run command", params["command"], ~w(cwd networkApprovalContext additionalPermissions reason)}
      else
        {"Allow file changes under", params["grantRoot"], ~w(itemId reason)}
      end

    fields = for key <- keys, params[key] != nil, do: key <> " " <> Jason.encode!(params[key])
    text = Enum.join([label <> " " <> Jason.encode!(target) | fields], "\n")

    if visible?(target, text) do
      {:ok, text}
    else
      :blocked
    end
  end

  defp visible?(target, text) do
    is_binary(target) and String.trim(target) != "" and target == SessionHistory.redact(target) and text == SessionHistory.redact(text) and
      not String.match?(text, ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}]/u)
  end

  defp nonce, do: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

  defp publish(control) do
    approval = if first = List.first(control.approvals), do: Map.take(first, [:id, :text])
    snapshot = %{turn: control.turn, approval: approval}
    Registry.update_value(__MODULE__, control.id, fn _ -> snapshot end)
    control
  end

  @doc false
  @spec resolved(t(), term()) :: t()
  def resolved(%{thread: thread} = control, %{"threadId" => thread, "requestId" => raw}) when control.id != nil do
    publish(%{control | approvals: Enum.reject(control.approvals, &(&1.raw == raw))})
  end

  def resolved(control, _), do: control

  @doc false
  @spec handle(t(), GenServer.from(), tuple(), (map() -> term())) :: t()
  def handle(control, from, {__MODULE__, id, turn, deadline, action, value}, send_rpc) do
    cond do
      not current?(control, id, turn, deadline) ->
        reject(control, from, :stale_turn)

      control.pending != nil or control.stopping != nil ->
        reject(control, from, :busy)

      action in ["approve", "decline"] ->
        decide(control, from, action, value, send_rpc)

      action == "interrupt" or (action == "steer" and valid_text?(value)) ->
        submit(control, from, action, value, send_rpc)

      true ->
        reject(control, from, :invalid_input)
    end
  end

  defp current?(control, id, turn, deadline) do
    control.id == id and control.turn == turn and deadline >= System.monotonic_time(:millisecond)
  end

  defp valid_text?(value) do
    is_binary(value) and byte_size(value) <= 8_192 and String.valid?(value) and String.trim(value) != ""
  end

  defp reject(control, from, reason) do
    GenServer.reply(from, {:error, reason})
    control
  end

  defp decide(%{approvals: [%{id: id, raw: raw} | rest]} = control, from, action, id, send_rpc) do
    decision = if action == "approve", do: "accept", else: "decline"
    send_rpc.(%{id: raw, result: %{decision: decision}})
    next = publish(%{control | approvals: rest})
    SessionHistory.append(control.id, "system", if(action == "approve", do: "Approved once", else: "Declined request"))
    GenServer.reply(from, :ok)
    next
  end

  defp decide(control, from, _, _, _), do: reject(control, from, :stale_approval)

  defp submit(control, from, action, value, send_rpc) do
    id = nonce()

    params =
      if action == "interrupt" do
        %{threadId: control.thread, turnId: control.turn}
      else
        %{threadId: control.thread, expectedTurnId: control.turn, input: [%{type: "text", text: value}]}
      end

    send_rpc.(%{id: id, method: "turn/" <> action, params: params})
    Process.send_after(self(), {:control_timeout, id}, @wait_ms)
    %{control | pending: %{id: id, from: from, action: action, value: value}}
  end

  @doc false
  @spec response(t(), term()) :: t()
  def response(%{pending: %{id: id} = pending} = control, %{"id" => id} = payload) do
    turn = control.turn
    next = %{control | pending: nil}

    case {pending.action, payload} do
      {"steer", %{"result" => %{"turnId" => ^turn}}} ->
        SessionHistory.append(control.id, "user", pending.value)
        GenServer.reply(pending.from, :ok)
        next

      {"interrupt", %{"result" => result}} when is_map(result) ->
        SessionHistory.append(control.id, "system", "Interrupt acknowledged")
        GenServer.reply(pending.from, :ok)
        %{next | stopping: id}

      _ ->
        reject(next, pending.from, :rejected)
    end
  end

  def response(control, _), do: control

  @doc false
  @spec timeout(t(), String.t()) :: t() | :stop
  def timeout(%{stopping: id}, id), do: :stop

  def timeout(%{pending: %{id: id} = pending} = control, id) do
    if pending.action == "interrupt", do: :stop, else: reject(%{control | pending: nil}, pending.from, :not_confirmed)
  end

  def timeout(control, _), do: control

  @doc false
  @spec outcome(t(), term()) :: term()
  def outcome(control, result) do
    if control.pending, do: GenServer.reply(control.pending.from, {:error, :not_confirmed})

    cond do
      control.stopping || match?(%{action: "interrupt"}, control.pending) ->
        {:error, :operator_stopped}

      control.approvals != [] and result == {:error, :turn_timeout} ->
        {:error, {:approval_required, %{"reason" => "Approval timed out"}}}

      true ->
        result
    end
  end
end
