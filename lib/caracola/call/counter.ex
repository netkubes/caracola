defmodule Caracola.Call.Counter do
  @moduledoc false
  # Slots for `max_calls`. The slot is taken before the call process exists,
  # so two callers cannot both pass the check. It is given back once, when
  # that process exits: `terminate/2` does not run if the process is killed,
  # so a monitor releases the slot in that case too.

  use GenServer

  @table :caracola_calls

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init(_) do
    ensure_table()

    for [pid] <- :ets.match(@table, {:"$1", :_}), is_pid(pid) do
      send(self(), {:monitor, pid})
    end

    {:ok, nil}
  end

  @doc false
  # `:ok` if this caller took a slot, `:full` if `max` is already reached.
  def reserve(service, max) when is_integer(max) and max > 0 do
    ensure_table()
    :ets.insert_new(@table, {service, 0})
    count = :ets.update_counter(@table, service, {2, 1})

    if count > max do
      release(service)
      :full
    else
      :ok
    end
  end

  @doc false
  # Gives back a slot that never belonged to a process (`:ignore`, a failed
  # start). A running process gives its slot back with `drop/1`.
  def release(service) do
    ensure_table()

    if :ets.member(@table, service),
      do: :ets.update_counter(@table, service, {2, -1, 0, 0})

    :ok
  end

  @doc false
  # Remembers `pid` as the owner of the slot taken for `service`.
  def track(service, pid) when is_pid(pid) do
    ensure_table()
    :ets.insert(@table, {pid, service})

    try do
      send(__MODULE__, {:monitor, pid})
    catch
      :error, _ -> :ok
    end

    :ok
  end

  @doc false
  # Releases the slot of `pid` at most once.
  def drop(pid) when is_pid(pid) do
    ensure_table()

    case :ets.take(@table, pid) do
      [{^pid, service}] -> release(service)
      [] -> :ok
    end
  end

  @impl true
  def handle_info({:monitor, pid}, state) do
    if :ets.member(@table, pid), do: Process.monitor(pid)
    {:noreply, state}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    drop(pid)
    {:noreply, state}
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set])
        catch
          :error, :badarg -> @table
        end

      _tid ->
        @table
    end
  end
end
