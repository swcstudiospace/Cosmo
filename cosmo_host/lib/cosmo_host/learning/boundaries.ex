defmodule CosmoHost.Learning.Boundaries do
  @moduledoc """
  The named boundaries of the Learning Continuum's exchange legs
  (Wave 5). The design (§3.2, §4.1) routes Teachable Moments and
  Learnt Lessons through Substrate's governed memory surface. The
  write-path survey for this wave (phase record, 2026-12-23)
  established exactly which of those paths the host may walk at
  current admissions — and which it may not. Every leg that stops
  at a boundary records one of these strings verbatim in its
  receipts and rows, so the remainder is named in the ledger
  itself, not only in prose. Nothing here widens a scope: a
  boundary lifts only by the admission act it names.
  """

  @doc """
  The Substrate write boundary: `memory_write` exists on the live
  server and is admitted to *Muse sessions* through the
  `custom.substrate` connector (the `muse` surface, token read
  on-host by the connector's helper) — but the host's own
  Substrate connection (`CosmoHost.Connections.Substrate`) admits
  exactly one anonymous read (`planning_status`), presents no
  token, and has no write path. Host-side minting into Substrate
  memory (the `teachable:<slug>` fact, the `lesson:<slug>` entry,
  and the Agent Card appearance that follows) therefore stops
  here.
  """
  def substrate_write do
    "substrate-write-not-admitted: the host's Substrate connection admits one " <>
      "anonymous read (planning_status) and presents no token; memory_write is " <>
      "admitted only to Muse sessions via the custom.substrate connector " <>
      "(muse surface). Unblock: an admission decision extending the host " <>
      "connection to present the surface token for memory_write, or a Muse " <>
      "session relaying the write through its admitted connector path."
  end

  @doc """
  The Hindsight boundary: Hindsight is reached only through
  substrate-mcp's `memory_write` (store-lock enforced, census
  P-ES-8). It inherits the Substrate write boundary whole — there
  is no second, direct path, and this programme builds none.
  """
  def hindsight do
    "hindsight-via-substrate-only: Hindsight is reachable only through " <>
      "substrate-mcp memory_write (store-lock, census P-ES-8); it inherits " <>
      "the substrate-write boundary — " <> substrate_write()
  end

  @doc """
  The skill-lending boundary: `skill_lend_grant` / `skill_borrow`
  exist in the Substrate source (F16, SPE-51531) but
  `SUBSTRATE_SKILL_LENDING` is off (its registered default), the
  live server does not serve the lending tools, and the connector
  allowlist does not carry them. Enabling the flag is open
  question Q3 — an owner decision, recommended default recorded
  in the design, not ruled. Until then a targeted moment cannot
  be lent; it announces and pulls host-side instead (§3.2 legs 2–3
  built host-side; leg 1's lend step stops here).
  """
  def skill_lending do
    "skill-lending-disabled: SUBSTRATE_SKILL_LENDING is off (registered " <>
      "default) on the substrate server; skill_lend_grant/skill_borrow answer " <>
      "skill-lending.disabled in source and are absent from the live " <>
      "tools/list and the connector allowlist. Enabling is open question Q3 " <>
      "(owner decision). Targeted moments announce + pull host-side; no lend " <>
      "grant is requested."
  end

  @doc """
  The Realm receive-leg boundary (§3.4): Realm's four
  `lessons_*` / `skills_*` MCP tools are read-only pull over
  Realm's host-local knowledge store plus a daemon-side
  `memory_search` bridge. They are NOT admitted in the Realm
  connector; admission is an owner-approved category act (open
  question Q2). The receive leg is built so it works the day they
  are admitted; until then it refuses, naming this boundary.
  """
  def realm_pull do
    "realm-lessons-not-admitted: Realm's lessons_search/lessons_read/" <>
      "skills_list/skills_read are read-only pull tools (design §3.4) that " <>
      "are not admitted in the Realm connector; admission is an " <>
      "owner-approved category act (open question Q2). The receive leg is " <>
      "built against their reviewed schemas and refuses until admitted."
  end

  @doc "Every boundary this wave names, keyed by leg."
  def all do
    %{
      "substrate_write" => substrate_write(),
      "hindsight" => hindsight(),
      "skill_lending" => skill_lending(),
      "realm_pull" => realm_pull()
    }
  end
end
