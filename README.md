# Caracola

[![Hex.pm](https://img.shields.io/hexpm/v/caracola.svg)](https://hex.pm/packages/caracola)
[![Docs](https://img.shields.io/badge/hex-docs-blue.svg)](https://hexdocs.pm/caracola)
[![CI](https://github.com/netkubes/caracola/actions/workflows/ci.yml/badge.svg)](https://github.com/netkubes/caracola/actions/workflows/ci.yml)

A SIP stack for Elixir, to build user agents, registrars, proxies,
redirect servers, B2BUAs and any other SIP application.

Caracola is a rewrite of [NkSIP](https://github.com/NetComposer/nksip)
built on the [Malla](https://github.com/netkubes/malla) service framework.
Its name is Spanish for the conch shell that sailors and fishermen blew to
call each other across the sea.

```elixir
defmodule MyUA do
  use Malla.Service,
    plugins: [Caracola],
    sip: [listen: "sip:all:5060"]

  defcb sip_invite(req, _call) do
    spawn(fn ->
      :ok = Caracola.reply(req, :ringing)
      Caracola.reply(req, {:answer, Caracola.SDP.from_message(req)})
    end)

    :noreply
  end
end

{:ok, _} = MyUA.start_link()
:ok = Caracola.wait_ready(MyUA)
{:ok, 200, []} = Caracola.UAC.options(MyUA, "sip:sip.example.com")
```

## Features

* **Core**: SIP (RFC 3261) with transactions, dialogs, CANCEL and timers;
  UDP, TCP, TLS, WS and WSS (RFC 7118) over IPv4 and IPv6; RFC 3263 DNS.
* **Proxies**: stateless and stateful, with forking, redirects,
  Record-Route and Path; destination groups with load balancing and
  failover (`Caracola.Dispatcher`).
* **Authentication**: digest with MD5, SHA-256 and SHA-512-256, as server
  and as client.
* **Media signalling**: SDP offer/answer, WebRTC utilities (ICE and
  trickle ICE, DTLS-SRTP, BUNDLE), SIPREC session recording.
* **Registration and NAT**: registrar (also shared in a cluster), SIP
  outbound with keepalives, GRUU, automatic registrations, push
  notifications for mobile devices.
* **Call control**: 100rel, session timers, REFER, Replaces, Join,
  INFO packages, History-Info and a B2BUA.
* **Events and presence**: SUBSCRIBE/NOTIFY, PUBLISH, presence, dialog
  state for busy lamps, message waiting, conference state and watcher
  information.
* **Security and load**: asserted identity and privacy, STIR/SHAKEN, rate
  limiting and overload control.
* **Observability**: `:telemetry` events, message tracing and HEP capture
  for Homer.

See the [plugins guide](guides/10-plugins.md) for the complete list.

## Performance

Each call is an Erlang process, and messages of different calls are
parsed and processed in parallel. Highest rates measured with SIPp over
UDP, SIPp on the same machine, with no more than 0.1% of calls failing
and retransmissions under 1% of the calls:

| Scenario | Apple M2 Max, 12 cores | Intel i5-10500T VM, 10 vCPUs |
| --- | --- | --- |
| UAS (INVITE, ACK, BYE) | 17,500 calls/s | 7,500 calls/s |
| Stateful proxy | 7,500 calls/s | 2,500 calls/s |
| Stateless proxy | 7,500 calls/s | 2,500 calls/s |
| OPTIONS | 50,000 requests/s | 10,000 requests/s |

A live call takes about 7 KB of process memory. How these were measured,
how to repeat them (`mix test --only capacity`) and the sizing limits are
in [Interoperability and performance](guides/14-interoperability-and-performance.md).

## Installation

```elixir
def deps do
  [
    {:caracola, "~> 0.1.0"}
  ]
end
```

## Documentation

The documentation is at [hexdocs.pm/caracola](https://hexdocs.pm/caracola),
and the package at [hex.pm/packages/caracola](https://hex.pm/packages/caracola).

The guides start with the [introduction](guides/01-introduction.md) and
[getting started](guides/02-getting-started.md), and the
[tutorial](guides/03-tutorial.md) builds a proxy with authentication and
two clients, and [a small PBX](guides/15-small-pbx.md) uses the registrar,
B2BUA and dialog state plugins. NkSIP users can read
[Migrating from NkSIP](guides/13-migrating-from-nksip.md). SIPp, FreeSWITCH,
baresip and Asterisk interoperability, and load and capacity results, are in
[Interoperability and performance](guides/14-interoperability-and-performance.md),
and planned work in the [roadmap](ROADMAP.md).

Generate the documentation locally with:

```bash
mix docs
```

## Development

```bash
mix deps.get
mix ci        # format check, compile with warnings as errors, credo, dialyzer, tests
```

The tutorial services are in `examples/tutorial`, compiled in the `dev`
and `test` environments.

## License

Copyright 2026 Erlnets Technologies. Licensed under the
[Apache License, Version 2.0](https://github.com/netkubes/caracola/blob/main/LICENSE)
(see also the [NOTICE](https://github.com/netkubes/caracola/blob/main/NOTICE)).
