defmodule Caracola.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Caracola.Util.init()
    Enum.each([:caracola_incoming, :caracola_calls, :caracola_registrar_locks], &new_table/1)

    children = [
      Caracola.DNS.Cache,
      Caracola.Call.Auth.Nonces,
      Caracola.Registrar.Store,
      Caracola.EventCompositor.Store,
      Caracola.Notifier.Store,
      Caracola.Notifier.Worker,
      Caracola.RateLimit.Store,
      Caracola.StirShaken.Certs,
      {Registry, keys: :duplicate, name: Caracola.Push.Registry},
      {Registry, keys: :unique, name: Caracola.B2BUA.Registry},
      {DynamicSupervisor, name: Caracola.B2BUA.Supervisor, strategy: :one_for_one},
      Caracola.Call.Counter,
      Caracola.Call.Incoming,
      Caracola.OverloadControl | Caracola.Transport.children()
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Caracola.Supervisor)
  end

  defp new_table(name) do
    case :ets.whereis(name) do
      :undefined -> :ets.new(name, [:named_table, :public, :set, write_concurrency: true])
      _tid -> name
    end
  end
end
