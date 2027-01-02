defmodule CosmoHost.DataPlane.Taxonomy do
  @moduledoc """
  GPC Data-Plane Upgrade, Wave 1 (BUILD-PLAN §3.2): the versioned
  JetStream subject taxonomy for the Event Currents.

  Version 1 is applied **additively** to the two existing streams:
  every v1 subject lives under a subject branch the streams already
  capture (`continuum.>` on CONTINUUM_MACHINES, `kb.>` on
  KANBANOS_BRIDGE), so no stream configuration changes and no
  existing subject moves. Retention is each stream's existing
  limits-policy retention, inherited per family below and **never
  shortened by this programme** — a family may only ever be recorded
  with retention greater than or equal to what its stream already
  guarantees.

  Measured stream facts at application time (2027-01-02, JetStream
  monitoring endpoint, programme record wave1/WAVE1-RECORD.md):
  CONTINUUM_MACHINES subjects `continuum.>`, `fabric.>`, max_age
  604800 s (7 days), duplicate window 120 s; KANBANOS_BRIDGE subject
  `kb.>`, max_age 2592000 s (30 days), duplicate window 120 s.

  Consumer rule (the taxonomy's idempotency contract): a consumer
  applies an event at most once per **idempotency key**. Publishers
  send the key as the `Nats-Msg-Id` header, so JetStream drops a
  repeat inside the duplicate window; consumers dedupe on the same
  key without a window limit, so a replay after the window still
  applies exactly once. `apply_once/3` is the reference consumer
  step: it takes the set of already-applied keys and returns the
  updated set, or `:duplicate` without running the effect.

  The artefact of record is `priv/data_plane/subject_taxonomy.json`
  (this module's families, serialised); the two must not drift —
  a test pins them together.
  """

  @version "1"

  @families %{
    transitions: %{
      stream: "CONTINUUM_MACHINES",
      subject_pattern: "continuum.v1.transitions.<graph_id>.<node_id>",
      retention: "stream limits policy; max_age 604800s (7d), inherited — never shortened",
      idempotency_key:
        "identity = <graph>|<node>|<seq>|<event>; key = sha256 hex of v1|transitions|<identity>",
      payload:
        "the transition record exactly as written to the ledger (node_id, seq, from/to, event, evidence ref)"
    },
    telemetry: %{
      stream: "CONTINUUM_MACHINES",
      subject_pattern: "continuum.v1.telemetry.<tool>",
      retention: "stream limits policy; max_age 604800s (7d), inherited — never shortened",
      idempotency_key:
        "identity = invocation_id (the tele- receipt id); key = sha256 hex of v1|telemetry|<invocation_id>",
      payload:
        "span descriptor: invocation id, tool, outcome, correlation, span shape version — never the invocation detail text"
    },
    checkpoints: %{
      stream: "CONTINUUM_MACHINES",
      subject_pattern: "continuum.v1.checkpoints.<kind>",
      retention: "stream limits policy; max_age 604800s (7d), inherited — never shortened",
      idempotency_key:
        "identity = <kind>|<checkpoint identity> (anchoring kind = window_start; consumer kind = subscription + consumer_seq); key = sha256 hex of v1|checkpoints|<identity>",
      payload: "checkpoint descriptor: kind, identity, watermark/seq range, hash or receipt ref"
    },
    mesh_registrations: %{
      stream: "CONTINUUM_MACHINES",
      subject_pattern: "continuum.v1.mesh.<product>",
      retention: "stream limits policy; max_age 604800s (7d), inherited — never shortened",
      idempotency_key: "identity = product_id; key = sha256 hex of v1|mesh|<product_id>",
      payload: "registration descriptor: product, owner, schema version, read path, graph id"
    },
    events: %{
      stream: "KANBANOS_BRIDGE",
      subject_pattern: "kb.v1.events.<dispatch>",
      retention: "stream limits policy; max_age 2592000s (30d), inherited — never shortened",
      idempotency_key: "identity = dispatch id; key = sha256 hex of v1|events|<dispatch_id>",
      payload: "dispatch event descriptor: dispatch id, stage, outcome, receipt ref"
    },
    actor_events: %{
      stream: "CONTINUUM_MACHINES",
      subject_pattern: "continuum.v1.actors.<actor_id>",
      retention: "stream limits policy; max_age 604800s (7d), inherited — never shortened",
      idempotency_key: "identity = <actor_id>|<seq>; key = sha256 hex of v1|actors|<identity>",
      payload:
        "actor event descriptor: actor id, seq, kind, snapshot ref — reserved in v1; the actor surface itself is Wave 2"
    }
  }

  @doc "The taxonomy version. Subjects carry it (`v1`); idempotency keys are sha256 hex over `v1|<family>|<identity>`."
  def version, do: @version

  @doc "All families, keyed by family name."
  def families, do: @families

  @doc "One family's definition, or nil."
  def family(name), do: Map.get(@families, name)

  @doc "The family names, sorted — the taxonomy's public surface."
  def family_names, do: @families |> Map.keys() |> Enum.sort()

  @doc """
  Build a concrete subject for a family from its segment values, in
  pattern order. A segment must be a single safe token (no dots,
  wildcards, whitespace or SQL metachars) — a segment that could
  forge another family's subject is refused.
  """
  def subject(family, segments) when is_list(segments) do
    case Map.fetch(@families, family) do
      :error ->
        {:error, {:unknown_family, family}}

      {:ok, %{subject_pattern: pattern}} ->
        parts = String.split(pattern, ".")

        placeholders = Enum.filter(parts, &String.starts_with?(&1, "<"))

        if length(placeholders) != length(segments) do
          {:error, {:segment_count, length(placeholders), length(segments)}}
        else
          case Enum.reduce_while(segments, {:ok, []}, fn seg, {:ok, acc} ->
                 if valid_segment?(seg),
                   do: {:cont, {:ok, acc ++ [seg]}},
                   else: {:halt, {:error, {:invalid_segment, seg}}}
               end) do
            {:ok, values} ->
              built =
                parts
                |> Enum.map_reduce(values, fn
                  "<" <> _, [v | rest] -> {v, rest}
                  literal, rest -> {literal, rest}
                end)
                |> elem(0)
                |> Enum.join(".")

              {:ok, built}

            error ->
              error
          end
        end
    end
  end

  @doc """
  The idempotency key for one event: the sha256 hex of
  `v1|<family>|<identity>`, where the identity is `parts` joined
  with `|` — the scheme registered in `continuum_current_streams`
  (schema_ref `gpc-taxonomy-v1`) and demonstrated live in the
  Wave 1 taxonomy proof (programme record wave1/WAVE1-PLANES.md).
  This exact string is the publisher's `Nats-Msg-Id` header and
  the consumer's dedupe key — one string, both sides.
  """
  def idempotency_key(family, parts) when is_list(parts) do
    token =
      case family do
        :transitions -> "transitions"
        :telemetry -> "telemetry"
        :checkpoints -> "checkpoints"
        :mesh_registrations -> "mesh"
        :actor_events -> "actors"
        :events -> "events"
        other -> raise ArgumentError, "unknown taxonomy family #{inspect(other)}"
      end

    identity = Enum.map_join(parts, "|", &to_string/1)

    :crypto.hash(:sha256, "v1|#{token}|#{identity}")
    |> Base.encode16(case: :lower)
  end

  @doc """
  The reference consumer step: apply `fun` only if `key` is not in
  `seen`. Returns `{:applied, new_seen}` or `{:duplicate, seen}`
  (effect not run). Replay-safe by construction: re-applying a
  replayed event with the same key is a no-op.
  """
  def apply_once(seen, key, fun) when is_function(fun, 0) do
    if MapSet.member?(seen, key) do
      {:duplicate, seen}
    else
      fun.()
      {:applied, MapSet.put(seen, key)}
    end
  end

  defp valid_segment?(seg) when is_binary(seg) and seg != "" do
    Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, seg)
  end

  defp valid_segment?(_), do: false
end
