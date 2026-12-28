# Two findings remain: compiler-generated boolean branches,
# reported without a source line. Anything new fails CI.
[
  {"lib/cosmo_host/event_currents/checkpoint.ex", :pattern_match, 1},
  {"lib/cosmo_host/desk_core.ex", :pattern_match, 1}
]
