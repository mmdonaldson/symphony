defmodule SymphonyElixir.SessionHistory do
  @moduledoc """
  Bounded, newest-first session history. The worker sends events in order. Only
  allowlisted visible fields enter snapshots. Raw wire data, reasoning and tool
  arguments never form part of the public record.

  Persistence is optional. The configured file must be in a trusted directory
  outside agent workspaces. Redaction is best effort, not a security boundary.
  """
  use GenServer

  require Logger

  @max_runs 32
  @max_events 128
  @max_run_bytes 128 * 1024
  @max_text_bytes 16 * 1024
  @kinds ~w(user assistant command output diff plan system)
  @statuses ~w(completed failed stopped blocked)

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts[:path], name: Keyword.get(opts, :name, __MODULE__))

  @spec start_run(String.t(), String.t(), String.t(), String.t(), GenServer.server()) :: :ok
  def start_run(id, identifier, title, prompt, server \\ __MODULE__) do
    GenServer.cast(server, {:start, id, identifier, title, prompt})
  end

  @spec record(String.t(), map(), GenServer.server()) :: :ok
  def record(id, message, server \\ __MODULE__) do
    # Do not enqueue arbitrary raw protocol payloads on the shared server.
    case message do
      %{payload: %{"method" => method, "params" => params}} when is_map(params) ->
        GenServer.cast(server, {:update, id, decode(method, params)})

      _ ->
        :ok
    end
  end

  @spec append(String.t(), atom() | String.t(), String.t(), GenServer.server()) :: :ok
  def append(id, kind, text, server \\ __MODULE__) do
    GenServer.cast(server, {:update, id, [{to_string(kind), text, nil, :new}]})
  end

  @spec finish(String.t(), atom() | String.t(), GenServer.server()) :: :ok
  def finish(id, status, server \\ __MODULE__) do
    GenServer.cast(server, {:update, id, [{:finish, to_string(status)}]})
  end

  @doc "Close orphaned runs when the scheduler and its task supervisor restart together."
  @spec stop_running(GenServer.server()) :: :ok
  def stop_running(server \\ __MODULE__), do: GenServer.cast(server, :stop_running)

  @spec list(GenServer.server()) :: [map()]
  def list(server \\ __MODULE__), do: GenServer.call(server, :list)

  @spec redact(term()) :: String.t()
  def redact(text) when is_binary(text) do
    text
    |> cap()
    |> String.replace(~r/\e\[[\d;]*[a-zA-Z]/, "")
    |> String.replace(~r/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/s, "[redacted]")
    |> String.replace(~r{(https?://)[^/\s@]+@}i, "\\1[redacted]@")
    |> String.replace(~r/\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|glpat-|AKIA)[\w-]+/, "[redacted]")
    |> String.replace(~r/--(?:access-token|token|password|secret|api-key|client-secret)\s+.*/i, "[redacted]")
    |> String.replace(~r/\b(?:Bearer|Basic)\s+[a-zA-Z0-9._+\/=~-]+/i, "[redacted]")
    |> String.replace(~r/((?:token|secret|password|passwd|api[_-]?key|authorization|cookie|credential|private[_-]?key|[_-]pat)[\\"']*\s*[:=]\s*).*/i, "\\1[redacted]")
    |> cap()
  end

  def redact(_), do: ""

  @impl true
  def init(path) do
    Process.flag(:trap_exit, true)
    {:ok, %{runs: restore(path), path: path, dirty: false}}
  end

  @impl true
  def handle_call(:list, _from, state), do: {:reply, snapshot(state.runs), state}

  @impl true
  def handle_cast(:stop_running, state) do
    runs =
      Enum.map(state.runs, fn
        %{status: "running"} = run -> apply_event({:finish, "stopped"}, run)
        run -> run
      end)

    {:noreply, update(state, runs)}
  end

  def handle_cast({:start, id, identifier, title, prompt}, state) do
    run = %{
      id: id,
      identifier: redact(identifier),
      title: redact(title),
      started_at: now(),
      status: "running",
      tokens: 0,
      events: []
    }

    previous = Enum.reject(state.runs, &(&1.id == id))
    runs = [apply_event({"user", prompt, nil, :new}, run) | previous]
    {:noreply, update(state, retain(runs))}
  end

  def handle_cast({:update, id, changes}, state) do
    runs =
      Enum.map(state.runs, fn
        %{id: ^id, status: "running"} = run -> Enum.reduce(changes, run, &apply_event/2)
        run -> run
      end)

    {:noreply, update(state, runs)}
  end

  @impl true
  def handle_info(:flush, state) do
    persist(state)
    {:noreply, %{state | dirty: false}}
  end

  @impl true
  def terminate(_, state), do: persist(state)

  # A long-running worker should not disappear because shorter runs finished.
  defp retain(runs) when length(runs) <= @max_runs, do: runs

  defp retain(runs) do
    oldest = runs |> Enum.reverse() |> Enum.find(List.last(runs), &(&1.status != "running"))
    List.delete(runs, oldest)
  end

  defp update(%{runs: runs} = state, runs), do: state

  defp update(%{path: path, dirty: false} = state, runs) when is_binary(path) do
    Process.send_after(self(), :flush, 1_000)
    %{state | runs: runs, dirty: true}
  end

  defp update(state, runs), do: %{state | runs: runs}

  defp decode("item/agentMessage/delta", params), do: [{"assistant", params["delta"], item_key(params), :delta}]
  defp decode("item/commandExecution/outputDelta", params), do: [{"output", params["delta"], item_key(params), :delta}]
  defp decode("turn/diff/updated", params), do: [{"diff", params["diff"], params["turnId"], :replace}]

  defp decode("turn/plan/updated", %{"plan" => plan} = params) when is_list(plan) do
    steps = for %{"step" => step, "status" => status} <- plan, is_binary(step) and is_binary(status), do: "[#{status}] #{step}"
    [{"plan", Enum.join(steps, "\n"), params["turnId"], :replace}]
  end

  defp decode(method, %{"item" => %{"type" => type} = item} = params) when method in ["item/started", "item/completed"] do
    key = {params["turnId"], item["id"]}

    case type do
      "agentMessage" -> [{"assistant", item["text"], key, :replace}]
      "commandExecution" -> [{"command", item["command"], key, :replace}, {"output", item["aggregatedOutput"], key, :replace}]
      _ -> []
    end
  end

  defp decode("thread/tokenUsage/updated", %{"tokenUsage" => %{"total" => total}}), do: [{:tokens, total}]
  defp decode("turn/completed", %{"usage" => usage}), do: [{:tokens, usage}]
  defp decode(_, _), do: []

  defp item_key(params), do: {params["turnId"], params["itemId"]}

  defp apply_event({:tokens, usage}, run) when is_map(usage) do
    case usage["totalTokens"] || usage["total_tokens"] do
      count when is_integer(count) -> %{run | tokens: max(run.tokens, count)}
      _ -> run
    end
  end

  defp apply_event({:finish, status}, run) when status in @statuses do
    %{run | status: status, events: public_events(run.events)}
  end

  defp apply_event({kind, text, key, mode}, run) when kind in @kinds and is_binary(text) and text != "" do
    index = if mode != :new, do: Enum.find_index(run.events, &(&1.kind == kind and &1.key == key))
    event = if index, do: Enum.at(run.events, index), else: %{kind: kind, key: key, raw: "", at: now()}
    # Coalesce before redacting. Credentials may span multiple deltas, and a
    # completed item replaces its earlier fragments even if outputs interleave.
    raw = if mode == :delta, do: cap(event.raw <> cap(text)), else: cap(text)
    event = %{kind: kind, key: key, at: event.at, text: redact(raw), raw: raw}
    events = if index, do: List.replace_at(run.events, index, event), else: [event | run.events]
    %{run | events: limit(events)}
  end

  defp apply_event(_, run), do: run

  defp limit(events) do
    events
    |> Enum.take(@max_events)
    |> Enum.reduce_while({[], @max_run_bytes}, fn event, {acc, remaining} ->
      size = max(byte_size(event.text), byte_size(Map.get(event, :raw, "")))
      if size <= remaining, do: {:cont, {[event | acc], remaining - size}}, else: {:halt, {acc, remaining}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp snapshot(runs), do: Enum.map(runs, &%{&1 | events: &1.events |> public_events() |> Enum.reverse()})
  defp public_events(events), do: Enum.map(events, &Map.take(&1, [:kind, :text, :at]))
  defp now, do: DateTime.to_iso8601(DateTime.utc_now())

  defp cap(text) when byte_size(text) > @max_text_bytes do
    prefix = binary_part(text, 0, @max_text_bytes - 20)
    String.replace_invalid(prefix) <> "\n… [truncated]"
  end

  defp cap(text), do: String.replace_invalid(text)

  defp persist(%{dirty: true, path: path, runs: runs}) do
    temporary = path <> ".tmp." <> Base.url_encode64(:crypto.strong_rand_bytes(12))

    write = fn file ->
      with :ok <- File.chmod(temporary, 0o600), do: IO.binwrite(file, JSON.encode_to_iodata!(snapshot(runs)))
    end

    with :ok <- File.mkdir_p(Path.dirname(path)),
         {:ok, result} <- File.open(temporary, [:write, :exclusive], write),
         :ok <- result,
         :ok <- File.rename(temporary, path) do
      :ok
    else
      {:error, reason} ->
        if reason != :eexist, do: File.rm(temporary)
        Logger.warning("Session history snapshot failed reason=#{inspect(reason)}")
    end
  end

  defp persist(_), do: :ok

  defp restore(nil), do: []

  defp restore(path) do
    # Never intern keys from disk. Treat missing, corrupt or oversized snapshots
    # as a cold start, without blocking the orchestration service.
    with {:ok, %{type: :regular, size: size}} when size <= 32 * 1024 * 1024 <- File.lstat(path),
         {:ok, bytes} <- File.read(path),
         {:ok, rows} when is_list(rows) <- JSON.decode(bytes) do
      for %{"id" => id, "identifier" => issue, "title" => title, "status" => status, "tokens" => tokens, "started_at" => start, "events" => events} <- Enum.take(rows, @max_runs),
          is_binary(id) and is_binary(issue) and is_binary(title),
          is_binary(start) and is_integer(tokens) and is_list(events) do
        %{
          id: cap(id),
          identifier: redact(issue),
          title: redact(title),
          status: if(status in @statuses, do: status, else: "stopped"),
          tokens: tokens,
          started_at: cap(start),
          events: restore_events(events)
        }
      end
    else
      _ -> []
    end
  end

  defp restore_events(events) do
    restored =
      for %{"kind" => kind, "text" => text, "at" => at} <- Enum.take(events, -@max_events), kind in @kinds and is_binary(text) and is_binary(at) do
        %{kind: kind, text: redact(text), at: cap(at)}
      end

    limit(Enum.reverse(restored))
  end
end
