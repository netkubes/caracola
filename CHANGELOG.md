# Changelog

## Unreleased

* A non-INVITE client transaction over UDP keeps retransmitting its
  request after a provisional response, every T2 until a final response
  or Timer F (RFC 3261 §17.1.2.2). The first provisional response
  stopped Timer E, so a request whose final response was lost (a BYE
  answered with `100 Trying`, say) was never sent again (#3).
* A UDP listener closes its socket when it stops. The socket was closed
  by the exit of its process, which under load could come after the
  monitors of the listener got `DOWN`, so binding the port again right
  away failed with `:eaddrinuse` (#1).
* **Docs.** The getting-started guide says that a node runs one instance
  of each service module, and how to serve several tenants or run
  several user agents (#2).

## 0.1.3 (2026-12-02)

* **Performance.** The tables shared by every received message are
  created with `write_concurrency`, and the `max_calls` counter is an
  atomic: under load, their locks took most of the time of the UDP
  workers. The SIPp load tests of guide 14 now meet their rates (5,000
  calls/s for the UAS and both proxies, 20,000 OPTIONS/s) without
  retransmissions.
* A transport hands a received message to its call process without
  waiting for it: a slow callback no longer blocks the UDP worker and the
  other calls it serves. A message not taken within 5 seconds is still
  answered with one 503, and one whose call process stopped first goes to
  a new process.
* **Registrar.** The table of the per-AOR locks belongs to the
  application. It was created by the call process of the first REGISTER,
  and disappeared, with the locks of the other calls, when that process
  stopped.
* A stateless proxy no longer crashes the call on a response whose Via
  has an invalid `rport`; it uses the port of the Via.
* The monitors that release `max_calls` slots are spread among one
  process per scheduler.
* The node id and the CSeq counter are created when the application
  starts. They were created on first use, so concurrent processes could
  store different ids (breaking the recognition of own To-tags,
  stateless proxy branches and outbound flow tokens), and each store
  scanned every process.
* **Tests.** Load tests with Caracola as the load generator, and SIPp
  capacity tests (`mix test --only capacity`) that raise the rate until a
  step fails. Guide 14 has their results on macOS and on a Linux VM, and
  the README a summary.

## 0.1.2 (2026-12-01)

* **Digest.** SHA-512/256 works on OTP 27. That runtime's `:crypto` has no
  `:sha512_256`, so the hash is computed from FIPS 180-4 instead of crashing
  the call.
* **REFER.** The `method` of Refer-To is honoured (header parameter, URI
  parameter or URI header; the default remains INVITE). If the referred
  request fails before a transaction exists, the subscription is terminated
  with a `message/sipfrag` 503.

## 0.1.1 (2026-12-01)

* **Replaces and Join.** A request is rejected with 403 unless the From is
  a party of the dialog or the service allows it.
  `sip_replaces_authorize/3` and `sip_join_authorize/3` return `true` to
  allow a third party (attended transfer, call pickup, barge-in) and
  `false` to deny even a party.
* **STIR/SHAKEN.** `enforce: :invalid` or `:all` with an empty `:trusted`
  list fails when the service starts
  (`:stir_shaken_enforce_without_trust`). Verification tries every
  Identity header; one success is enough.
* **`max_calls`.** The slot is reserved before the call process exists and
  released when that process exits, including when it is killed. Over the
  limit, the caller gets `{:error, :too_many_calls}`.
* A SIP message the call process does not pick up in time is answered with
  one 503. If the process already took it, that 503 is not sent.
* **Digest.** `Caracola.Digest.response/5` implements `qop: :auth_int`. A
  nonce belongs to the Call-ID that issued it and to the client address.
  With `qop`, `nc` must increase; the non-2xx ACK may reuse the `nc` of
  the INVITE it acknowledges. That ACK also copies `Authorization` and
  `Proxy-Authorization`.
* **CANCEL.** It is no longer matched on the source address. A CANCEL that
  finds the INVITE transaction after a final response is answered with 200
  and does not change that response.
* A response Via without a branch does not crash the UAC. `OPTIONS *` is
  parsed as a URI with domain `"*"`.
* **Registrar.** A missing `q` stays 1.0, `q=0` is kept, and a negative or
  invalid `q` is a 400. Any expiration below `:min_time` is a 423.
  Registrations of the same address-of-record are serialized. In a cluster,
  deleting every contact leaves a tombstone so an older write cannot
  restore it. A `reg-id` without `+sip.instance`, when outbound is enabled,
  is rejected.
* **Proxy.** A missing Max-Forwards is forwarded as 70. A stateless send
  failure is answered with 503.
* **DNS failover (RFC 3263).** A 503, or timer B or F, tries the next
  target. The INVITE is acknowledged before the next one is sent. A UDP
  message that is too large is retried over TCP, resolving `_sip._tcp` when
  the request URI had no port.
* **Session timers.** Rewriting Session-Expires keeps `;refresher=`. A 2xx
  that has the header and no refresher makes the UAC refresh.
* **Offer/answer.** An answer that repeats the current SDP session version
  is not treated as a new offer.
* **TCP keepalive (RFC 5626).** A ping split across reads stays one ping. A
  lone CRLF that is not followed by another within 50 ms is a pong.
* **B2BUA.** While the B INVITE is in progress, a CANCEL, an early BYE or
  the end of the A dialog leaves the bridge up. A later 2xx is acknowledged
  and the B leg is hung up. A session refresh of an answered leg is sent
  again on that leg.
* **Automatic registration.** The refresh is scheduled from the granted
  Contact expiration. A new `start_register/4` for the same id ignores the
  result of the REGISTER still in flight. A 2xx resets the outbound failure
  count.
* **GRUU.** Temporary GRUUs are encrypted and authenticated. Set
  `sip: [gruu_secret: secret]` (at least 16 bytes, the same on every node)
  so they survive a restart and resolve on another node. Without it, the
  key stays local to the node.
* **Push.** Every push contact gets its own Feature-Caps header.
* **Asserted identity.** An untrusted source loses both
  P-Asserted-Identity and P-Preferred-Identity.
* **HEP.** A packet whose body does not fit in the 16-bit length is dropped
  instead of being truncated.
* **Overload control.** `:start` is `nil` or a float strictly between 0 and
  1. A wrapped `oc-seq` is recognized.
* **PUBLISH.** An explicit expiration of 0 stays 0. An initial PUBLISH with
  Expires 0 and no SIP-If-Match is not stored.
* **CI** also runs the tests on Elixir 1.18 / OTP 27. `.gitignore` ignores
  `.claude/`.
* Guides and moduledocs: the safety-net timeouts, the PUBLISH metas, the
  nonce scope, `ready?/1`, Recv-Info (INVITE and responses 101–299), the
  B2BUA cases above, and `Caracola.History` as a helper.

## 0.1.0 (2026-11-26)

First stable version, with the same code as 0.1.0-rc.3.

## 0.1.0-rc.3 (2026-11-26)

* `LICENSE` is now the verbatim text of the Apache License 2.0 (the
  previous `LICENSE.md` was not), and the copyright notice is in `NOTICE`.
* README: links to the documentation on HexDocs and to the Hex package.

## 0.1.0-rc.2 (2026-11-22)

* `Caracola.ready?/1` and `Caracola.wait_ready/2`: the SIP part of a
  service starts in the background, after `start_link` returns, so
  requests sent at once failed with `{:error, :service_not_started}`.
* Requests sent while a service is starting or stopping return
  `{:error, :service_not_started}` instead of raising an `ArgumentError`.
* Guides: fixes in the examples of the small PBX tutorial, getting
  started, sending and receiving requests, proxies, authentication,
  observability and writing plugins.

## 0.1.0-rc.1 (2026-11-21)

First version: a rewrite of NkSIP in Elixir, on Malla.

* **Core**: SIP (RFC 3261) with transactions, dialogs, proxies (stateless
  and stateful, with forking), SUBSCRIBE/NOTIFY and REFER; asynchronous
  routing; digest authentication with MD5, SHA-256 and SHA-512-256 (RFC 7616
  and RFC 8760); SDP offer/answer and WebRTC utilities.
* **Transports**: UDP, TCP, TLS, WS and WSS over IPv4 and IPv6, with
  RFC 3263 DNS.
* **Registration and NAT plugins**: `Caracola.Registrar` (with Path and
  Service-Route), `Caracola.Registrar.Cluster`, `Caracola.Outbound`,
  `Caracola.UACAutoOutbound`, `Caracola.UACAutoRegister`, `Caracola.Gruu`
  and `Caracola.Push`.
* **Call control plugins**: `Caracola.Rel100`, `Caracola.SessionTimers`,
  `Caracola.Refer`, `Caracola.Replaces`, `Caracola.Join`, `Caracola.B2BUA`,
  `Caracola.InfoPackages` and `Caracola.Siprec`.
* **Events and presence plugins**: `Caracola.EventCompositor`,
  `Caracola.Notifier`, `Caracola.Presence`, `Caracola.DialogInfo`,
  `Caracola.MessageWaiting`, `Caracola.Conference` and
  `Caracola.WatcherInfo`.
* **Security and load plugins**: `Caracola.AssertedIdentity`,
  `Caracola.StirShaken`, `Caracola.RateLimit` and
  `Caracola.OverloadControl`.
* **Routing**: `Caracola.Dispatcher` and `Caracola.History`.
* **Observability**: `:telemetry` events (`Caracola.Telemetry`) and HEP
  capture (`Caracola.HEP`).
* Guides, and two tutorials with their code in `examples/tutorial`.
* Interoperability and load tests with SIPp (`mix test --only sipp`,
  `mix test --only load`), FreeSWITCH (`--only freeswitch`), baresip
  (`--only baresip`) and Asterisk (`--only asterisk`).
