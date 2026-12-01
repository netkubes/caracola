defmodule Caracola.Interop.LoadTest do
  # Load tests with SIPp. Run with `mix test --only load`. The number of
  # calls and the rate can be changed with LOAD_CALLS and LOAD_RATE.
  use ExUnit.Case, async: false

  @moduletag :load
  @moduletag timeout: :infinity

  alias Caracola.Interop.{Proxy, UAS}
  alias Caracola.Test.Sipp

  import Caracola.Test.Helpers, only: [start_service: 2, start_service: 1]

  defp calls, do: String.to_integer(System.get_env("LOAD_CALLS", "5000"))
  defp rate, do: String.to_integer(System.get_env("LOAD_RATE", "500"))

  defp sipp_uac(target, args, timeout) do
    Sipp.run(["-i", "127.0.0.1", "-p", "#{Sipp.free_port()}", target] ++ args, timeout: timeout)
  end

  # `expected_rate` is the `-r` given to this SIPp process. The UAS in the
  # proxy tests is not paced, so its cumulative rate includes the time it
  # waited for the UAC and is not checked.
  defp report(name, result, expected_rate \\ nil) do
    achieved = Sipp.call_rate(result)

    requested =
      if expected_rate, do: " (requested #{expected_rate})", else: ""

    IO.puts(
      "\n== #{name}: #{result.ok} ok, #{result.failed} failed, #{achieved} cps#{requested}\n" <>
        Sipp.summary(result)
    )

    assert %{status: 0, failed: 0} = result

    if expected_rate do
      assert is_float(achieved)
      assert achieved >= expected_rate * 0.9
    end
  end

  defp timeout, do: div(calls(), rate()) + 60

  test "SIPp UAC to Caracola UAS (INVITE, ACK, BYE over UDP)" do
    port = start_service(UAS)

    args = [
      "-sn",
      "uac",
      "-s",
      "test",
      "-m",
      "#{calls()}",
      "-r",
      "#{rate()}",
      "-l",
      "#{rate() * 4}"
    ]

    report("UAS", sipp_uac("127.0.0.1:#{port}", args, timeout()), rate())
  end

  test "SIPp UAC to Caracola UAS (OPTIONS over UDP)" do
    # Over UDP, each transaction keeps its call for 64 * T1 (32 s) after
    # the response, to absorb retransmissions
    port = start_service(UAS, sip: [max_calls: 1_000_000])
    memory = :erlang.memory(:processes)
    open = max(calls() * 4, rate() * 4)

    args = [
      "-sf",
      Sipp.scenario("options.xml"),
      "-m",
      "#{calls() * 4}",
      "-r",
      "#{rate() * 4}",
      "-l",
      "#{open}"
    ]

    result = sipp_uac("127.0.0.1:#{port}", args, timeout())
    calls = Caracola.Call.count(UAS)
    per_call = div(:erlang.memory(:processes) - memory, max(calls, 1))
    IO.puts("\n== OPTIONS: #{calls} live calls, #{per_call} bytes per call")
    report("OPTIONS", result, rate() * 4)
  end

  for mode <- [:stateful, :stateless] do
    test "SIPp through a Caracola #{mode} proxy" do
      sport = Sipp.free_port()
      uas_args = ["-sn", "uas", "-i", "127.0.0.1", "-p", "#{sport}", "-m", "#{calls()}"]
      uas = Sipp.async(uas_args, timeout: timeout())
      Process.sleep(500)

      pport =
        start_service(Proxy,
          target: "sip:service@127.0.0.1:#{sport}",
          stateless: unquote(mode) == :stateless
        )

      args = [
        "-sf",
        Sipp.scenario("uac_rr.xml"),
        "-s",
        "service",
        "-m",
        "#{calls()}",
        "-r",
        "#{rate()}",
        "-l",
        "#{rate() * 4}"
      ]

      report(
        "#{unquote(mode)} proxy (UAC)",
        sipp_uac("127.0.0.1:#{pport}", args, timeout()),
        rate()
      )

      report("#{unquote(mode)} proxy (UAS)", Task.await(uas, :infinity))
    end
  end
end
