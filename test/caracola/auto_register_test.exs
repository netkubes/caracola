defmodule Caracola.AutoRegisterTest do
  # Services have global names
  use ExUnit.Case, async: false

  alias Caracola.{Registrar, UACAutoRegister, URI}
  alias Caracola.Test.{AutoUA, Raw}
  alias Caracola.Test.Registrar, as: TestRegistrar

  import Caracola.Test.Helpers

  # Ported from the auto/0 test of NkSIP's t04_uas

  setup ctx do
    on_exit(fn -> Registrar.clear(TestRegistrar) end)
    service_route = ctx[:service_route] || []
    rport = start_service(TestRegistrar, registrar: [min_time: 1, service_route: service_route])
    start_service(AutoUA)
    %{uri: "<sip:127.0.0.1:#{rport};transport=tcp>"}
  end

  test "registrations and pings", %{uri: uri} do
    assert UACAutoRegister.start_ping(Other, :p, "sip:a") == {:error, :service_not_started}
    assert UACAutoRegister.start_ping(AutoUA, :p, "sip::a") == {:error, :invalid_uri}

    assert UACAutoRegister.start_register(AutoUA, :r, "sip:a", get_meta: []) ==
             {:error, :meta_not_allowed}

    assert UACAutoRegister.start_ping(AutoUA, :ping1, uri, expires: 5) == {:ok, true}
    assert UACAutoRegister.start_register(AutoUA, :reg1, uri, expires: 3) == {:ok, true}
    assert_receive {:ping, :ping1, true}
    assert_receive {:reg, :reg1, true}

    assert [{:ping1, true, _}] = UACAutoRegister.get_pings(AutoUA)
    assert [{:reg1, true, _}] = UACAutoRegister.get_registers(AutoUA)
    assert [_] = Registrar.find(TestRegistrar, :sip, "auto", "caracola")

    # The registration (of 3 seconds) is refreshed
    Process.sleep(4000)
    assert [_] = Registrar.find(TestRegistrar, :sip, "auto", "caracola")

    # Failures
    bad = "<sip:127.0.0.1:1;transport=tcp>"
    assert UACAutoRegister.start_ping(AutoUA, :ping2, bad, expires: 1) == {:ok, false}
    assert UACAutoRegister.start_register(AutoUA, :reg2, bad, expires: 1) == {:ok, false}
    assert_receive {:ping, :ping2, false}
    assert_receive {:reg, :reg2, false}

    assert [{:ping1, true, _}, {:ping2, false, _}] =
             Enum.sort(UACAutoRegister.get_pings(AutoUA))

    assert [{:reg1, true, _}, {:reg2, false, _}] =
             Enum.sort(UACAutoRegister.get_registers(AutoUA))

    assert UACAutoRegister.stop_ping(AutoUA, :ping2) == :ok
    assert UACAutoRegister.stop_register(AutoUA, :reg2) == :ok
    assert UACAutoRegister.stop_ping(AutoUA, :ping2) == :not_found

    # Stopping a registration unregisters it
    assert UACAutoRegister.stop_register(AutoUA, :reg1) == :ok
    eventually(fn -> Registrar.find(TestRegistrar, :sip, "auto", "caracola") == [] end)
    assert UACAutoRegister.stop_ping(AutoUA, :ping1) == :ok
    assert UACAutoRegister.get_pings(AutoUA) == []
    assert UACAutoRegister.get_registers(AutoUA) == []
  end

  test "unregister when the service stops", %{uri: uri} do
    assert UACAutoRegister.start_register(AutoUA, :reg1, uri) == {:ok, true}
    assert [_] = Registrar.find(TestRegistrar, :sip, "auto", "caracola")
    stop_supervised!(AutoUA)
    assert Registrar.find(TestRegistrar, :sip, "auto", "caracola") == []
  end

  @tag service_route: ["<sip:orig@scscf.example.com;lr>", "<sip:pcscf.example.com;lr>"]
  test "service route", %{uri: uri} do
    assert UACAutoRegister.service_route(AutoUA, :reg1) == []
    assert UACAutoRegister.start_register(AutoUA, :reg1, uri, expires: 5) == {:ok, true}

    assert UACAutoRegister.service_route(AutoUA, :reg1) ==
             ["<sip:orig@scscf.example.com;lr>", "<sip:pcscf.example.com;lr>"]

    # Returned in the responses of the registrar
    assert {:ok, 200, [{"service-route", [_, _]}]} =
             Caracola.UAC.register(AutoUA, uri, [:contact, get_meta: ["service-route"]])

    assert :ok = UACAutoRegister.stop_register(AutoUA, :reg1)
  end

  test "refresh follows the expiration the registrar granted", %{uri: _uri} do
    stop_supervised!(TestRegistrar)
    rport = start_service(TestRegistrar, registrar: [min_time: 1, max_time: 60])

    assert {:ok, true} =
             UACAutoRegister.start_register(AutoUA, :capped, "sip:127.0.0.1:#{rport}",
               expires: 3600
             )

    [contact] = Registrar.find(TestRegistrar, :sip, "auto", "caracola")
    assert URI.get_ext_param(contact, "expires") == {:ok, "60"}

    assert [{:capped, true, next}] = UACAutoRegister.get_registers(AutoUA)
    assert next in 50..54
  end

  test "a late result of a replaced register does not move cseq or next", %{uri: uri} do
    {socket, port} = Raw.open!()
    slow = "sip:127.0.0.1:#{port}"

    task =
      Task.async(fn ->
        UACAutoRegister.start_register(AutoUA, :race, slow, expires: 3600)
      end)

    {ip, remote, packet} = Raw.recv!(socket)

    assert {:ok, true} = UACAutoRegister.start_register(AutoUA, :race, uri, expires: 8)
    item = register_item(:race)
    assert is_integer(item.cseq) and is_integer(item.next)

    # The first REGISTER is still in flight. Its process stays up for timer K
    # after the 200, so the sync point is the spawned sender exiting: it sends
    # {:result, old_attempt} and then stops. get_state runs after that message.
    server = register_server()
    eventually(fn -> length(register_spawns(server)) == 1 end)
    [sender] = register_spawns(server)
    ref = Process.monitor(sender)

    Raw.send!(
      socket,
      ip,
      remote,
      Raw.response(packet, 200, "OK", ["Contact: <sip:auto@127.0.0.1>;expires=3600"])
    )

    assert_receive {:DOWN, ^ref, :process, ^sender, _}, 2_000
    :sys.get_state(server)

    assert register_item(:race).cseq == item.cseq
    assert register_item(:race).next == item.next
    assert register_item(:race).attempt == item.attempt
    Task.shutdown(task, :brutal_kill)
  end

  # The process spawned to send one registration is linked only to the server.
  defp register_spawns(server) do
    {:links, links} = Process.info(server, :links)

    Enum.filter(links, fn pid ->
      match?({:links, [^server]}, Process.info(pid, :links))
    end)
  end

  defp register_server, do: Process.whereis(Module.concat(AutoUA, Sip.UACAutoRegister))

  defp register_item(id) do
    %{reg: %{^id => item}} = :sys.get_state(register_server())
    item
  end
end
