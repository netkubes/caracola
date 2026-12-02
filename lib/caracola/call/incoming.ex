defmodule Caracola.Call.Incoming do
  @moduledoc false
  # Messages received from the transports and handed over to their call
  # process without waiting for it. The transport process (a UDP worker, a
  # connection) stores the message here and sends its id to the call
  # process, which takes it. A call process busy with a slow callback does
  # not block the transport, and so the other calls it serves.
  #
  # Exactly one side owns each message: the call process if it takes the
  # row, or the sweeper. Every `@sweep` milliseconds the sweeper takes the
  # rows of call processes that are no longer alive (a call that stopped
  # just after being found, or that crashed) and hands them over again, and
  # answers 503 to the ones not taken within the timeout (5 seconds).

  use GenServer

  require Logger

  @table :caracola_incoming
  @sweep 100
  @retries 5

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc false
  def table, do: @table

  @doc false
  # Stores a message for `pid`, with its deadline and the times it has
  # been handed over again
  def put(msg, pid, retries) do
    timeout = Application.get_env(:caracola, :incoming_timeout, 5_000)
    deadline = System.monotonic_time(:millisecond) + timeout
    :ets.insert(@table, {msg.id, deadline, pid, retries, msg})
    :ok
  end

  @doc false
  # The message with this id, if nobody took it before
  def take(id) do
    case :ets.take(@table, id) do
      [{_id, _deadline, _pid, _retries, msg}] -> {:ok, msg}
      [] -> :error
    end
  end

  @impl true
  def init(nil) do
    Process.send_after(self(), :sweep, @sweep)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep()
    Process.send_after(self(), :sweep, @sweep)
    {:noreply, state}
  end

  @doc false
  def sweep do
    now = System.monotonic_time(:millisecond)
    # Only the keys, deadlines and pids: the messages are copied only when taken
    rows = :ets.select(@table, [{{:"$1", :"$2", :"$3", :_, :_}, [], [{{:"$1", :"$2", :"$3"}}]}])

    for {id, deadline, pid} <- rows do
      cond do
        not Process.alive?(pid) -> retry(id)
        deadline < now -> expire(id)
        true -> :ok
      end
    end

    :ok
  end

  defp retry(id) do
    case :ets.take(@table, id) do
      [{_id, _deadline, _pid, retries, msg}] when retries < @retries ->
        Caracola.Call.dispatch(msg, retries + 1)

      [{_id, _deadline, _pid, _retries, msg}] ->
        unavailable(msg, :call_unavailable)

      [] ->
        :ok
    end
  end

  defp expire(id) do
    case :ets.take(@table, id) do
      [{_id, _deadline, _pid, _retries, msg}] -> unavailable(msg, {:exit, :timeout})
      [] -> :ok
    end
  end

  defp unavailable(msg, error) do
    Logger.warning("could not process SIP message: #{inspect(error)}", call_id: msg.call_id)
    Caracola.Call.reply_unavailable(msg)
  end
end
