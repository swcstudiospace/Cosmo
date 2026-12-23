# Wave 4 proof cleanup — removes ONLY this wave's proof artefacts
# (every forge graph id carries the lc-forge- prefix; no other
# programme uses it) so the proof can be re-run from a clean slate
# after a failed attempt. Dev-ledger hygiene, not a product path.
alias OmegaHost.Continuum.Ledger

delete_like = fn table, column, pattern ->
  sql = "DELETE FROM " <> table <> " WHERE " <> column <> " LIKE '" <> pattern <> "'"
  IO.puts("#{table}.#{column} ~ #{pattern}: #{inspect(Ledger.exec(sql))}")
end

for {table, column} <- [
      {"continuum_forge_runs", "graph_id"},
      {"continuum_forge_registry", "graph_id"},
      {"continuum_graph_policies", "graph_id"},
      {"continuum_graphs", "graph_id"},
      {"continuum_transitions", "graph_id"},
      {"continuum_snapshots", "graph_id"},
      {"continuum_outcomes", "episode_id"},
      {"continuum_receipts", "correlation_id"},
      {"continuum_episodes", "episode_id"}
    ] do
  delete_like.(table, column, "lc-forge-%")
end

# The trial episodes' companion graphs and their receipts.
for {table, column} <- [
      {"continuum_graphs", "graph_id"},
      {"continuum_transitions", "graph_id"},
      {"continuum_snapshots", "graph_id"},
      {"continuum_receipts", "correlation_id"}
    ] do
  delete_like.(table, column, "lc-episode-lc-forge-%")
end

# The forged artefacts' efficacy rows (born at register; a re-run
# must be born fresh or the shadow counts carry over).
:ok =
  Ledger.exec(
    "DELETE FROM continuum_efficacy WHERE artefact_id IN " <>
      "('learning_efficacy_report', 'learning-ledger-readback', 'forge_smoke_ping')"
  )

IO.puts("cleanup done")
