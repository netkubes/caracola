defmodule Caracola.Call.Counter do
  @moduledoc false
  # Slots for `max_calls`. The slot is taken before the call process exists,
  # so two callers cannot both pass the check. It is given back once, when
  # that process exits: `terminate/2` does not run if the process is killed,
  # so a monitor releases the slot in that case too. The monitors are spread
  # among one process per scheduler, by the pid of the call: every call
  # sends a monitor request and receives a DOWN message.

  use GenServer

  @table :caracola_calls
  @partitions __MODULE__.Partitions

  @doc false
  # The partitioned monitors, to start under the application supervisor
  def child_spec(_) do
    %{
      id: __MODULE__,
      start:
        {PartitionSupervisor, :start_link,
         [
           [
             child_spec: %{id: __MODULE__, start: {__MODULE__, :start_link, [nil]}},
             name: @partitions,
             partitions: partitions(),
             with_arguments: fn [nil], partition -> [partition] end
           ]
         ]},
      type: :supervisor
    }
  end

  @doc false
  def start_link(partition), do: GenServer.start_link(__MODULE__, partition)

  defp partitions, do: System.schedulers_online()

  # PartitionSupervisor routes a pid key with :erlang.phash2/2
  defp partition(pid), do: :erlang.phash2(pid, partitions())

  @impl true
  def init(partition) do
    ensure_table()

    for [pid] <- :ets.match(@table, {:"$1", :_}), is_pid(pid), partition(pid) == partition do
      GenServer.cast(self(), {:monitor, pid})
    end

    {:ok, nil}
  end

  @doc false
  # `:ok` if this caller took a slot, `:full` if `max` is already reached.
  def reserve(service, max) when is_integer(max) and max > 0 do
    ref = ref(service)

    if :atomics.add_get(ref, 1, 1) > max do
      :atomics.sub(ref, 1, 1)
      :full
    else
      :ok
    end
  end

  @doc false
  # Gives back a slot that never belonged to a process (`:ignore`, a failed
  # start). A running process gives its slot back with `drop/1`.
  def release(service) do
    ref = ref(service)
    if :atomics.sub_get(ref, 1, 1) < 0, do: :atomics.add(ref, 1, 1)
    :ok
  end

  @doc false
  # Creates the counter of a service, when it starts
  def init_service(service) do
    ref(service)
    :ok
  end

  # The counter of a service: an atomic, created once (the first insert
  # wins a race) and cached in a persistent term. Every call of every
  # scheduler updates it, and an ETS row would serialize them.
  defp ref(service) do
    key = {__MODULE__, service}

    case :persistent_term.get(key, nil) do
      nil ->
        :ets.insert_new(@table, {{:counter, service}, :atomics.new(1, signed: true)})
        [{_, ref}] = :ets.lookup(@table, {:counter, service})
        :persistent_term.put(key, ref)
        ref

      ref ->
        ref
    end
  end

  @doc false
  # Remembers `pid` as the owner of the slot taken for `service`.
  def track(service, pid) when is_pid(pid) do
    :ets.insert(@table, {pid, service})

    try do
      GenServer.cast({:via, PartitionSupervisor, {@partitions, pid}}, {:monitor, pid})
    catch
      :error, _ -> :ok
    end

    :ok
  end

  @doc false
  # Releases the slot of `pid` at most once.
  def drop(pid) when is_pid(pid) do
    case :ets.take(@table, pid) do
      [{^pid, service}] -> release(service)
      [] -> :ok
    end
  end

  @impl true
  def handle_cast({:monitor, pid}, state) do
    if :ets.member(@table, pid), do: Process.monitor(pid)
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    drop(pid)
    {:noreply, state}
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
        catch
          :error, :badarg -> @table
        end

      _tid ->
        @table
    end
  end
end
