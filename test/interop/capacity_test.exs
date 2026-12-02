defmodule Caracola.Interop.CapacityTest do
  # Capacity tests with SIPp: unlike the load tests, which check that a
  # given rate is sustained, these raise the rate step by step and report
  # the highest one that passes. Run with `mix test --only capacity`.
  #
  # Each step runs `CAPACITY_SECONDS` (20 by default) at one rate of
  # `CAPACITY_RATES` (a comma-separated list), with new services, and
  # passes if fewer than 0.1% of the calls do not succeed (failed, or still
  # open when SIPp stops: a call whose datagram was lost can wait forever in
  # a SIPp scenario), and there are fewer retransmissions than 1% of the
  # calls. The test stops at the first
  # step that does not pass.
  #
  # The cumulative rate of SIPp is printed but not checked: it divides the
  # calls by the time until the last one ends, so a single call that waits
  # for a timeout (a datagram lost in the kernel, as on a loaded Linux VM)
  # takes it far below the rate sent. A node that falls behind is detected
  # by the retransmissions instead: any answer later than timer A (500 ms)
  # makes SIPp retransmit.
  use ExUnit.Case, async: false

  @moduletag :capacity
  @moduletag timeout: :infinity

  alias Caracola.Interop.{Proxy, UAS}
  alias Caracola.Test.Sipp

  import Caracola.Test.Helpers, only: [start_service: 2]

  @invite_rates "2500,5000,7500,10000,12500,15000,17500,20000"
  @options_rates "10000,20000,30000,40000,50000,60000"

  defp seconds, do: String.to_integer(System.get_env("CAPACITY_SECONDS", "20"))

  defp rates(default) do
    System.get_env("CAPACITY_RATES", default)
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.to_integer()))
  end

  defp sipp_uac(target, args) do
    args = ["-i", "127.0.0.1", "-p", "#{Sipp.free_port()}", target] ++ args
    Sipp.run(args, timeout: seconds() + 60)
  end

  defp paced(calls, rate, limit), do: ["-m", "#{calls}", "-r", "#{rate}", "-l", "#{limit}"]

  # Runs `step` for each rate until one fails, and prints the table
  defp search(name, rates, step) do
    IO.puts("\n== Capacity of #{name}, #{seconds()} s per step\n   #{environment()}")

    results =
      Enum.reduce_while(rates, [], fn rate, acc ->
        result = step.(rate, rate * seconds())
        stop_all()
        row = check(rate, rate * seconds(), result)
        print(row)
        if row.pass, do: {:cont, [row | acc]}, else: {:halt, [row | acc]}
      end)

    best = results |> Enum.filter(& &1.pass) |> Enum.map(& &1.rate) |> Enum.max(fn -> nil end)
    IO.puts("   capacity of #{name}: #{best || "under #{hd(rates)}"} calls/s")
    assert best, "#{name} did not pass the first step (#{hd(rates)} calls/s)"
  end

  # The machine and versions, to compare runs on different hosts
  defp environment do
    {sipp, _status} = System.cmd("sipp", ["-v"], stderr_to_stdout: true)
    [sipp | _] = Regex.run(~r/SIPp v[0-9.]+[0-9]/, sipp) || ["SIPp ?"]

    "#{:erlang.system_info(:system_architecture)}, " <>
      "#{:erlang.system_info(:logical_processors_available)} CPUs, " <>
      "#{System.schedulers_online()} schedulers, OTP #{System.otp_release()}, " <>
      "Elixir #{System.version()}, #{sipp}"
  end

  defp check(rate, calls, result) do
    achieved = Sipp.call_rate(result) || 0.0
    retrans = retransmissions(result.out)

    %{
      rate: rate,
      achieved: achieved,
      ok: result.ok,
      failed: result.failed,
      retrans: retrans,
      time: response_time(result.out),
      # Not the exit status: SIPp exits with an error when some call failed
      # or was still open
      pass: is_integer(result.ok) and calls - result.ok < calls * 0.001 and retrans < calls * 0.01
    }
  end

  defp print(row) do
    IO.puts(
      "   #{row.rate} calls/s: #{row.achieved} achieved, #{row.ok} ok, " <>
        "#{row.failed} failed, #{row.retrans} retransmissions, " <>
        "response time #{row.time} -> #{if row.pass, do: "pass", else: "FAIL"}"
    )
  end

  # Retransmissions of all messages in the last statistics screen. Message
  # lines are like `0 : INVITE ----------> 100000 82 0` (sent) and
  # `4 : 200 <---------- E-RTD1 100000 0 0 0` (received): the first two
  # numbers after the arrow are the messages and the retransmissions.
  defp retransmissions(out) do
    out
    |> String.split(~r/Messages\s+Retrans/)
    |> List.last()
    |> String.split("\n")
    |> Enum.map(&String.split/1)
    |> Enum.reduce(0, fn
      [_, ":", a, b | rest], sum ->
        arrow? = String.contains?(a, "--") or String.contains?(b, "--")

        case Enum.filter(rest, &(&1 =~ ~r/^\d+$/)) do
          [_msgs, retrans | _] when arrow? -> sum + String.to_integer(retrans)
          _ -> sum
        end

      _, sum ->
        sum
    end)
  end

  defp response_time(out) do
    case Regex.scan(~r/Response Time 1\s+\|\s+\S+\s+\|\s+(\S+)/, out) do
      [] -> nil
      matches -> matches |> List.last() |> List.last()
    end
  end

  # Stops the services and waits for their calls to end, so each step
  # starts from the same state
  defp stop_all do
    for service <- [UAS, Proxy], do: stop_supervised(service)
    wait_processes(System.monotonic_time(:millisecond) + 60_000)
  end

  defp wait_processes(deadline) do
    if :erlang.system_info(:process_count) > 5_000 and
         System.monotonic_time(:millisecond) < deadline do
      Process.sleep(200)
      wait_processes(deadline)
    else
      :erlang.garbage_collect()
      :ok
    end
  end

  test "capacity of a Caracola UAS (INVITE, ACK, BYE over UDP)" do
    search("UAS", rates(@invite_rates), fn rate, calls ->
      port = start_service(UAS, sip: [max_calls: 1_000_000])
      sipp_uac("127.0.0.1:#{port}", ["-sn", "uac", "-s", "test"] ++ paced(calls, rate, rate * 4))
    end)
  end

  test "capacity of a Caracola UAS (OPTIONS over UDP)" do
    search("OPTIONS", rates(@options_rates), fn rate, calls ->
      port = start_service(UAS, sip: [max_calls: 1_000_000])
      args = ["-sf", Sipp.scenario("options.xml")] ++ paced(calls, rate, rate * 4)
      sipp_uac("127.0.0.1:#{port}", args)
    end)
  end

  for mode <- [:stateful, :stateless] do
    test "capacity of a Caracola #{mode} proxy" do
      search("#{unquote(mode)} proxy", rates(@invite_rates), fn rate, calls ->
        sport = Sipp.free_port()
        uas_args = ["-sn", "uas", "-i", "127.0.0.1", "-p", "#{sport}", "-m", "#{calls}"]
        uas = Sipp.async(uas_args, timeout: seconds() + 60)
        Process.sleep(500)

        pport =
          start_service(Proxy,
            target: "sip:service@127.0.0.1:#{sport}",
            stateless: unquote(mode) == :stateless,
            sip: [max_calls: 1_000_000]
          )

        args =
          ["-sf", Sipp.scenario("uac_rr.xml"), "-s", "service"] ++ paced(calls, rate, rate * 4)

        result = sipp_uac("127.0.0.1:#{pport}", args)
        Task.await(uas, :infinity)
        result
      end)
    end
  end
end
