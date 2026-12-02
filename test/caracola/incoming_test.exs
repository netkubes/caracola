defmodule Caracola.Test.Blocking do
  @moduledoc false
  # Answers OPTIONS after sleeping `x-block` milliseconds inside the call
  # process, as a slow callback would
  use Malla.Service, plugins: [Caracola], sip: [listen: "sip:127.0.0.1:0"]

  defcb sip_options(req, _call) do
    case Caracola.Message.header(req, "x-block") do
      [ms] -> Process.sleep(String.to_integer(ms))
      [] -> :ok
    end

    {:reply, :ok}
  end
end

defmodule Caracola.IncomingTest do
  # Services have global names, and the timeout is global
  use ExUnit.Case, async: false

  alias Caracola.{Call, Message, Parser, Transport, Util, Via}
  alias Caracola.Call.{Incoming, Proxy}
  alias Caracola.Test.{Blocking, Raw}

  import Caracola.Test.Helpers

  setup do
    Application.put_env(:caracola, :incoming_timeout, 300)
    on_exit(fn -> Application.delete_env(:caracola, :incoming_timeout) end)
  end

  defp options(port, call_id, cseq, extra \\ []) do
    Raw.request(
      "OPTIONS",
      "sip:127.0.0.1:#{port}",
      [
        "Via: SIP/2.0/UDP 127.0.0.1:#{port};branch=z9hG4bK#{call_id}#{cseq}",
        "From: <sip:a@127.0.0.1>;tag=a",
        "To: <sip:b@127.0.0.1>",
        "Call-ID: #{call_id}",
        "CSeq: #{cseq} OPTIONS",
        "Max-Forwards: 70"
      ] ++ extra
    )
  end

  defp recv_all(socket, timeout, acc \\ []) do
    case :gen_udp.recv(socket, 0, timeout) do
      {:ok, {_ip, _port, packet}} -> recv_all(socket, timeout, [packet | acc])
      {:error, :timeout} -> Enum.reverse(acc)
    end
  end

  defp status(packet), do: packet |> String.split(" ", parts: 3) |> Enum.at(1)
  defp cseq(packet), do: Raw.headers(packet)["cseq"]

  # A Call-ID that the UDP listener hands to the same worker as `call_id`
  defp same_worker(call_id) do
    n = System.schedulers_online()
    hash = :erlang.phash2(call_id, n)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(&"other-#{&1}")
    |> Enum.find(&(:erlang.phash2(&1, n) == hash))
  end

  test "a slow call does not block other calls, and a request it does not take gets one 503" do
    port = start_service(Blocking)
    {socket, raw_port} = Raw.open!()
    target = {127, 0, 0, 1}
    other = same_worker("slow")

    Raw.send!(socket, target, port, options(raw_port, "slow", 1, ["X-Block: 1500"]))
    Process.sleep(50)
    # Waits behind the slow callback
    Raw.send!(socket, target, port, options(raw_port, "slow", 2))
    # Another call of the same UDP worker is answered at once
    Raw.send!(socket, target, port, options(raw_port, other, 1))

    {_, _, first} = Raw.recv!(socket, 200)
    assert status(first) == "200"
    assert Raw.headers(first)["call-id"] == other

    # The second request of the slow call times out
    {_, _, second} = Raw.recv!(socket, 1000)
    assert {status(second), cseq(second)} == {"503", "2 OPTIONS"}

    # The slow request is answered, and the timed out one is not processed
    rest = recv_all(socket, 2000)
    assert Enum.map(rest, &{status(&1), cseq(&1)}) == [{"200", "1 OPTIONS"}]
  end

  test "a message for a call process that stopped goes to a new one" do
    start_service(Blocking)
    {socket, raw_port} = Raw.open!()
    {:ok, msg, _} = Parser.parse(options(raw_port, "dead", 1), :udp)

    [udp] = Transport.listeners(Blocking, :udp)
    port = %{udp | remote_ip: {127, 0, 0, 1}, remote_port: raw_port}
    msg = %{msg | service: Blocking, port: port, id: Util.uid()}

    dead = spawn(fn -> :ok end)
    ref = Process.monitor(dead)
    assert_receive {:DOWN, ^ref, _, _, _}

    Incoming.put(msg, dead, 0)
    {_, _, packet} = Raw.recv!(socket, 1000)
    assert status(packet) == "200"
    assert Incoming.take(msg.id) == :error
  end

  test "the registrar lock table does not belong to a call process" do
    owner = :ets.info(:caracola_registrar_locks, :owner)
    assert is_pid(owner) and Process.alive?(owner)

    refute match?(
             {Call, _, _},
             Keyword.get(elem(Process.info(owner, :dictionary), 1), :"$initial_call")
           )
  end

  test "a stateless response with an invalid rport uses the Via port" do
    start_service(Blocking)
    {socket, raw_port} = Raw.open!()

    {:ok, [top]} = Via.parse("SIP/2.0/UDP 127.0.0.1:1;branch=z9hG4bKtop")

    {:ok, [via]} =
      Via.parse("SIP/2.0/UDP 127.0.0.1:#{raw_port};branch=z9hG4bKx;received=127.0.0.1;rport=abc")

    {:ok, resp, _} =
      Parser.parse(
        "SIP/2.0 200 OK\r\nVia: SIP/2.0/UDP 127.0.0.1\r\nFrom: <sip:a@b>;tag=a\r\n" <>
          "To: <sip:b@b>;tag=b\r\nCall-ID: rport\r\nCSeq: 1 OPTIONS\r\nContent-Length: 0\r\n\r\n",
        :udp
      )

    call = %Call{service: Blocking, call_id: "rport"}
    assert %Call{} = Proxy.response_stateless(%Message{resp | vias: [top, via]}, call)
    {_, _, packet} = Raw.recv!(socket, 1000)
    assert status(packet) == "200"
  end
end
