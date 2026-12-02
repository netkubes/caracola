Logger.configure(level: :warning)
# Interoperability (SIPp) and load tests run with `mix test --only sipp`
# and `mix test --only load`; capacity tests with `mix test --only capacity`
ExUnit.start(
  capture_log: true,
  assert_receive_timeout: 1_000,
  exclude: [:sipp, :load, :capacity, :freeswitch, :baresip, :asterisk, :hep, :cluster]
)
