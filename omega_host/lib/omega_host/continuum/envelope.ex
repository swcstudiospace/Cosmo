defmodule OmegaHost.Continuum.Envelope do
  @moduledoc """
  The continuum stream envelope — json-xml-continuum Wave 4.

  Implements the W2 design artefact
  `schemas/stream-envelope.schema.json` (programme
  json-xml-continuum): every continuum stage ingests one envelope as
  JSON and emits one as JSON (round-trip conformance proposal K13);
  natural language travels only in `payload`, as a string wrapped in
  one pair of semantic XML tags. Composition with the existing
  continuum data plane is pinned as consts: `transport.ledger` is
  `databend`, `transport.flow` is `jetstream` (K17), and
  `kernel_state` reuses the kernel machine's five state names
  exactly — `proposed`, `active`, `gated`, `held`, `landed`.

  Validation is hand-rolled structural validation mirroring the
  schema's required fields, enums, consts, patterns and
  `additionalProperties: false` at every level: `mix.exs` carries no
  JSON-schema library and this wave adds none. JSON itself is Jason,
  the library the host already uses. The `payload` pattern is the
  schema's regex — a first filter, exactly as W2 recorded; the
  round-trip tests prove the property the flow depends on, payload
  byte-identity across encode → decode.

  Carriage (the owner's model: streams use a hook and are written as
  .json with XML tags): `OmegaHost.Continuum.Driver` builds one
  envelope per transition (`from_transition/1`) and emits it through
  `OmegaHost.Continuum.Flow.publish_envelope/1` after the transition
  publish; a consumer ingests with `Flow.ingest_envelope/1` /
  `decode/1`, which stamps `timestamps.received_at` on its working
  copy (absent on the wire form, per the schema).

  Chaining: a producer holding the previous envelope mints the next
  with `next/2` — `sequence` + 1, `previous_envelope_id` linked,
  `continuum_id` / `correlation_id` / `graph_id` inherited. The
  driver is stateless per transition, so driver-emitted envelopes
  carry the ledger sequence (the same `seq` the ledger row and the
  transition publish carry, so the three legs cross-check) and a
  freshly minted `envelope_id`, with `previous_envelope_id` omitted;
  the chain link is carried stage-to-stage by `next/2` wherever a
  stage holds its input envelope.

  JetStream subject naming (W4 adopts the W2 proposal):
  `continuum.<continuum_id>.<stage_id>` — see `subject/2`.
  """

  alias OmegaHost.Continuum

  @schema_version "1.0.0"
  @kernel_states ~w(proposed active gated held landed)
  @receipt_kinds ~w(gate test parse-receipt ledger-entry artefact other)
  @ledger "databend"
  @flow "jetstream"

  @top_keys ~w(schema_version envelope_id continuum_id correlation_id graph_id
               kernel_state payload phase previous_envelope_id receipts sequence
               stage tags timestamps transport)
  @required ~w(schema_version envelope_id continuum_id stage phase sequence
               kernel_state payload transport timestamps)
  @stage_keys ~w(id name attempt)
  @transport_keys ~w(ledger flow subject)
  @timestamps_keys ~w(emitted_at received_at)
  @receipt_keys ~w(kind ref sha256)
  @tag_keys ~w(trigger word_id capability_kind clause)

  @uuid_re ~r/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/
  @semver_re ~r/^[0-9]+\.[0-9]+\.[0-9]+$/
  @sha256_re ~r/^[a-f0-9]{64}$/
  @trigger_re ~r/^[#\/][A-Za-z0-9-]+$/
  # The schema's payload pattern, verbatim: the whole string wrapped
  # in one pair of matching semantic XML tags.
  @payload_re ~r/\A\s*<([a-z][a-z0-9-]*)((\s+[a-z][a-z0-9-]*="[^"]*")*)?>[\s\S]*<\/\1>\s*\z/

  def schema_version, do: @schema_version
  def kernel_states, do: @kernel_states

  @doc """
  The JetStream subject an envelope is published on:
  `continuum.<continuum_id>.<stage_id>` — the W2 example's naming,
  adopted as the convention in W4. It sits inside the stream's
  existing `continuum.>` capture, beside `continuum.machine.<node>`
  and `continuum.graph.<graph>`, and names the continuum and the
  emitting stage the way those name the machine and the graph.
  """
  def subject(continuum_id, stage_id), do: "continuum." <> continuum_id <> "." <> stage_id

  # ------------------------------------------------------------------
  # Build / chain

  @doc """
  Build an envelope from attributes (atom- or string-keyed map or
  keyword list). Required attributes: `continuum_id`, `stage_id`
  (or a `stage` map), `phase`, `kernel_state`, `payload`. Defaults:
  `schema_version`, a minted `envelope_id`, `sequence` 0, the pinned
  transport with the conventional subject, `emitted_at` now, empty
  `tags` / `receipts`. Returns `{:ok, envelope}` (a string-keyed map
  ready for `encode/1`) or `{:error, errors}`.
  """
  def build(attrs) do
    attrs = stringify_keys(attrs)

    envelope =
      %{
        "schema_version" => @schema_version,
        "envelope_id" => attrs["envelope_id"] || uuid4(),
        "continuum_id" => attrs["continuum_id"],
        "stage" => build_stage(attrs),
        "phase" => attrs["phase"],
        "sequence" => attrs["sequence"] || 0,
        "kernel_state" => attrs["kernel_state"],
        "payload" => attrs["payload"],
        "transport" => %{
          "ledger" => @ledger,
          "flow" => @flow,
          "subject" =>
            attrs["subject"] ||
              subject(to_string(attrs["continuum_id"]), to_string(stage_id(attrs)))
        },
        "timestamps" => %{"emitted_at" => attrs["emitted_at"] || Continuum.iso_now()},
        "tags" => attrs["tags"] || [],
        "receipts" => attrs["receipts"] || []
      }
      |> put_opt("graph_id", attrs["graph_id"])
      |> put_opt("correlation_id", attrs["correlation_id"])
      |> put_opt("previous_envelope_id", attrs["previous_envelope_id"])

    case validate(envelope) do
      :ok -> {:ok, envelope}
      {:error, _} = error -> error
    end
  end

  @doc """
  Mint the next envelope in a chain from the one a stage ingested:
  `sequence` increases by exactly one and `previous_envelope_id`
  links back to `previous`'s `envelope_id` (the K13 chain
  invariant). `continuum_id`, `correlation_id`, `graph_id` and (when
  not overridden) `stage` are inherited; everything else comes from
  `attrs`, as in `build/1`.
  """
  def next(previous, attrs) do
    attrs =
      attrs
      |> stringify_keys()
      |> Map.put("sequence", previous["sequence"] + 1)
      |> Map.put("previous_envelope_id", previous["envelope_id"])
      |> Map.put_new("continuum_id", previous["continuum_id"])
      |> Map.put_new("stage", previous["stage"])
      |> put_opt_new("correlation_id", previous["correlation_id"])
      |> put_opt_new("graph_id", previous["graph_id"])

    build(attrs)
  end

  @doc """
  Build the envelope for one continuum transition — the driver's
  stage output. `kernel_state` is the record's `to` state; `phase`
  is the transition event; the payload is an XML-tagged
  `<transition>` sentence describing the move (XML-escaped, so the
  payload stays well-formed whatever the note carries); a LAND
  transition's evidence ref rides in `receipts` as a `ledger-entry`
  reference — the body stays in the ledger, per the schema.
  """
  def from_transition(attrs) do
    attrs = stringify_keys(attrs)
    record = attrs["record"] || %{}

    build(%{
      "continuum_id" => attrs["continuum_id"],
      "stage_id" => attrs["stage_id"],
      "stage_name" => attrs["stage_name"],
      "phase" => record["event"],
      "sequence" => attrs["sequence"],
      "kernel_state" => record["to"],
      "payload" => transition_payload(attrs["stage_id"], record),
      "receipts" => transition_receipts(attrs["evidence_ref"]),
      "correlation_id" => attrs["correlation_id"]
    })
  end

  # ------------------------------------------------------------------
  # Encode / decode

  @doc """
  Validate an envelope and encode it as the wire JSON. Returns
  `{:ok, json}` or `{:error, errors}` — an invalid envelope never
  reaches the flow.
  """
  def encode(envelope) do
    with :ok <- validate(envelope) do
      Jason.encode(envelope)
    end
  end

  @doc """
  Decode one envelope JSON document at ingest: parse, validate, and
  stamp `timestamps.received_at` on the returned working copy (the
  wire form carries no `received_at`, per the schema). Returns
  `{:ok, envelope}` or `{:error, errors}`.
  """
  def decode(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, term} ->
        case validate(term) do
          :ok -> {:ok, stamp_received(term)}
          {:error, _} = error -> error
        end

      {:error, %Jason.DecodeError{}} ->
        {:error, ["not valid JSON"]}
    end
  end

  # ------------------------------------------------------------------
  # Validation (hand-rolled, mirroring stream-envelope.schema.json)

  @doc """
  Structural validation against the W2 stream-envelope schema:
  required fields, no additional properties at any level, the
  `kernel_state` enum, the pinned transport consts (K17), the UUID /
  semver / sha256 / trigger / payload patterns, and the nested
  `stage` / `transport` / `timestamps` / `receipts` / `tags` shapes.
  Returns `:ok` or `{:error, [message]}` naming every violation
  found.
  """
  def validate(term) when is_map(term) do
    errors =
      []
      |> check_extra(term, @top_keys, "envelope")
      |> check_required(term, @required, "envelope")
      |> check_pattern(term, "schema_version", @semver_re)
      |> check_uuid(term, "envelope_id")
      |> check_uuid(term, "previous_envelope_id")
      |> check_non_empty_string(term, "continuum_id")
      |> check_non_empty_string(term, "correlation_id")
      |> check_non_empty_string(term, "graph_id")
      |> check_non_empty_string(term, "phase")
      |> check_sequence(term)
      |> check_kernel_state(term)
      |> check_payload(term)
      |> check_stage(term)
      |> check_transport(term)
      |> check_timestamps(term)
      |> check_receipts(term)
      |> check_tags(term)

    case errors do
      [] -> :ok
      _ -> {:error, errors}
    end
  end

  def validate(_term), do: {:error, ["envelope must be a JSON object"]}

  defp check_required(errors, map, required, where) do
    Enum.reduce(required, errors, fn key, acc ->
      if Map.has_key?(map, key), do: acc, else: acc ++ ["#{where}.#{key} is required"]
    end)
  end

  defp check_pattern(errors, map, key, regex) do
    case Map.fetch(map, key) do
      :error ->
        errors

      {:ok, value} when is_binary(value) ->
        if Regex.match?(regex, value),
          do: errors,
          else: errors ++ ["#{key} does not match the schema pattern"]

      {:ok, _} ->
        errors ++ ["#{key} must be a string"]
    end
  end

  defp check_uuid(errors, map, key) do
    case Map.fetch(map, key) do
      :error ->
        errors

      {:ok, value} when is_binary(value) ->
        if Regex.match?(@uuid_re, value), do: errors, else: errors ++ ["#{key} must be a uuid"]

      {:ok, _} ->
        errors ++ ["#{key} must be a string"]
    end
  end

  defp check_non_empty_string(errors, map, key) do
    case Map.fetch(map, key) do
      :error ->
        errors

      {:ok, value} when is_binary(value) ->
        if String.length(value) >= 1,
          do: errors,
          else: errors ++ ["#{key} must be a non-empty string"]

      {:ok, _} ->
        errors ++ ["#{key} must be a string"]
    end
  end

  defp check_sequence(errors, map) do
    case Map.fetch(map, "sequence") do
      :error -> errors
      {:ok, value} when is_integer(value) and value >= 0 -> errors
      {:ok, _} -> errors ++ ["sequence must be an integer >= 0"]
    end
  end

  defp check_kernel_state(errors, map) do
    case Map.fetch(map, "kernel_state") do
      :error -> errors
      {:ok, value} when value in @kernel_states -> errors
      {:ok, _} -> errors ++ ["kernel_state must be one of: #{Enum.join(@kernel_states, ", ")}"]
    end
  end

  defp check_payload(errors, map) do
    case Map.fetch(map, "payload") do
      :error ->
        errors

      {:ok, value} when is_binary(value) ->
        cond do
          String.length(value) < 1 -> errors ++ ["payload must be a non-empty string"]
          Regex.match?(@payload_re, value) -> errors
          true -> errors ++ ["payload must be wrapped in one pair of XML tags"]
        end

      {:ok, _} ->
        errors ++ ["payload must be a string"]
    end
  end

  defp check_stage(errors, map) do
    case Map.fetch(map, "stage") do
      :error ->
        errors

      {:ok, stage} when is_map(stage) ->
        errors
        |> check_required(stage, ["id"], "stage")
        |> check_extra(stage, @stage_keys, "stage")
        |> check_non_empty_string(stage, "id")
        |> check_non_empty_string(stage, "name")
        |> check_attempt(stage)

      {:ok, _} ->
        errors ++ ["stage must be an object"]
    end
  end

  defp check_attempt(errors, stage) do
    case Map.fetch(stage, "attempt") do
      :error -> errors
      {:ok, value} when is_integer(value) and value >= 1 -> errors
      {:ok, _} -> errors ++ ["stage.attempt must be an integer >= 1"]
    end
  end

  defp check_transport(errors, map) do
    case Map.fetch(map, "transport") do
      :error ->
        errors

      {:ok, transport} when is_map(transport) ->
        errors
        |> check_required(transport, ["ledger", "flow"], "transport")
        |> check_extra(transport, @transport_keys, "transport")
        |> check_const(transport, "ledger", @ledger)
        |> check_const(transport, "flow", @flow)
        |> check_non_empty_string(transport, "subject")

      {:ok, _} ->
        errors ++ ["transport must be an object"]
    end
  end

  defp check_const(errors, map, key, expected) do
    case Map.fetch(map, key) do
      :error ->
        errors

      {:ok, ^expected} ->
        errors

      {:ok, _} ->
        errors ++ ["transport.#{key} must be #{inspect(expected)} (data plane pinned, K17)"]
    end
  end

  defp check_timestamps(errors, map) do
    case Map.fetch(map, "timestamps") do
      :error ->
        errors

      {:ok, timestamps} when is_map(timestamps) ->
        errors
        |> check_required(timestamps, ["emitted_at"], "timestamps")
        |> check_extra(timestamps, @timestamps_keys, "timestamps")
        |> check_datetime(timestamps, "emitted_at")
        |> check_datetime(timestamps, "received_at")

      {:ok, _} ->
        errors ++ ["timestamps must be an object"]
    end
  end

  defp check_datetime(errors, map, key) do
    case Map.fetch(map, key) do
      :error ->
        errors

      {:ok, value} when is_binary(value) ->
        if valid_datetime?(value),
          do: errors,
          else: errors ++ ["timestamps.#{key} must be an RFC 3339 date-time with offset"]

      {:ok, _} ->
        errors ++ ["timestamps.#{key} must be a string"]
    end
  end

  defp valid_datetime?(value) do
    case DateTime.from_iso8601(value) do
      {:ok, _dt, _offset} -> true
      _ -> false
    end
  end

  defp check_receipts(errors, map) do
    case Map.fetch(map, "receipts") do
      :error ->
        errors

      {:ok, receipts} when is_list(receipts) ->
        Enum.reduce(Enum.with_index(receipts), errors, fn {receipt, i}, acc ->
          check_receipt(acc, receipt, "receipts[#{i}]")
        end)

      {:ok, _} ->
        errors ++ ["receipts must be an array"]
    end
  end

  defp check_receipt(errors, receipt, where) when is_map(receipt) do
    errors
    |> check_required(receipt, ["kind", "ref"], where)
    |> check_extra(receipt, @receipt_keys, where)
    |> check_receipt_kind(receipt, where)
    |> check_non_empty_string(receipt, "ref")
    |> check_pattern(receipt, "sha256", @sha256_re)
  end

  defp check_receipt(errors, _receipt, where), do: errors ++ ["#{where} must be an object"]

  defp check_receipt_kind(errors, receipt, where) do
    case Map.fetch(receipt, "kind") do
      :error -> errors
      {:ok, kind} when kind in @receipt_kinds -> errors
      {:ok, _} -> errors ++ ["#{where}.kind must be one of: #{Enum.join(@receipt_kinds, ", ")}"]
    end
  end

  defp check_tags(errors, map) do
    case Map.fetch(map, "tags") do
      :error ->
        errors

      {:ok, tags} when is_list(tags) ->
        errors =
          Enum.reduce(Enum.with_index(tags), errors, fn {tag, i}, acc ->
            check_tag(acc, tag, "tags[#{i}]")
          end)

        if length(Enum.uniq(tags)) == length(tags),
          do: errors,
          else: errors ++ ["tags must not contain duplicates"]

      {:ok, _} ->
        errors ++ ["tags must be an array"]
    end
  end

  defp check_tag(errors, tag, where) when is_map(tag) do
    errors
    |> check_required(tag, ["trigger", "word_id", "capability_kind"], where)
    |> check_extra(tag, @tag_keys, where)
    |> check_pattern(tag, "trigger", @trigger_re)
    |> check_non_empty_string(tag, "word_id")
    |> check_non_empty_string(tag, "capability_kind")
    |> check_clause(tag, where)
  end

  defp check_tag(errors, _tag, where), do: errors ++ ["#{where} must be an object"]

  defp check_clause(errors, tag, where) do
    case Map.fetch(tag, "clause") do
      :error -> errors
      {:ok, value} when is_binary(value) -> errors
      {:ok, _} -> errors ++ ["#{where}.clause must be a string"]
    end
  end

  defp check_extra(errors, map, allowed, where) do
    extra = Map.keys(map) -- allowed

    if extra == [],
      do: errors,
      else:
        errors ++
          ["#{where} has additional properties not in the schema: #{Enum.join(extra, ", ")}"]
  end

  # ------------------------------------------------------------------
  # Internals

  defp build_stage(attrs) do
    case attrs["stage"] do
      stage when is_map(stage) ->
        stringify_keys(stage)

      _ ->
        %{"id" => attrs["stage_id"]}
        |> put_opt("name", attrs["stage_name"])
        |> put_opt("attempt", attrs["attempt"])
    end
  end

  defp stage_id(attrs) do
    case attrs["stage"] do
      %{"id" => id} -> id
      %{id: id} -> id
      _ -> attrs["stage_id"]
    end
  end

  defp transition_payload(node_id, record) do
    base =
      "Node #{node_id} moved from #{record["from"]} to #{record["to"]} " <>
        "on #{record["event"]} at #{record["at"]}."

    text =
      case record["note"] do
        note when is_binary(note) and note != "" -> base <> " Note: " <> note
        _ -> base
      end

    "<transition>" <> xml_escape(text) <> "</transition>"
  end

  defp transition_receipts(ref) when is_binary(ref) and ref != "",
    do: [%{"kind" => "ledger-entry", "ref" => ref}]

  defp transition_receipts(_ref), do: []

  # Escape the XML text-content metacharacters so an arbitrary note
  # cannot break the payload's single-tag wrapping. The escaped bytes
  # are the payload; the round trip preserves them byte-identically.
  defp xml_escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp stamp_received(envelope) do
    timestamps = Map.put(envelope["timestamps"], "received_at", Continuum.iso_now())
    Map.put(envelope, "timestamps", timestamps)
  end

  defp stringify_keys(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)

  defp put_opt_new(map, _key, nil), do: map
  defp put_opt_new(map, key, value), do: Map.put_new(map, key, value)

  defp uuid4 do
    <<u0::48, _::4, u1::12, _::2, u2::62>> = :crypto.strong_rand_bytes(16)
    hex = Base.encode16(<<u0::48, 4::4, u1::12, 2::2, u2::62>>, case: :lower)

    <<p1::binary-size(8), p2::binary-size(4), p3::binary-size(4), p4::binary-size(4),
      p5::binary-size(12)>> = hex

    Enum.join([p1, p2, p3, p4, p5], "-")
  end
end
