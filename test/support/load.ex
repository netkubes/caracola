defmodule Caracola.Test.Load do
  @moduledoc false
  # Load generator for the Caracola-against-Caracola load tests
  # (test/interop/load_test.exs). Like SIPp with `-m`, `-r` and `-l`: it
  # starts `calls` calls at `rate` per second, never more than `limit` open
  # at once, each one a process running `fun` (which returns `:ok` or an
  # error). Started calls are counted from the start time, so a run that
  # falls behind catches up while it is under the limit, and the achieved
  # rate is calls divided by the time until the last one ended.
  #
  # Messages sent by the services are counted through telemetry (see
  # `count_sent/1`), to know the retransmissions.

  @doc """
  Runs the calls. Returns the successful and failed calls, the achieved
  rate, and percentiles of the time of each call, in milliseconds.
  """
  def run(fun, opts) do
    calls = Keyword.fetch!(opts, :calls)
    rate = Keyword.fetch!(opts, :rate)
    limit = Keyword.fetch!(opts, :limit)
    timeout = Keyword.get(opts, :timeout, div(calls, rate) * 1000 + 60_000)
    open = :atomics.new(1, signed: true)
    parent = self()
    start = System.monotonic_time(:microsecond)
    pacer = spawn_link(fn -> pace(fun, calls, rate, limit, open, parent, start, 0) end)
    results = collect(calls, System.monotonic_time(:millisecond) + timeout, [], 0)
    elapsed = (System.monotonic_time(:microsecond) - start) / 1_000_000
    Process.unlink(pacer)
    Process.exit(pacer, :kill)
    {times, failed} = results
    ok = length(times)
    sorted = Enum.sort(times)

    %{
      ok: ok,
      failed: failed,
      missing: calls - ok - failed,
      elapsed: Float.round(elapsed, 3),
      rate: Float.round(ok / elapsed, 3),
      p50: percentile(sorted, ok, 0.50),
      p90: percentile(sorted, ok, 0.90),
      p99: percentile(sorted, ok, 0.99),
      max: percentile(sorted, ok, 1.0)
    }
  end

  defp pace(_fun, calls, _rate, _limit, _open, _parent, _start, calls), do: :ok

  defp pace(fun, calls, rate, limit, open, parent, start, started) do
    elapsed = System.monotonic_time(:microsecond) - start
    due = min(calls, div(elapsed * rate, 1_000_000))
    started = launch(fun, due, limit, open, parent, started)
    if started < calls, do: Process.sleep(1)
    pace(fun, calls, rate, limit, open, parent, start, started)
  end

  defp launch(fun, due, limit, open, parent, started) do
    if started < due and :atomics.get(open, 1) < limit do
      :atomics.add(open, 1, 1)

      spawn(fn ->
        t0 = System.monotonic_time(:microsecond)
        result = safe(fun)
        time = System.monotonic_time(:microsecond) - t0
        :atomics.sub(open, 1, 1)
        send(parent, {:load_result, result, time})
      end)

      launch(fun, due, limit, open, parent, started + 1)
    else
      started
    end
  end

  defp safe(fun) do
    fun.()
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp collect(0, _deadline, times, failed), do: {times, failed}

  defp collect(left, deadline, times, failed) do
    wait = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:load_result, :ok, time} -> collect(left - 1, deadline, [time | times], failed)
      {:load_result, _error, _time} -> collect(left - 1, deadline, times, failed + 1)
    after
      wait -> {times, failed}
    end
  end

  defp percentile(_sorted, 0, _p), do: nil

  defp percentile(sorted, n, p) do
    index = min(n - 1, max(0, ceil(n * p) - 1))
    Float.round(Enum.at(sorted, index) / 1000, 1)
  end

  ## Sent messages

  @doc """
  Counts the SIP messages the `services` send, by service and by request
  method or response (method and code). Returns a reference for `sent/1`
  and `stop_count/1`.
  """
  def count_sent(services) do
    table = :ets.new(:load_sent, [:public, :set, write_concurrency: true])
    id = {__MODULE__, make_ref()}

    :telemetry.attach(id, [:caracola, :message, :sent], &__MODULE__.handle_sent/4, %{
      table: table,
      services: MapSet.new(services)
    })

    {id, table}
  end

  @doc false
  def handle_sent(_event, _measures, %{service: service, message: msg}, config) do
    if is_struct(msg, Caracola.Message) and MapSet.member?(config.services, service) do
      key =
        case msg.class do
          {:req, method} -> {service, method}
          {:resp, code, _} -> {service, elem(msg.cseq, 1), code}
        end

      # One row per scheduler: a single row per key would serialize the
      # senders, as the counter of Caracola.Call.Counter did
      row = {key, :erlang.system_info(:scheduler_id)}
      :ets.update_counter(config.table, row, 1, {row, 0})
    end

    :ok
  end

  @doc "The counters of `count_sent/1`, as a map."
  def sent({_id, table}) do
    Enum.reduce(:ets.tab2list(table), %{}, fn {{key, _scheduler}, n}, acc ->
      Map.update(acc, key, n, &(&1 + n))
    end)
  end

  def stop_count({id, table}) do
    :telemetry.detach(id)
    :ets.delete(table)
  end
end
