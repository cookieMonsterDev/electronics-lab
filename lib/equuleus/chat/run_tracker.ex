defmodule Equuleus.Chat.RunTracker do
  @moduledoc """
  Tracks in-flight `Equuleus.Chat.Agent` runs so ChatLive can reattach after
  a remount (e.g. Chat → Companies → Chat) without cancelling generation.

  State is keyed by `conversation_id` and includes the live `ref` / `task_pid`
  plus enough UI snapshot data (`turn_texts`, tool pills) to restore the
  streaming thread when the LiveView process is replaced.
  """

  use GenServer

  defstruct ref: nil,
            task_pid: nil,
            monitor_ref: nil,
            turn_texts: %{},
            tool_indicators: %{},
            pending_iteration: 0

  @type run :: %__MODULE__{
          ref: reference(),
          task_pid: pid(),
          monitor_ref: reference() | nil,
          turn_texts: %{optional(String.t()) => String.t()},
          tool_indicators: %{optional(non_neg_integer()) => list()},
          pending_iteration: non_neg_integer()
        }

  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  end

  @spec register(integer(), reference(), pid()) :: :ok
  def register(conversation_id, ref, task_pid)
      when is_integer(conversation_id) and is_reference(ref) and is_pid(task_pid) do
    GenServer.call(__MODULE__, {:register, conversation_id, ref, task_pid})
  end

  @spec get(integer()) :: run() | nil
  def get(conversation_id) when is_integer(conversation_id) do
    GenServer.call(__MODULE__, {:get, conversation_id})
  end

  @spec append_delta(integer(), non_neg_integer(), String.t()) :: :ok
  def append_delta(conversation_id, iteration, text)
      when is_integer(conversation_id) and is_integer(iteration) and is_binary(text) do
    GenServer.cast(__MODULE__, {:append_delta, conversation_id, iteration, text})
  end

  @spec record_turn_result(integer(), non_neg_integer(), list()) :: :ok
  def record_turn_result(conversation_id, iteration, tool_calls)
      when is_integer(conversation_id) and is_integer(iteration) and is_list(tool_calls) do
    GenServer.cast(__MODULE__, {:record_turn_result, conversation_id, iteration, tool_calls})
  end

  @spec finish(integer(), reference()) :: :ok
  def finish(conversation_id, ref)
      when is_integer(conversation_id) and is_reference(ref) do
    GenServer.cast(__MODULE__, {:finish, conversation_id, ref})
  end

  @doc """
  Terminates the supervised agent task (if any) and clears tracker state.
  Returns `{:ok, ref}` when a run was cancelled, or `:ok` when none was active.
  """
  @spec cancel(integer()) :: :ok | {:ok, reference()}
  def cancel(conversation_id) when is_integer(conversation_id) do
    GenServer.call(__MODULE__, {:cancel, conversation_id})
  end

  @doc """
  Cancels every tracked run. Used by tests so orphaned agent tasks (ChatLive
  no longer kills them on terminate) cannot outlive the SQL sandbox owner.
  """
  @spec cancel_all() :: :ok
  def cancel_all do
    GenServer.call(__MODULE__, :cancel_all)
  end

  @impl true
  def init(runs), do: {:ok, runs}

  # Two runs on one conversation would interleave their persisted turns, so
  # a new registration cancels whatever run was already in flight.
  @impl true
  def handle_call({:register, conversation_id, ref, task_pid}, _from, runs) do
    {_cancelled, runs} = cancel_run(runs, conversation_id)
    monitor_ref = Process.monitor(task_pid)
    run = %__MODULE__{ref: ref, task_pid: task_pid, monitor_ref: monitor_ref}
    {:reply, :ok, Map.put(runs, conversation_id, run)}
  end

  def handle_call({:get, conversation_id}, _from, runs) do
    {:reply, Map.get(runs, conversation_id), runs}
  end

  def handle_call({:cancel, conversation_id}, _from, runs) do
    case cancel_run(runs, conversation_id) do
      {nil, runs} -> {:reply, :ok, runs}
      {ref, runs} -> {:reply, {:ok, ref}, runs}
    end
  end

  def handle_call(:cancel_all, _from, runs) do
    Enum.each(Map.keys(runs), &cancel_run(runs, &1))

    {:reply, :ok, %{}}
  end

  @impl true
  def handle_cast({:append_delta, conversation_id, iteration, text}, runs) do
    case Map.get(runs, conversation_id) do
      nil ->
        {:noreply, runs}

      %__MODULE__{} = run ->
        key = "turn-#{iteration}"
        updated = Map.get(run.turn_texts, key, "") <> text

        run = %{
          run
          | turn_texts: Map.put(run.turn_texts, key, updated),
            pending_iteration: iteration
        }

        {:noreply, Map.put(runs, conversation_id, run)}
    end
  end

  def handle_cast({:record_turn_result, conversation_id, iteration, tool_calls}, runs) do
    case Map.get(runs, conversation_id) do
      nil ->
        {:noreply, runs}

      %__MODULE__{} = run ->
        turn_texts = Map.delete(run.turn_texts, "turn-#{iteration}")

        run =
          if tool_calls == [] do
            %{run | turn_texts: turn_texts, pending_iteration: iteration}
          else
            %{
              run
              | turn_texts: turn_texts,
                tool_indicators: Map.put(run.tool_indicators, iteration, tool_calls),
                pending_iteration: iteration + 1
            }
          end

        {:noreply, Map.put(runs, conversation_id, run)}
    end
  end

  def handle_cast({:finish, conversation_id, ref}, runs) do
    {:noreply, drop_run_if_ref(runs, conversation_id, ref)}
  end

  @impl true
  def handle_info({:DOWN, monitor_ref, :process, _pid, _reason}, runs) do
    runs =
      Enum.reduce(runs, %{}, fn {id, run}, acc ->
        if run.monitor_ref == monitor_ref do
          acc
        else
          Map.put(acc, id, run)
        end
      end)

    {:noreply, runs}
  end

  # The killed task can no longer report its own end, so every subscriber
  # (other tabs, remounted LiveViews) is told the run stopped here.
  defp cancel_run(runs, conversation_id) do
    case Map.pop(runs, conversation_id) do
      {nil, runs} ->
        {nil, runs}

      {%__MODULE__{ref: ref, task_pid: pid, monitor_ref: monitor_ref}, runs} ->
        Process.demonitor(monitor_ref, [:flush])
        _ = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, pid)
        Equuleus.Chat.broadcast_agent(conversation_id, {:agent_stopped, ref, :cancelled})
        {ref, runs}
    end
  end

  defp drop_run_if_ref(runs, conversation_id, ref) do
    case Map.get(runs, conversation_id) do
      %__MODULE__{ref: ^ref, monitor_ref: monitor_ref} ->
        Process.demonitor(monitor_ref, [:flush])
        Map.delete(runs, conversation_id)

      _ ->
        runs
    end
  end
end
