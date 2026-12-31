# Findings that remain are dialyzer false positives, each scoped below.
# Anything new fails CI.
[
  # Compiler-generated boolean branches, reported without a source line.
  {"lib/cosmo_host/event_currents/checkpoint.ex", :pattern_match, 1},
  {"lib/cosmo_host/desk_core.ex", :pattern_match, 1},
  # MapSet opaque mismatches inside CosmoHost.Chat.Highlight: the language
  # configs are compile-time MapSet literals built and consumed only within
  # that module; dialyzer cannot reconcile their inferred internal type
  # with the opaque type MapSet.member?/2 expects at the classify/lex
  # call sites. Runtime behaviour is covered by the highlight tests.
  {"lib/cosmo_host/chat/highlight.ex", :call_without_opaque},
  {"lib/cosmo_host/chat/highlight.ex", :call_with_opaque},
  # Same MapSet opaque class in ChatLive.put_rows/1: ids is a MapSet
  # built by CosmoHost.Chat.Search (MapSet.new/union/put); dialyzer
  # success typing for the constructed set is the structural :sets
  # representation, which it then reports as mismatching the opaque
  # :sets.set(_) that MapSet.member?/2 expects. The nil case is split
  # out by a case in put_rows/1, so the call is runtime-safe.
  {"lib/cosmo_host_web/live/chat_live.ex", :call_without_opaque}
]
