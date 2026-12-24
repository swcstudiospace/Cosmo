# Findings present when Dialyzer was adopted: unreachable catch-alls and
# branches that only exist when a value fixed at compile time (the trusted
# observer, test seams) is set. None is a defect. Fix and remove entries as
# these modules change; anything new fails CI.
[
  {"lib/cosmo_host/data_mesh.ex", :pattern_match_cov},
  {"lib/cosmo_host/event_currents.ex", :pattern_match},
  {"lib/cosmo_host/event_currents.ex", :pattern_match_cov},
  {"lib/cosmo_host/event_currents/checkpoint.ex", :pattern_match},
  {"lib/cosmo_host/event_currents/checkpoint.ex", :exact_compare},
  {"lib/cosmo_host/event_currents/checkpoint.ex", :guard_fail},
  {"lib/cosmo_host/learning/lessons.ex", :call_without_opaque},
  {"lib/cosmo_host/learning/lessons.ex", :call_with_opaque},
  {"lib/cosmo_host/workpool.ex", :pattern_match},
  {"lib/cosmo_host_web/controllers/connector_controller.ex", :pattern_match},
  {"lib/cosmo_host_web/controllers/connector_controller.ex", :pattern_match_cov},
  {"lib/cosmo_host_web/controllers/harness_controller.ex", :pattern_match},
  {"lib/cosmo_host_web/controllers/harness_controller.ex", :pattern_match_cov},
  {"lib/cosmo_host_web/controllers/health_controller.ex", :pattern_match},
  {"lib/cosmo_host_web/live/continuum_live.ex", :pattern_match}
]
