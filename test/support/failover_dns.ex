defmodule Caracola.Test.FailoverDNS do
  @moduledoc false
  # Resolver with two UDP SRV targets, in the order given to `install/1`.
  @behaviour Caracola.DNS.Resolver

  @impl true
  def naptr(_domain), do: []

  @impl true
  def srv(domain), do: :persistent_term.get({__MODULE__, domain}, [])

  @impl true
  def ips(host), do: :persistent_term.get({__MODULE__, host}, [])

  def install(ports) do
    host = "failover#{System.unique_integer([:positive])}.test"

    records =
      for {port, prio} <- Enum.with_index(ports, 1) do
        target = "t#{prio}." <> host
        :persistent_term.put({__MODULE__, target}, [{127, 0, 0, 1}])
        {prio, 1, port, target}
      end

    :persistent_term.put({__MODULE__, "_sip._udp." <> host}, records)
    host
  end

  def erase(host) do
    :persistent_term.erase({__MODULE__, "_sip._udp." <> host})

    for prio <- 1..8 do
      :persistent_term.erase({__MODULE__, "t#{prio}." <> host})
    end
  end
end
