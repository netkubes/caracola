defmodule Caracola.Interop.CaracolaLoadTest do
  # Load tests of Caracola against itself: a Caracola UAC (Caracola.Test.Load)
  # calling a Caracola UAS, directly or through a Caracola proxy, in the same
  # VM. Run with `mix test --only load`; LOAD_CALLS and LOAD_RATE as in
  # load_test.exs.
  use ExUnit.Case, async: false

  @moduletag :load
  @moduletag timeout: :infinity

  alias Caracola.Interop.{Proxy, UAC, UAS}
  alias Caracola.SDP
  alias Caracola.Test.Load

  import Caracola.Test.Helpers, only: [start_service: 2]

  defp calls, do: String.to_integer(System.get_env("LOAD_CALLS", "5000"))
  defp rate, do: String.to_integer(System.get_env("LOAD_RATE", "500"))

  # Over UDP the transactions of both sides keep their calls for timers J
  # and K after the response
  @max_calls [sip: [max_calls: 1_000_000]]

  defp sdp, do: SDP.new("127.0.0.1", [{"audio", 4000, [{:rtpmap, 0, "PCMU/8000"}]}])

  defp invite_call(uri, sdp) do
    fn ->
      with {:ok, 200, [dialog: dialog]} <-
             Caracola.UAC.invite(UAC, uri, [:auto_2xx_ack, body: sdp]),
           {:ok, 200, []} <- Caracola.UAC.bye(dialog) do
        :ok
      end
    end
  end

  # Sends that are not the first one of each message: requests of the
  # client, and 200 responses of the UAS
  defp retransmissions(sent, calls, methods) do
    for {service, key} <- methods, into: %{} do
      {{service, key}, Map.get(sent, List.to_tuple([service | List.wrap(key)]), 0) - calls}
    end
  end

  defp report(name, result, retrans, requested) do
    IO.puts(
      "\n== Caracola #{name}: #{result.ok} ok, #{result.failed} failed, " <>
        "#{result.missing} missing, #{result.rate} cps (requested #{requested}) in #{result.elapsed} s\n" <>
        "   call time ms: p50 #{result.p50}, p90 #{result.p90}, p99 #{result.p99}, max #{result.max}\n" <>
        "   retransmissions: #{inspect(retrans)}"
    )

    assert %{failed: 0, missing: 0} = result
    assert result.rate >= requested * 0.9
  end

  test "Caracola UAC to Caracola UAS (OPTIONS over UDP)" do
    port = start_service(UAS, @max_calls)
    start_service(UAC, @max_calls)
    uri = "sip:127.0.0.1:#{port}"
    count = Load.count_sent([UAC, UAS])
    {n, r} = {calls() * 4, rate() * 4}
    memory = :erlang.memory(:processes)

    result =
      Load.run(fn -> match?({:ok, 200, _}, Caracola.UAC.options(UAC, uri)) && :ok end,
        calls: n,
        rate: r,
        limit: max(n, r * 4)
      )

    live = Caracola.Call.count(UAS)
    per_call = div(:erlang.memory(:processes) - memory, max(live + Caracola.Call.count(UAC), 1))

    IO.puts(
      "\n== Caracola OPTIONS: #{live} live UAS calls, #{per_call} bytes per call (both sides)"
    )

    retrans = retransmissions(Load.sent(count), n, [{UAC, :options}, {UAS, [:options, 200]}])
    Load.stop_count(count)
    report("OPTIONS", result, retrans, r)
  end

  test "Caracola UAC to Caracola UAS (INVITE, ACK, BYE over UDP)" do
    port = start_service(UAS, @max_calls)
    start_service(UAC, @max_calls)
    count = Load.count_sent([UAC, UAS])

    result =
      Load.run(invite_call("sip:test@127.0.0.1:#{port}", sdp()),
        calls: calls(),
        rate: rate(),
        limit: rate() * 4
      )

    methods = [
      {UAC, :invite},
      {UAC, :ack},
      {UAC, :bye},
      {UAS, [:invite, 200]},
      {UAS, [:bye, 200]}
    ]

    retrans = retransmissions(Load.sent(count), calls(), methods)
    Load.stop_count(count)
    report("UAS", result, retrans, rate())
  end

  for mode <- [:stateful, :stateless] do
    test "Caracola UAC to Caracola UAS through a Caracola #{mode} proxy" do
      uport = start_service(UAS, @max_calls)
      start_service(UAC, @max_calls)

      pport =
        start_service(Proxy,
          target: "sip:service@127.0.0.1:#{uport}",
          stateless: unquote(mode) == :stateless,
          sip: [max_calls: 1_000_000]
        )

      count = Load.count_sent([UAC, UAS, Proxy])

      result =
        Load.run(invite_call("sip:service@127.0.0.1:#{pport}", sdp()),
          calls: calls(),
          rate: rate(),
          limit: rate() * 4
        )

      methods = [
        {UAC, :invite},
        {UAC, :ack},
        {UAC, :bye},
        {Proxy, :invite},
        {Proxy, :ack},
        {Proxy, :bye},
        {UAS, [:invite, 200]},
        {UAS, [:bye, 200]}
      ]

      retrans = retransmissions(Load.sent(count), calls(), methods)
      Load.stop_count(count)
      report("#{unquote(mode)} proxy", result, retrans, rate())
    end
  end
end
