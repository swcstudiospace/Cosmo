defmodule OmegaHost.EventCurrents.Checkpoint do
  @moduledoc """
  The Event Currents checkpoint verifier (W1 design §4): the
  independent checker that decides whether an `epoch` node may LAND,
  and writes the evidence that proves it.

  The verifier is a **pure core with the plane read and the
  plane-writing seam injected**, in the design's shape: `verify/1`
  compares a consumer's *claimed* position against a position the
  verifier *independently read* from the flow plane (the read itself
  is the caller's injected seam — stream info / consumer info in
  production, supplied values in the plane-disabled test env, census
  §7.3). The core is therefore fully testable with the plane
  disabled, and the same verdict drives both the pure machine-level
  path (`verify_and_land/3`) and the live driver path
  (`OmegaHost.EventCurrents.verify_and_land_epoch/3`).

  Independence is the design's load-bearing rule (§4): the evidence
  receipt is written **by the checkpoint verifier, not the
  consumer** — `tool: "event-currents.checkpoint"`,
  `outcome: "pass" | "fail"` — and the receipt's id is also a
  `continuum_outcomes` row id (the Learning §1.3 convention) with
  `scorer_kind = "verifier"`, so an epoch LAND under the
  outcome-typed policy (proposed K11) is satisfied by a verifier pass
  and refused by a fail or by any self-scored evidence. A consumer's
  self-report of its own progress never lands its own epoch: a
  self-scored outcome fails the LandGuard layer, and a claimed
  position that the independent read does not confirm fails the
  verification itself.

  A pass additionally requires the delivery gap to be zero: the
  independently read consumer position must be exactly the epoch
  window's end.

  ## [PROPOSED] checkpoint monotonicity — a domain check, not kernel law

  The design offers one currents-specific domain check to the
  conformance kit's owners, implemented here and labelled proposed
  wherever it appears: within one subscription, landed epochs'
  proven `consumer_seq` values are strictly increasing and each
  epoch's window start equals its predecessor's proven end (no
  silent gaps, no re-delivery counted twice). See
  `monotonicity_check/3`. It adds no state and no event, and it is
  not claimed as a kernel check until the kit adopts it.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Driver, Ledger, Machine}
  alias OmegaHost.EventCurrents.Registry
  alias OmegaHost.Learning.{LandGuard, Outcome, Store}

  @tool "event-currents.checkpoint"
  @scorer_kind "verifier"
  @scorer_id "event-currents.checkpoint-verifier"

  def tool, do: @tool
  def scorer_kind, do: @scorer_kind
  def scorer_id, do: @scorer_id

  # ------------------------------------------------------------------
  # [PROPOSED] Checkpoint monotonicity — the currents domain check.
  # Proposed in the W1 design §6 as an addition offered to the kit's
  # owners; a domain invariant of this continuum only, NOT kernel law.

  @doc """
  [PROPOSED — domain check, not kernel law] Checkpoint monotonicity:
  given the subscription's previous proven checkpoint row (or nil),
  a candidate epoch's window start and its proven consumer sequence,
  the candidate is monotone when there is no predecessor, or when
  its window start equals the predecessor's proven `consumer_seq`
  (no silent gap) **and** its proven `consumer_seq` is strictly
  greater than the predecessor's (no regression, no re-delivery
  counted twice). Returns `:ok` or `{:refused, why}`.
  """
  defp non_neg_int?(v), do: is_integer(v) and v >= 0

  defp previous_seqs_ok?(nil), do: true
  defp previous_seqs_ok?(%{} = p), do: non_neg_int?(p["consumer_seq"]) and non_neg_int?(p["stream_seq"])
  defp previous_seqs_ok?(_), do: false

  # F-35: string keys only at this layer — atom-key maps are
  # normalised once at the bind boundary, never silently here.
  defp seq_maps_match?(claimed, observed) do
    Map.keys(claimed) |> Enum.sort() == ["consumer_seq", "stream_seq"] and
      Map.keys(observed) |> Enum.sort() == ["consumer_seq", "stream_seq"] and
      claimed == observed
  end

  def monotonicity_check(nil, window_start, consumer_seq) do
    cond do
      not (non_neg_int?(window_start) and non_neg_int?(consumer_seq)) ->
        {:refused, "[PROPOSED checkpoint monotonicity] sequences must be non-negative integers"}

      window_start != 0 ->
        {:refused, "[PROPOSED checkpoint monotonicity] genesis window start must be 0, got #{inspect(window_start)}"}

      # F-98: zero-progress genesis (0/0) is not a proven checkpoint.
      consumer_seq <= window_start ->
        {:refused, "[PROPOSED checkpoint monotonicity] genesis consumer_seq must exceed window_start 0, got #{inspect(consumer_seq)}"}

      true ->
        :ok
    end
  end

  def monotonicity_check(previous, _window_start, _consumer_seq) when not is_map(previous) do
    {:refused,
     "[PROPOSED checkpoint monotonicity] previous checkpoint must be a map or nil: #{inspect(previous)}"}
  end

  def monotonicity_check(previous, window_start, consumer_seq) do
    prev_seq = previous["consumer_seq"]

    cond do
      not (is_integer(window_start) and window_start >= 0 and is_integer(consumer_seq) and
             consumer_seq >= 0 and is_integer(prev_seq) and prev_seq >= 0 and
             non_neg_int?(previous["stream_seq"])) ->
        {:refused,
         "[PROPOSED checkpoint monotonicity] sequences must be non-negative integers: " <>
           "window_start=#{inspect(window_start)} consumer_seq=#{inspect(consumer_seq)} previous=#{inspect(prev_seq)}"}


      window_start != prev_seq ->
        {:refused,
         "[PROPOSED checkpoint monotonicity] window start #{inspect(window_start)} does not equal " <>
           "the predecessor's proven consumer_seq #{inspect(prev_seq)} — a silent gap"}

      not (is_integer(consumer_seq) and is_integer(prev_seq) and consumer_seq > prev_seq) ->
        {:refused,
         "[PROPOSED checkpoint monotonicity] proven consumer_seq #{inspect(consumer_seq)} is not " <>
           "strictly greater than the predecessor's #{inspect(prev_seq)} — a regression or a re-delivery"}

      true ->
        :ok
    end
  end

  @doc """
  [PROPOSED — domain check, not kernel law] True when a list of
  proven checkpoint rows (in landing order) is monotone: each row's
  `consumer_seq` strictly greater than the previous row's.
  """
  def monotone_sequence?(rows) do
    rows
    |> Enum.map(& &1["consumer_seq"])
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.all?(fn [a, b] -> is_integer(a) and a >= 0 and is_integer(b) and b >= 0 and b > a end) and
      Enum.all?(rows, fn r -> is_integer(r["consumer_seq"]) and r["consumer_seq"] >= 0 end)
  end

  # ------------------------------------------------------------------
  # Pure core: the verification record

  @doc """
  Verify an epoch's checkpoint. Pure: no plane, no process — the
  independently read position is supplied by the caller's seam.

  Input (string keys):

    * `"stream_subject"`, `"epoch_node_id"`, `"subscription"` — what
      is being verified;
    * `"window_start"`, `"window_end"` — the epoch window bounds, as
      consumer sequences;
    * `"claimed"` — `%{"stream_seq", "consumer_seq"}` the consumer
      reports for itself;
    * `"observed"` — `%{"stream_seq", "consumer_seq"}` the verifier
      independently read from the flow plane;
    * `"previous"` — the subscription's previous proven checkpoint
      row, or nil (the [PROPOSED] monotonicity check reads it);
    * `"receipt_id"` — the id the evidence receipt will carry;
    * `"at"` — the verifier's run timestamp (defaults to now).

  Returns the verification: the verdict (`"pass"` only when the
  claimed position matches the independently read position, the gap
  to the window end is zero, and the [PROPOSED] monotonicity check
  passes), the gap, the failing check names, the `detail` map the
  evidence receipt carries, and — on a pass only — the proven
  checkpoint registry row (progress lives in receipts and registry
  rows, never in machine state).
  """
  def verify(input) when not is_map(input), do: verify(%{})

  def verify(input) do
    at = if is_binary(input["at"]), do: input["at"], else: Continuum.iso_now()
    claimed = if is_map(input["claimed"]), do: input["claimed"], else: %{}
    observed = if is_map(input["observed"]), do: input["observed"], else: %{}
    window_start = input["window_start"]
    window_end = input["window_end"]
    gap = if is_integer(window_end) and is_integer(observed["consumer_seq"]), do: window_end - observed["consumer_seq"]

    mono =
      # F-35: monotonicity_check/3 already refuses genesis ws != 0.
      case monotonicity_check(input["previous"], window_start, observed["consumer_seq"]) do
        :ok -> "pass"
        {:refused, _why} -> "fail"
      end

    checks = [
      %{
        "name" => "window-bounds",
        "result" =>
          if(is_integer(window_start) and window_start >= 0 and is_integer(window_end) and
               window_end >= 0 and window_end >= window_start,
             do: "pass",
             else: "fail"
           )
      },
      %{
        "name" => "integer-sequences",
        "result" =>
          if(non_neg_int?(claimed["stream_seq"]) and non_neg_int?(claimed["consumer_seq"]) and
               non_neg_int?(observed["stream_seq"]) and non_neg_int?(observed["consumer_seq"]) and
               previous_seqs_ok?(input["previous"]),
             do: "pass",
             else: "fail"
           )
      },
      %{
        "name" => "claimed-matches-observed",
        # F-45: exact two-field seq maps only — smuggled extra keys
        # on either side fail here, matching reverify's extraction.
        "result" => if(seq_maps_match?(claimed, observed), do: "pass", else: "fail")
      },
      %{"name" => "window-complete", "result" => if(gap == 0, do: "pass", else: "fail")},
      %{
        "name" => "target-binding",
        "result" => if(target_binding_ok?(input), do: "pass", else: "fail")
      },
      # [PROPOSED] checkpoint monotonicity — domain check, not kernel law.
      %{"name" => "checkpoint-monotonicity", "result" => mono}
    ]

    failing = for c <- checks, c["result"] == "fail", do: c["name"]
    verdict = if failing == [], do: "pass", else: "fail"

    detail = %{
      "stream_subject" => input["stream_subject"],
      "epoch_node_id" => input["epoch_node_id"],
      "subscription" => input["subscription"],
      "window_start" => window_start,
      "window_end" => window_end,
      "claimed_stream_seq" => claimed["stream_seq"],
      "claimed_consumer_seq" => claimed["consumer_seq"],
      "observed_stream_seq" => observed["stream_seq"],
      "observed_consumer_seq" => observed["consumer_seq"],
      "gap" => gap,
      "checks" => checks,
      "verified_at" => at
    }

    checkpoint =
      if verdict == "pass" do
        Registry.checkpoint_row(%{
          "epoch_node_id" => input["epoch_node_id"],
          "subscription" => input["subscription"],
          "stream_seq" => observed["stream_seq"],
          "consumer_seq" => observed["consumer_seq"],
          "checkpoint_at" => at,
          "receipt_id" => input["receipt_id"],
          "window_start" => window_start
        })
      end

    %{
      "tool" => @tool,
      "outcome" => verdict,
      "verdict" => verdict,
      "checks" => checks,
      "failing" => failing,
      "gap" => gap,
      "detail" => detail,
      "checkpoint" => checkpoint,
      "at" => at
    }
  end

  # The evidence must be bound to its target: the epoch node id
  # parses as currents epoch-<consumer>-<n>, the subscription is
  # that epoch's sub-<consumer>, and the stream subject belongs to
  # that stream. A checkpoint proven for epoch A therefore cannot
  # be cited for epoch B.
  @doc false
  def epoch_parts(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      ["event-currents", stream, leaf] when stream != "" ->
        if Registry.valid_segment?(stream) do
          case Regex.run(~r/^epoch-(.+)-(\d+)\z/, leaf) do
            [_, consumer, _n] -> if Registry.valid_consumer_segment?(consumer), do: {stream, consumer}, else: nil
            _ -> nil
          end
        else
          nil
        end

      _ ->
        nil
    end
  end

  def epoch_parts(_node_id), do: nil

  defp target_binding_ok?(input) do
    case epoch_parts(input["epoch_node_id"]) do
      {stream, consumer} ->
        subject_ok =
          is_binary(input["stream_subject"]) and
            Enum.all?(String.split(input["stream_subject"], "."), &(&1 != "")) and
            (input["stream_subject"] == stream or
               String.starts_with?(input["stream_subject"], stream <> ".")) and
            subject_pattern_ok?(input)

        input["subscription"] in ["sub-" <> consumer, "event-currents/#{stream}/sub-#{consumer}"] and subject_ok

      nil ->
        false
    end
  end

  # When the defined stream's pattern is supplied (live path fetches
  # the registry row), the subject must match that pattern, not merely
  # share the stream prefix. Pure verify has no pattern to check.
  defp subject_pattern_ok?(input) do
    pattern = input["subject_pattern"] || get_in(input, ["stream_row", "subject_pattern"])

    is_nil(pattern) or pattern == "" or subject_matches_pattern?(input["stream_subject"], pattern)
  end

  @doc "NATS-style subject match: `>` trailing wildcard, `*` single token, else literal."
  def subject_matches_pattern?(subject, pattern) when is_binary(subject) and is_binary(pattern) do
    s = String.split(subject, ".")
    p = String.split(pattern, ".")

    subject != "" and pattern != "" and
      Enum.all?(s, &(&1 != "")) and Enum.all?(p, &(&1 != "")) and
      match_tokens(s, p)
  end

  def subject_matches_pattern?(_, _), do: false

  defp match_tokens([], []), do: true
  # `>` requires at least one subject token (NATS semantics).
  defp match_tokens([_ | _], [">"]), do: true
  defp match_tokens([x | xs], [t | ts]) when t == "*" or t == x, do: match_tokens(xs, ts)
  defp match_tokens(_, _), do: false

  @doc "The BLOCK reason a failed verification carries: the failing checks, named."
  def block_reason(verification) do
    "checkpoint verification failed: " <> Enum.join(verification["failing"], ", ")
  end

  @doc "A fresh verification receipt/outcome id (`currents-ckpt-<ms>-<hex6>`)."
  def receipt_id do
    # F-8: 128-bit randomness — a receipt id must never be
    # predictable/guessable enough to squat its seed-cap slot.
    "currents-ckpt-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower))
  end

  @doc "The evidence ref a verification receipt resolves under."
  def evidence_ref(receipt_id), do: "ledger://receipts/" <> receipt_id

  @doc """
  The outcome-contract attrs for a verification (Learning §1.3
  shape): the outcome's id **is** the receipt id, the scorer is the
  checkpoint verifier as `verifier` — never the consumer — and the
  cited evidence is the proven checkpoint (epoch node + consumer
  sequence), or the stream subject when no checkpoint was proven.
  """
  def outcome_attrs(verification, outcome_id, node_id) do
    detail = verification["detail"]

    evidence =
      case verification["checkpoint"] do
        %{} = row -> ["checkpoint:#{row["epoch_node_id"]}@consumer_seq=#{row["consumer_seq"]}"]
        _ -> ["stream:#{detail["stream_subject"]}"]
      end

    %{
      "outcome_id" => outcome_id,
      "episode_id" => node_id,
      "node_id" => node_id,
      "artefact_ref" => node_id,
      "scorer_kind" => @scorer_kind,
      "scorer_id" => @scorer_id,
      "verdict" => verification["verdict"],
      "evidence_refs" => evidence,
      "scored_at" => verification["at"],
      "supersedes" => nil
    }
  end

  # ------------------------------------------------------------------
  # The plane-writing seam (production writer)

  @doc """
  Write a verification's evidence to the plane: the
  `continuum_receipts` receipt (`tool: "event-currents.checkpoint"`)
  and the `continuum_outcomes` row whose id is the receipt id, plus
  — on a pass — the proven checkpoint registry row. Written by the
  verifier, never the consumer. With the plane disabled this fails
  closed with `{:error, :ledger_disabled}` (F-41) — never `:ok`, so
  no caller can mistake unminted evidence for a verified seed; the
  pure suite injects `:seed_fun` instead. Live, any write failure is
  an error, never a silent pass.
  """
  def seed_evidence(receipt_id, verification, node_id), do: seed_evidence(receipt_id, verification, node_id, [])

  def seed_evidence(receipt_id, verification, node_id, opts) do
    cond do
      not is_map(verification) ->
        {:error, :evidence_not_bound_to_target}

      not json_encodable?(verification["detail"]) ->
        {:error, :evidence_detail_not_encodable}

      not Ledger.enabled?() ->
        {:error, :ledger_disabled}

      true ->
        # Every check below runs before any write; a failure there
        # compensates nothing, so evidence seeded earlier under a
        # reused receipt id is never deleted by a failing attempt.
        with :ok <- Registry.ensure_tables(),
             :ok <- Store.ensure_tables(),
             :ok <- evidence_binding_ok?(verification, node_id),
             :ok <- seed_machine_ok?(node_id),
             {:ok, previous} <- seed_previous(node_id),
             {:ok, subject_pattern} <- seed_pattern_checked(verification["detail"]),
             :ok <- independent_position_ok?(verification, node_id, opts),
             :ok <-
               reverify_evidence(verification, receipt_id, previous,
                 subject_pattern: subject_pattern
               ),
             :ok <- seed_cap_absent?(receipt_id),
             :ok <- receipt_id_absent?(receipt_id),
             :ok <- checkpoint_writable?(node_id),
             # F-73: checkpoint_writable?/1 may have rolled back
             # orphaned evidence; the epoch may have landed during
             # that recovery — re-prove unlandedness before minting.
             :ok <- seed_machine_ok?(node_id),
             {:ok, validated} <- Outcome.validate(outcome_attrs(verification, receipt_id, node_id)),
             :ok <- seed_preflight_ok?(verification, {:ok, previous}) do
          # F-33/F-55/F-4/F-9: mint the unguessable per-evidence
          # capability and persist only its hash BEFORE any evidence
          # write, so the checkpoint insert inside write_evidence can
          # require this caller to hold it — copyable outcome/receipt
          # rows alone never authorize squatting the checkpoint slot.
          # The plaintext is returned only to this seeding caller.
          capability = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)

          case store_seed_cap(receipt_id, node_id, capability) do
            :ok ->
              # F-73: final landed recheck after cap mint, before any
              # evidence write — a node landed during recovery must
              # not gain a stranded pass receipt.
              case seed_machine_ok?(node_id) do
                :ok ->
                  case write_evidence(receipt_id, verification, node_id, validated, capability) do
                    {:ok, _written} ->
                      {:ok, capability}

                    {:error, reason, written} ->
                      case do_rollback_evidence(receipt_id, node_id, written) do
                        :ok ->
                          _ = Registry.delete_seed_cap(receipt_id, node_id, capability)
                          {:error, reason}

                        {:error, _} = compensation ->
                          {:error, {:compensation_failed, reason, compensation, capability}}

                        {:refused, _} = compensation ->
                          {:error, {:compensation_failed, reason, compensation, capability}}
                      end
                  end

                {:error, _} = recheck_error ->
                  _ = Registry.delete_seed_cap(receipt_id, node_id, capability)
                  recheck_error
              end

            {:error, _} = error ->
              error
          end
        end
    end
  end

  defp json_encodable?(term) do
    _ = Jason.encode!(term)
    true
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  # F-1: live seeding requires a real, unlanded epoch machine (snapshot
  # present, not landed); plane-disabled paths keep the pure seam.
  # The landed-predecessor half is seed_previous/1's proven_predecessor?
  # check (which requires landed?/1) in the same with-chain.
  defp seed_machine_ok?(node_id) do
    if Ledger.enabled?() do
      cond do
        Registry.landed?(node_id) -> {:error, :epoch_already_landed}
        match?({:ok, _}, Ledger.fetch_snapshot_row(node_id)) -> :ok
        true -> {:error, :epoch_machine_not_found}
      end
    else
      :ok
    end
  end

  # Write outcome, receipt, checkpoint in order, tracking exactly
  # which rows this call inserted so compensation never touches
  # pre-existing rows.
  defp write_evidence(receipt_id, verification, node_id, validated, capability) do
    written = %{checkpoint: false, outcome: false, receipt: false}

    # Encode BEFORE any insert: a non-encodable detail must never
    # orphan the outcome row written ahead of the receipt encode.
    if not json_encodable?(verification["detail"]) do
      {:error, {:error, :evidence_detail_not_encodable}, written}
    else
    _ = written

    case Store.insert_outcome(validated) do
      :ok ->
        written = %{written | outcome: true}

        case Driver.seed_receipt(receipt_id, @tool, verification["outcome"], Jason.encode!(verification["detail"]), node_id) do
          {:ok, _seeded} ->
            written = %{written | receipt: true}

            case insert_checkpoint_row(verification["checkpoint"], capability) do
              :ok -> {:ok, %{written | checkpoint: not is_nil(verification["checkpoint"])}}
              {:error, _} = error ->
                # F-28: never claim a winner's checkpoint as written;
                # compensation deletes only rows this call inserted.
                {:error, error, written}
            end

          {:error, _} = error ->
            {:error, error, written}
        end

      {:error, _} = error ->
        {:error, error, written}
    end
    end
  end

  @doc false
  # F-76: only the host/operator-configured observer fun is trusted
  # live; a beneficiary-supplied fun is never independent proof.
  # F-2: the trust root is frozen at compile time (host config), never
  # read from runtime-mutable Application env — a co-resident caller
  # doing Application.put_env cannot mint a trusted observer.
  @trusted_observer Application.compile_env(:omega_host, :event_currents_observer_fun, nil)

  def trusted_observer?(fun) when is_function(fun) do
    trusted = @trusted_observer

    cond do
      # Live, a fun presented by a caller is never proof of
      # independence — only the internally resolved configured
      # observer (configured_observer_fun/0, never handed out) is
      # invoked. Equality/MFA identity of a presented fun is copyable.
      Ledger.enabled?() -> false
      is_function(trusted) -> trusted == fun
      is_tuple(trusted) ->
        # F-2: a 2-tuple is not trusted (arity must be explicit), and
        # only a bare external MFA fun with no captured environment
        # (no attacker-chosen pre-bound arguments) is trusted.
        case trusted do
          {mod, fname, arity} when is_atom(mod) and is_atom(fname) and arity in [1, 2] ->
            Function.info(fun, :module) == {:module, mod} and
              Function.info(fun, :name) == {:name, fname} and
              Function.info(fun, :arity) == {:arity, arity} and
              Function.info(fun, :type) == {:type, :external} and
              Function.info(fun, :env) == {:env, []}

          _ ->
            false
        end
      true -> false
    end
  end

  def trusted_observer?(_fun), do: false

  # The host-configured trusted observer as a callable fun (F-2 fresh
  # re-read at LAND time); nil when none is configured. Private: the
  # trusted fun is never handed to callers, so knowledge of it cannot
  # be passed back into seed_evidence/4 as caller credentials — live
  # paths resolve it only here, inside this module.
  @doc false
  # F-58: distinguishes "no observer configured" (degraded) from untrusted/forged.
  def observer_configured?, do: not is_nil(configured_observer_fun())

  defp configured_observer_fun do
    case @trusted_observer do
      fun when is_function(fun) -> fun
      {mod, fname, arity} when is_atom(mod) and is_atom(fname) and arity in [1, 2] ->
        try do :erlang.make_fun(mod, fname, arity) rescue _ -> nil catch _, _ -> nil end
      _ -> nil
    end
  end

  @doc false
  # Fresh independent-position check for a verification-shaped map
  # (F-2): always invokes the trusted observer (no cached position).
  def verify_independent_position(verification, node_id, opts \\ []) do
    # F-67: live with no configured observer fails closed — frozen
    # receipt detail is never treated as proven without a fresh
    # independent read; live caller funs are never consulted.
    if Ledger.enabled?() and not observer_configured?() do
      {:error, :independent_position_read_required}
    else
    # F-33: LAND-time check — the proven position is historical, so a
    # consumer that has legitimately advanced past it still binds
    # (>= detail); regression below it fails. Seed-time equality
    # remains in independent_position_ok?/3.
    detail = verification["detail"] || %{}

    case independent_position_observed(verification, node_id, Keyword.delete(opts, :observed_position)) do
      {:ok, observed} ->
        if non_neg_int?(observed["consumer_seq"]) and non_neg_int?(observed["stream_seq"]) and
             is_integer(detail["observed_consumer_seq"]) and is_integer(detail["observed_stream_seq"]) and
             observed["consumer_seq"] >= detail["observed_consumer_seq"] and
             observed["stream_seq"] >= detail["observed_stream_seq"],
           do: :ok,
           else: {:error, :observed_position_mismatch}

      {:error, _} = error ->
        error
    end
    end
  end

  # Shared fresh observer read for verify_independent_position/3;
  # arity 0 refused (F-32), result filtered to the two seq fields (F-47).
  defp independent_position_observed(verification, node_id, opts) do
    fun =
      if Ledger.enabled?(),
        do: configured_observer_fun(),
        else: Keyword.get(opts, :observe_fun) || configured_observer_fun()

    if is_function(fun) and (Ledger.enabled?() or trusted_observer?(fun)) do
      input =
        case epoch_parts(node_id) do
          {stream, consumer} ->
            %{"epoch_node_id" => node_id, "stream_subject" => stream, "subscription" => "event-currents/#{stream}/sub-#{consumer}"}

          _ ->
            %{"epoch_node_id" => node_id, "stream_subject" => nil, "subscription" => nil}
        end

      result =
        try do
          case Function.info(fun, :arity) do
            {:arity, 2} -> fun.(node_id, input)
            {:arity, 1} -> fun.(input)
            {:arity, arity} -> {:error, {:unsupported_observer_arity, arity}}
          end
        rescue
          e -> {:error, {:observer_raised, e.__struct__}}
        catch
          _, _ -> {:error, :observer_caught}
        end

      case result do
        {:ok, %{} = o} -> {:ok, Map.take(stringify(o), ["stream_seq", "consumer_seq"])}
        %{} = o -> {:ok, Map.take(stringify(o), ["stream_seq", "consumer_seq"])}
        {:error, _} = e -> e
        _ -> {:error, :independent_position_unreadable}
      end
    else
      if is_function(fun), do: {:error, :independent_observer_untrusted}, else: {:error, :independent_position_read_required}
    end
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  # F-38/F-39: never inspect a seed capability into a refusal/log string.
  # F-104: recurse any-arity tuples/maps/lists and bare 64-hex caps.
  defp redact_capability({:compensation_failed, reason, compensation, _cap}),
    do: {:compensation_failed, redact_capability(reason), redact_capability(compensation), :redacted}

  defp redact_capability(term) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&redact_capability/1) |> List.to_tuple()

  defp redact_capability(map) when is_map(map) do
    Map.new(map, fn {k, v} ->
      if k |> to_string() |> String.downcase() |> String.contains?("cap"), do: {k, :redacted}, else: {k, redact_capability(v)}
    end)
  end

  defp redact_capability(list) when is_list(list), do: Enum.map(list, &redact_capability/1)

  defp redact_capability(value) when is_binary(value) do
    if Regex.match?(~r/^[0-9a-f]{64}$/, value), do: :redacted, else: value
  end

  defp redact_capability(other), do: other

  @doc false
  # Live independent read for EventCurrents.verify_and_land_epoch/3:
  # resolves and invokes only the internally configured observer —
  # the caller supplies no fun and gains no copyable credential.
  def read_configured_position(node_id, input) do
    case configured_observer_fun() do
      fun when is_function(fun) ->
        result =
          try do
            case Function.info(fun, :arity) do
              {:arity, 2} -> fun.(node_id, input)
              {:arity, 1} -> fun.(input)
              {:arity, arity} -> {:error, {:unsupported_observer_arity, arity}}
            end
          rescue
            e -> {:error, {:observer_raised, e.__struct__, Exception.message(e)}}
          catch
            kind, term -> {:error, {:observer_caught, kind, term}}
          end

        # F-63: hand callers only the two sequence fields, never raw observer output.
        case result do
          {:ok, %{} = observed} -> {:ok, observed |> stringify() |> Map.take(["stream_seq", "consumer_seq"])}
          %{} = observed -> {:ok, observed |> stringify() |> Map.take(["stream_seq", "consumer_seq"])}
          {:error, _} = error -> error
          other -> {:error, {:no_position, other}}
        end

      _ ->
        {:error, :independent_position_read_required}
    end
  end

  # Minting evidence requires an independent position read agreeing
  # with the verification detail — a caller-built map alone never
  # suffices on the live plane (F-15).
  defp independent_position_ok?(verification, node_id, opts) do
    # F-2: live, a caller-supplied observer fun is never credentials —
    # only the internally configured trusted observer is invoked, so
    # presenting the trusted fun (or any fun) to seed_evidence/4 or a
    # LAND path authenticates nothing. Plane-disabled, the injected
    # fun remains the test seam.
    fun =
      if Ledger.enabled?() do
        configured_observer_fun()
      else
        Keyword.get(opts, :observe_fun) || Keyword.get(opts, :observed_fun) ||
          Keyword.get(opts, :observer_fun) || Keyword.get(opts, :position_fun) ||
          configured_observer_fun()
      end

    # Live, `fun` was resolved internally above (configured_observer_fun/0),
    # trusted by construction; plane-disabled it must pass trusted_observer?/1.
    if is_function(fun) and (Ledger.enabled?() or trusted_observer?(fun)) do
      detail = verification["detail"] || %{}

      # F-42: hand the observer no claimed/observed positions to
      # echo — only target identity; it must read its own source.
      # F-2: derive observer input from node_id, never from receipt
      # detail; and refuse detail that disagrees with the derivation.
      derived =
        case epoch_parts(node_id) do
          {stream, consumer} -> {stream, "event-currents/#{stream}/sub-#{consumer}", "sub-" <> consumer}
          _ -> nil
        end

      input =
        case derived do
          {stream, full_sub, _bare} ->
            %{"epoch_node_id" => node_id, "stream_subject" => stream, "subscription" => full_sub}

          _ ->
            %{"epoch_node_id" => node_id, "stream_subject" => nil, "subscription" => nil}
        end

      # F-27: bind by epoch id (unambiguous stream+consumer) and
      # never invoke the observer for nil/unbound derivations.
      detail_bound? =
        case derived do
          {stream, full_sub, bare} ->
            detail["epoch_node_id"] == node_id and detail["subscription"] in [full_sub, bare] and
              is_binary(detail["stream_subject"]) and
              (detail["stream_subject"] == stream or String.starts_with?(detail["stream_subject"], stream <> "."))

          _ ->
            false
        end

      if not detail_bound? do
        {:error, :evidence_not_bound_to_target}
      else

      # F-2: never shortcut to a caller-supplied cached position
      # (:observed_position) — the trusted observer is always invoked
      # for this seed and its fresh read is authoritative.
      result =
        try do
          case Function.info(fun, :arity) do
            {:arity, 2} -> fun.(node_id, input)
            {:arity, 1} -> fun.(input)
            # F-32: arity-0 receives no node binding — refused everywhere.
            {:arity, arity} -> {:error, {:unsupported_observer_arity, arity}}
          end
        rescue
          e -> {:error, {:observer_raised, e.__struct__, Exception.message(e)}}
        catch
          kind, term -> {:error, {:observer_caught, kind, term}}
        end

      # F-75: accept the same contract as independent_observed/3 —
      # a bare map or {:ok, map} from the trusted observer.
      observed =
        case result do
          {:ok, %{} = observed} -> Map.new(observed, fn {k, v} -> {to_string(k), v} end)
          %{} = observed -> Map.new(observed, fn {k, v} -> {to_string(k), v} end)
          _ -> nil
        end

      # F-2: a caller-supplied :observed_position is never
      # authoritative over this fresh read — the fresh trusted-observer
      # result must equal the verification detail.
      cond do
        not detail_bound? ->
          {:error, :evidence_not_bound_to_target}

        is_nil(observed) ->
          {:error, :independent_position_unreadable}

        not (non_neg_int?(observed["stream_seq"]) and non_neg_int?(observed["consumer_seq"])) ->
          {:error, :observed_position_mismatch}

        observed["stream_seq"] != detail["observed_stream_seq"] or
            observed["consumer_seq"] != detail["observed_consumer_seq"] ->
          {:error, :observed_position_mismatch}

        true ->
          :ok
      end
      end
    else
      if is_function(fun),
        do: {:error, :independent_observer_untrusted},
        else: {:error, :independent_position_read_required}
    end
  end

  # The proven predecessor is read from the registry, never taken
  # from the caller-built verification map (F-2).
  defp seed_previous(node_id) do
    case epoch_parts(node_id) do
      {stream, consumer} ->
        sub = "event-currents/#{stream}/sub-#{consumer}"

        case Registry.latest_checkpoint_for(sub) do
          # F-61/F-64: a corrupt predecessor row is refused, never downgraded to genesis.
          # F-2: a row-only (unproven) predecessor is never trusted —
          # its receipt/outcome must exist and bind it.
          # F-3 recovery: when the latest row is this epoch's own
          # seeded-but-unlanded row (capability lost in a crashed
          # caller), the predecessor is the row before it, never the
          # unlanded row itself — reseeding this epoch (after the
          # fresh trusted read below) supersedes and rolls back the
          # orphaned evidence in checkpoint_writable?/1.
          {:ok, %{"epoch_node_id" => ^node_id} = row} ->
            if non_neg_int?(row["consumer_seq"]) do
              case Registry.predecessor_for(sub, row["consumer_seq"], node_id) do
                {:ok, previous} ->
                  cond do
                    not (non_neg_int?(previous["consumer_seq"]) and non_neg_int?(previous["stream_seq"])) ->
                      {:error, :predecessor_unreadable}

                    Ledger.enabled?() and not Registry.proven_predecessor?(previous) ->
                      {:error, :predecessor_unproven}

                    true ->
                      {:ok, previous}
                  end

                :none ->
                  {:ok, nil}

                {:error, _} ->
                  {:error, :predecessor_unreadable}
              end
            else
              {:error, :predecessor_unreadable}
            end

          {:ok, row} ->
            cond do
              not (non_neg_int?(row["consumer_seq"]) and non_neg_int?(row["stream_seq"])) -> {:error, :predecessor_unreadable}
              Ledger.enabled?() and not Registry.proven_predecessor?(row) -> {:error, :predecessor_unproven}
              true -> {:ok, row}
            end
          :none -> {:ok, nil}
          {:error, _} -> {:error, :predecessor_unreadable}
        end

      nil ->
        {:error, :evidence_not_bound_to_target}
    end
  end

  defp seed_subject_pattern(detail) do
    case seed_pattern_checked(detail) do
      {:ok, pattern} -> pattern
      _ -> nil
    end
  end

  # Fail closed on the live plane: a missing/unreadable stream must
  # not drop pattern binding (nil would be treated as "no pattern").
  defp seed_pattern_checked(detail) do
    case detail && epoch_parts(detail["epoch_node_id"]) do
      {stream, _consumer} ->
        case Registry.fetch_stream(stream) do
          {:ok, row} -> {:ok, row["subject_pattern"]}
          _ -> if Ledger.enabled?(), do: {:error, :stream_not_defined}, else: {:ok, nil}
        end

      _ ->
        if Ledger.enabled?(), do: {:error, :evidence_not_bound_to_target}, else: {:ok, nil}
    end
  end

  # Refuse before writing any outcome/receipt when this epoch
  # already has a checkpoint row (F-3: no orphaned pass evidence).
  # F-9: receipt ids are single-use — reject reuse before any write.
  # F-8: a receipt whose seed-cap slot is already taken (any node)
  # is squatted/reused — refuse before any write/store.
  defp seed_cap_absent?(receipt_id) do
    if is_nil(capability_node(receipt_id)), do: :ok, else: {:error, :receipt_id_reused}
  end

  defp receipt_id_absent?(receipt_id) do
    cond do
      match?({:ok, _}, Store.fetch_outcome(receipt_id)) -> {:error, :receipt_id_reused}
      match?({:ok, _}, Ledger.fetch_receipt(receipt_id)) -> {:error, :receipt_id_reused}
      true -> :ok
    end
  end

  # F-96: read-only preflight — never rollback inside seed preflight
  # (a concurrent LANDer's evidence could be deleted). Recovery of
  # orphaned unlanded evidence is only via the capability-gated
  # recover_orphaned_evidence/3, outside this preflight.
  defp checkpoint_writable?(node_id) do
    case Registry.fetch_checkpoint(node_id) do
      {:ok, _existing} -> {:error, :checkpoint_already_recorded}
      :none -> :ok
      {:error, _} -> {:error, :checkpoint_unreadable}
    end
  end

  defp recover_unlanded_evidence(existing, node_id) do
    receipt_id = existing["receipt_id"]

    case do_rollback_evidence(receipt_id, node_id, %{checkpoint: true, outcome: true, receipt: true}) do
      :ok ->
        _ =
          Ledger.exec(
            "DELETE FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)}"
          )

        case Registry.fetch_checkpoint(node_id) do
          {:ok, _still} -> {:error, :checkpoint_already_recorded}
          _ -> :ok
        end

      _other ->
        {:error, :checkpoint_already_recorded}
    end
  end

  @doc """
  Re-run `verify/1` from the verification's own detail (claimed /
  observed / window / binding) against the proven `previous`
  checkpoint and require the recomputation to reproduce the
  supplied verdict, checks, detail and checkpoint exactly.
  `:ok | {:error, :evidence_not_reverified}` — a caller-forged
  pass (invented or regressed sequences, flipped verdict) is
  refused here, before any evidence is minted from it (F-2).
  """
  def reverify_evidence(verification, receipt_id, previous, opts \\ [])

  # F-100: integral floats (JSON 100.0 from other writers) normalize
  # to integers before recomputation/comparison — never truncated.
  defp norm_int(v) when is_float(v) do
    t = trunc(v)
    if t == v, do: t, else: v
  end

  defp norm_int(v), do: v

  defp norm_detail(detail) do
    Enum.reduce(~w(window_start window_end claimed_stream_seq claimed_consumer_seq observed_stream_seq observed_consumer_seq gap), detail, fn k, d ->
      Map.update(d, k, nil, &norm_int/1)
    end)
  end

  def reverify_evidence(verification, receipt_id, previous, opts) when is_map(verification) do
    # F-100: compare normalized copies on both sides.
    verification =
      verification
      |> Map.update("detail", nil, fn d -> if is_map(d), do: norm_detail(d), else: d end)
      |> Map.update("gap", nil, &norm_int/1)
      |> Map.update("checkpoint", nil, fn c ->
        if is_map(c), do: c |> Map.update("stream_seq", nil, &norm_int/1) |> Map.update("consumer_seq", nil, &norm_int/1) |> Map.update("window_start", nil, &norm_int/1), else: c
      end)

    detail = verification["detail"]

    if is_map(detail) do
      recomputed =
        verify(%{
          "stream_subject" => detail["stream_subject"],
          "epoch_node_id" => detail["epoch_node_id"],
          "subscription" => detail["subscription"],
          "window_start" => detail["window_start"],
          "window_end" => detail["window_end"],
          "claimed" => %{
            "stream_seq" => detail["claimed_stream_seq"],
            "consumer_seq" => detail["claimed_consumer_seq"]
          },
          "observed" => %{
            "stream_seq" => detail["observed_stream_seq"],
            "consumer_seq" => detail["observed_consumer_seq"]
          },
          "subject_pattern" => Keyword.get(opts, :subject_pattern),
          "previous" => previous,
          "receipt_id" => receipt_id,
          "at" => verification["at"] || detail["verified_at"]
        })

      pass_int_ok =
        verification["verdict"] != "pass" or
          (is_integer(detail["observed_stream_seq"]) and is_integer(detail["observed_consumer_seq"]) and
             is_integer(detail["window_start"]) and is_integer(detail["window_end"]))

      if pass_int_ok and
           Enum.all?(~w(tool outcome verdict checks failing gap detail checkpoint at), fn key ->
             verification[key] == recomputed[key]
           end) do
        :ok
      else
        {:error, :evidence_not_reverified}
      end
    else
      {:error, :evidence_not_reverified}
    end
  end

  def reverify_evidence(_verification, _receipt_id, _previous, _opts),
    do: {:error, :evidence_not_reverified}

  # All binding/validation and insert preflight (duplicate,
  # monotonicity, non-negative) happens before any write — the
  # checkpoint row itself must follow its verifier receipt/outcome
  # (Registry.verifier_bound?/1), so any later insert failure rolls
  # the already-written rows back — no reusable pass evidence is
  # left for an epoch that never landed.
  defp seed_preflight_ok?(verification, {:ok, previous}) do
    row = verification["checkpoint"]
    detail = verification["detail"] || %{}

    cond do
      not is_nil(row) and
          not (non_neg_int?(row["stream_seq"]) and non_neg_int?(row["consumer_seq"])) ->
        {:error, :invalid_checkpoint_sequences}

      not is_nil(row) and not is_nil(previous) and
          not (non_neg_int?(previous["consumer_seq"]) and
                 row["consumer_seq"] > previous["consumer_seq"] and
                 detail["window_start"] == previous["consumer_seq"]) ->
        {:error, :checkpoint_not_monotonic}

      true ->
        :ok
    end
  end

  defp seed_preflight_ok?(_verification, _other), do: {:error, :predecessor_unreadable}
  defp evidence_binding_ok?(verification, node_id) do
    detail = verification["detail"] || %{}

    checkpoint_ok =
      case verification["checkpoint"] do
        nil -> verification["verdict"] != "pass"
        %{} = row -> row["epoch_node_id"] == node_id and non_neg_int?(row["stream_seq"]) and non_neg_int?(row["consumer_seq"])
        _ -> false
      end

    if detail["epoch_node_id"] == node_id and checkpoint_ok do
      :ok
    else
      {:error, :evidence_not_bound_to_target}
    end
  end

  @doc """
  Compensation for seeded-but-unlanded verification evidence:
  delete the checkpoint row, outcome row and receipt this
  verification wrote, so a pass that did not land cannot be reused.
  Best-effort; a no-op with the plane disabled.
  """
  @doc false
  # F-4: capabilities are returned only to the seeding caller by
  # seed_evidence/4; never retrievable by other same-process callers.
  def seed_capability(_receipt_id), do: nil

  # F-89/F-4: revoke a minted seed capability (persisted hash only)
  # without deleting the evidence it seeded — used when a BLOCK
  # intentionally retains the fail evidence. Requires the capability.
  @doc false
  # F-105: node-bound consume — the expected node is supplied by the
  # caller, never taken from a (possibly squatted) cap row.
  def consume_seed_capability(receipt_id, node_id, capability) do
    cond do
      not Ledger.enabled?() ->
        :ok

      Registry.seed_cap_valid?(receipt_id, node_id, capability) ->
        Registry.delete_seed_cap(receipt_id, node_id, capability)

      Registry.seed_cap_registered?(receipt_id, node_id) ->
        {:refused, "cannot consume seed capability for #{receipt_id} without its capability"}

      true ->
        {:error, :seed_capability_missing}
    end
  end

  def consume_seed_capability(receipt_id, capability) do
    # Legacy arity: derive expected node from the bound outcome row
    # (not the cap row); fall back to cap row only when no outcome.
    node_id =
      case Store.fetch_outcome(receipt_id) do
        {:ok, outcome} -> outcome["node_id"]
        _ -> capability_node(receipt_id)
      end

    if is_binary(node_id), do: consume_seed_capability(receipt_id, node_id, capability), else: {:error, :seed_capability_missing}
  end

  def consume_seed_capability(receipt_id), do: consume_seed_capability(receipt_id, nil)

  @doc false
  # F-6/F-4: live checkpoint binding (proven row + receipt-detail
  # re-verification vs proven predecessor + fresh trusted read) as a
  # boolean for the Driver's LAND pre-check, so a direct Driver LAND
  # cannot bypass the binding the facades enforce.
  def checkpoint_bound?(node_id, evidence_ref, opts \\ []) do
    Ledger.enabled?() and live_checkpoint_bound?(node_id, evidence_ref, opts)
  end

  # F-31: distinguish transient unreadable evidence from unbound.
  # F-68: when a fresh read is required, "no observer" is classified
  # BEFORE the bound check (which itself needs the observer), never
  # conflated with a vacuous pass. F-75: fresh_read: false is the
  # pure/status-only mode (no observer invocation) for conformance.
  def checkpoint_bound_status(node_id, evidence_ref, opts \\ []) do
    fresh? = Keyword.get(opts, :fresh_read, true) != false

    unreadable? =
      case LandGuard.outcome_id_from_ref(evidence_ref) do
        id when is_binary(id) ->
          match?({:error, _}, Registry.fetch_checkpoint(node_id)) or
            match?({:error, _}, Store.fetch_outcome(id)) or
            match?({:error, _}, Ledger.fetch_receipt(id))

        _ ->
          false
      end

    cond do
      not Ledger.enabled?() ->
        :disabled

      fresh? and not observer_configured?() ->
        if unreadable?, do: :unreadable, else: :observer_unconfigured

      checkpoint_bound?(node_id, evidence_ref, opts) ->
        :bound

      unreadable? ->
        :unreadable

      true ->
        :unbound
    end
  end

  @doc false
  # F-6: revoke the seed cap at the moment of a successful LAND,
  # whoever drove it (facade or pure land/3), so it cannot survive
  # as a post-landing rollback credential. Internal only: callers
  # invoke it solely after LAND has committed.
  def revoke_seed_capability_after_landing(node_id, evidence_ref) do
    # F-29: only revoke after a proven LAND bound to this receipt,
    # never on mere invocation (pre-land/concurrent depletions).
    if Ledger.enabled?() and Registry.landed?(node_id) do
      case LandGuard.outcome_id_from_ref(evidence_ref) do
        id when is_binary(id) ->
          # F-69: assertively delete on landedness alone — if the
          # checkpoint row was lost, gating on it would strand the
          # cap as a post-landing rollback credential.
          _ =
            Ledger.exec(
              "DELETE FROM continuum_current_seed_caps WHERE receipt_id = #{lit(id)} AND node_id = #{lit(node_id)}"
            )

          :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  # F-1: the only place a seed capability is minted — inside
  # seed_evidence/4, after its trusted-observer checks. Persist only
  # sha256(capability); a conflicting existing cap is never
  # overwritten (F-9/F-55).
  defp store_seed_cap(receipt_id, node_id, capability) do
    hash = Base.encode16(:crypto.hash(:sha256, capability), case: :lower)

    with :ok <-
           Ledger.exec(
             "INSERT INTO continuum_current_seed_caps (receipt_id, node_id, cap_hash) VALUES (" <>
               "#{lit(receipt_id)}, #{lit(node_id)}, #{lit(hash)}) " <>
               "ON CONFLICT(receipt_id) DO NOTHING"
           ) do
      case Ledger.query(
             "SELECT cap_hash FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)}"
           ) do
        {:ok, [[stored]]} -> if Registry.secure_equal?(to_string(stored), hash), do: :ok, else: {:error, :seed_cap_conflict}
        _ -> {:error, :seed_cap_conflict}
      end
    end
  end

  defp capability_node(receipt_id) do
    case Ledger.query("SELECT node_id FROM continuum_current_seed_caps WHERE receipt_id = #{lit(receipt_id)}") do
      {:ok, [[node_id]]} -> to_string(node_id)
      _ -> nil
    end
  end

  def rollback_evidence(receipt_id, node_id) do
    rollback_evidence(receipt_id, node_id, nil)
  end

  @doc """
  Compensation for seeded-but-unlanded evidence, authorized only by
  presenting the unguessable per-evidence capability minted at seed
  time (F-33). The capability is single-use: it is consumed on use.
  `rollback_evidence/2` (no capability) is always refused live.
  """
  def rollback_evidence(receipt_id, node_id, capability) do
    if Ledger.enabled?() do
      # F-55/F-4: validate only against the persisted hash; no
      # process-dictionary fallback authority.
      valid? =
        is_binary(capability) and capability != "" and
          Registry.seed_cap_valid?(receipt_id, node_id, capability)

      cond do
        not valid? ->
          {:refused, "cannot rollback evidence for #{node_id} without its per-evidence capability; evidence is append-only"}

        not not_landed?(node_id) ->
          {:refused, "cannot prove #{node_id} is not landed; evidence is append-only"}

        true ->
          # F-90: consume the capability only after the DELETEs succeed
          # (and only when the persisted-cap delete succeeds), so a
          # failed rollback keeps a public retry path.
          case do_rollback_evidence(receipt_id, node_id, %{checkpoint: true, outcome: true, receipt: true}) do
            :ok ->
              case Registry.delete_seed_cap(receipt_id, node_id, capability) do
                :ok ->
                  :ok

                {:error, _} = e ->
                  e
              end

            {:error, _} = e ->
              e

            {:refused, _} = r ->
              # Never consume the capability on a refused rollback:
              # the holder must retain a later retry path (F-90).
              r
          end
      end
    else
      :ok
    end
  end

  @doc """
  Operator recovery for a seeded-but-unlanded epoch whose capability
  was lost (caller crashed after seeding): deletes the orphaned
  evidence and its seed-cap row. Refused when the epoch is landed or
  landedness cannot be proven (`do_rollback_evidence/3` guards).
  """
  def recover_orphaned_evidence(receipt_id, node_id) do
    # F-30: knowing receipt+node must never suffice to delete evidence.
    if Ledger.enabled?() do
      {:refused, "recover_orphaned_evidence requires the per-evidence capability (use recover_orphaned_evidence/3)"}
    else
      :ok
    end
  end

  def recover_orphaned_evidence(receipt_id, node_id, capability) do
    if Ledger.enabled?() do
      if Registry.seed_cap_valid?(receipt_id, node_id, capability) do
        case Registry.fetch_checkpoint(node_id) do
          {:ok, existing} ->
            if existing["receipt_id"] == receipt_id,
              do: recover_unlanded_evidence(existing, node_id),
              else: {:refused, "checkpoint for #{node_id} is not under receipt #{receipt_id}"}

          other ->
            {:refused, "no recoverable checkpoint for #{node_id}: #{inspect(other)}"}
        end
      else
        {:refused, "cannot recover evidence for #{node_id} without its per-evidence capability"}
      end
    else
      :ok
    end
  end

  # Deletes only the targeted rows (this call's own writes), each
  # DELETE guarded in-SQL by NOT EXISTS a LAND transition so a LAND
  # committing after the not-landed check cannot lose its evidence
  # (F-13). Every exec result is checked and failures surfaced (F-14).
  defp do_rollback_evidence(receipt_id, node_id, written) do
    if not_landed?(node_id) do
      guard = " AND NOT EXISTS (SELECT 1 FROM continuum_transitions WHERE node_id = #{lit(node_id)} AND event = 'LAND')"

      # Capture the proven row before any delete so a LAND landing
      # mid-rollback can be restored (F-24). The checkpoint DELETE
      # runs LAST: predecessor/latest reads derive solely from
      # checkpoint rows, so if a LAND commits before that delete its
      # NOT EXISTS guard leaves the row intact; earlier rows going
      # first can never strand a landed epoch without its proof.
      # F-34: capture ALL THREE rows up front so a LAND racing the
      # deletes can be fully restored, not just the checkpoint.
      captured =
        if written.checkpoint do
          # F-28: only this receipt's row may be captured/restored.
          case Registry.fetch_checkpoint(node_id) do
            {:ok, %{"receipt_id" => ^receipt_id} = row} -> row
            _ -> nil
          end
        end

      captured_outcome =
        if written.outcome do
          case Store.fetch_outcome(receipt_id) do
            {:ok, row} -> row
            _ -> nil
          end
        end

      captured_receipt =
        if written.receipt do
          case Ledger.fetch_receipt(receipt_id) do
            {:ok, row} -> row
            _ -> nil
          end
        end

      deletes =
        []
        |> append_delete(written.outcome, "DELETE FROM continuum_outcomes WHERE outcome_id = #{lit(receipt_id)} AND node_id = #{lit(node_id)} AND episode_id = #{lit(node_id)}" <> guard)
        |> append_delete(written.receipt, "DELETE FROM continuum_receipts WHERE receipt_id = #{lit(receipt_id)} AND correlation_id = #{lit(node_id)} AND tool = #{lit(@tool)}" <> guard)
        |> append_delete(written.checkpoint, checkpoint_delete_sql(receipt_id, node_id, captured, guard))

      # An unlanded epoch may be rolled back even when a successor
      # was seeded against it: with the LANDED requirement in
      # Registry.proven_predecessor?/1 that successor cannot LAND on
      # this aborted anchor, and retaining the rows (and consuming
      # the cap) would make the anchor permanent. Deleting the
      # predecessor fail-closes the successor (monotonicity no longer
      # reproduces) instead of stranding cleanup forever.
      failures = deletes |> Enum.map(&Ledger.exec/1) |> Enum.reject(&(&1 == :ok))

      checkpoint_blocked? =
        written.checkpoint && not is_nil(captured) && not_landed?(node_id) &&
          case Registry.fetch_checkpoint(node_id) do
            {:ok, row} -> row["receipt_id"] == receipt_id
            _ -> false
          end

      cond do
        failures != [] -> {:error, {:rollback_failed, length(failures)}}
        checkpoint_blocked? ->
          case restore_evidence(captured_outcome, captured_receipt, captured, receipt_id, node_id, written) do
            :ok -> {:error, {:rollback_failed, :checkpoint_not_deleted}}
            {:error, _} = error -> error
          end
        not not_landed?(node_id) ->
          # F-34: restore outcome + receipt + checkpoint and surface
          # any restoration failure instead of masking it.
          case restore_evidence(captured_outcome, captured_receipt, captured, receipt_id, node_id, written) do
            :ok -> {:error, :landed_during_rollback}
            {:error, _} = error -> error
          end
        true -> :ok
      end
    else
      {:refused, "cannot prove #{node_id} is not landed (snapshot landed/unreadable or LAND transition present); evidence is append-only"}
    end
  end

  # Re-insert a captured proven row a racing LAND stranded (only
  # when it is actually missing); a direct insert, since the
  # outcome/receipt deletes may already have removed the rows
  # Registry.insert_checkpoint/1 requires for its verifier check.
  # F-60: never resurrect evidence whose predecessor/monotonicity no longer holds.
  defp restore_monotonic?(nil, _receipt), do: true

  defp restore_monotonic?(checkpoint, receipt) do
    detail =
      case receipt && Jason.decode(receipt["detail"] || "") do
        {:ok, d} -> d
        _ -> nil
      end

    with true <- non_neg_int?(checkpoint["consumer_seq"]) and non_neg_int?(checkpoint["stream_seq"]),
         {:ok, pred} <-
           (case Registry.predecessor_for(checkpoint["subscription"], checkpoint["consumer_seq"], checkpoint["epoch_node_id"]) do
              {:ok, p} -> {:ok, p}
              :none -> {:ok, nil}
              {:error, _} -> {:error, :unreadable}
            end) do
      cond do
        is_nil(pred) -> is_nil(detail) or detail["window_start"] == 0
        not (non_neg_int?(pred["consumer_seq"]) and checkpoint["consumer_seq"] > pred["consumer_seq"]) -> false
        Ledger.enabled?() and not Registry.proven_predecessor?(pred) -> false
        is_nil(detail) -> true
        true -> detail["window_start"] == pred["consumer_seq"]
      end
    else
      _ -> false
    end
  end

  defp restore_evidence(captured_outcome, captured_receipt, captured_checkpoint, receipt_id, node_id, written) do
    if written.checkpoint and not restore_monotonic?(captured_checkpoint, captured_receipt) do
      {:error, {:restore_failed, [:restore_not_monotonic]}}
    else
    outcome_result = restore_outcome(captured_outcome, written.outcome, receipt_id, node_id, captured_checkpoint)
    receipt_result = restore_receipt(captured_receipt, written.receipt, node_id, captured_checkpoint)

    # F-28: never resurrect a checkpoint without its pass outcome+receipt.
    checkpoint_result =
      if written.checkpoint and not is_nil(captured_checkpoint) and
           (outcome_result != :ok or receipt_result != :ok),
         do: {:error, :checkpoint_restore_without_pass_evidence},
         else: restore_checkpoint(captured_checkpoint, receipt_id)

    results = [outcome_result, receipt_result, checkpoint_result]

    failures = Enum.reject(results, &(&1 == :ok))
    if failures == [], do: :ok, else: {:error, {:restore_failed, failures}}
    end
  end

  # F-87: no arity-mismatched nil clause — the general clause's
  # is_nil(row) branch handles nil at every called arity (3–5).
  defp restore_outcome(row, _written, receipt_id, node_id \\ nil, captured_checkpoint \\ nil) do
    # F-47/F-56: re-validate binding/verdict/evidence before resurrecting proof.
    expected_ref =
      if captured_checkpoint,
        do: "checkpoint:#{captured_checkpoint["epoch_node_id"]}@consumer_seq=#{captured_checkpoint["consumer_seq"]}"

    valid? =
      is_map(row) and row["outcome_id"] == receipt_id and (is_nil(node_id) or row["node_id"] == node_id) and
        row["episode_id"] == row["node_id"] and row["verdict"] == "pass" and
        row["scorer_kind"] in ["verifier", "gate"] and
        (is_nil(expected_ref) or expected_ref in (row["evidence_refs"] || []))

    cond do
      is_nil(row) -> :ok
      match?({:ok, _existing}, Store.fetch_outcome(receipt_id)) -> :ok
      not valid? -> {:error, :outcome_restore_invalid}
      true ->
        case Outcome.validate(row) do
          {:ok, validated} -> Store.insert_outcome(validated)
          {:error, _} = e -> e
        end
    end
  end

  defp hole_node(row), do: row["node_id"]

  # F-87: no arity-mismatched nil clause — see restore_outcome/5.
  defp restore_receipt(row, _written, node_id, captured_checkpoint \\ nil) do
    # F-56: only resurrect a receipt bound exactly like seed requires.
    detail =
      case Jason.decode(row["detail"] || "") do
        {:ok, d} -> d
        _ -> nil
      end

    valid? =
      row["tool"] == @tool and row["outcome"] == "pass" and row["correlation_id"] == node_id and
        is_map(detail) and detail["epoch_node_id"] == node_id and
        is_integer(detail["window_start"]) and is_integer(detail["observed_stream_seq"]) and
        is_integer(detail["observed_consumer_seq"]) and is_list(detail["checks"]) and
        Enum.all?(detail["checks"], &(&1["result"] == "pass")) and
        (is_nil(captured_checkpoint) or
           (detail["observed_stream_seq"] == captured_checkpoint["stream_seq"] and
              detail["observed_consumer_seq"] == captured_checkpoint["consumer_seq"] and
              detail["window_end"] == detail["observed_consumer_seq"]))

    cond do
      is_nil(row) -> :ok
      match?({:ok, _existing}, Ledger.fetch_receipt(row["receipt_id"])) -> :ok
      not valid? -> {:error, :receipt_restore_invalid}
      true ->
        case Driver.seed_receipt(row["receipt_id"], row["tool"], row["outcome"], row["detail"], node_id) do
          {:ok, _seeded} -> :ok
          {:error, _} = error -> error
        end
    end
  end

  defp restore_checkpoint(nil, _receipt_id), do: :ok

  defp restore_checkpoint(row, receipt_id) do
    # F-47: re-validate non-negativity, subscription and receipt
    # binding before resurrecting a captured checkpoint row.
    valid? =
      is_map(row) and non_neg_int?(row["stream_seq"]) and non_neg_int?(row["consumer_seq"]) and
        row["receipt_id"] == receipt_id and
        (case epoch_parts(row["epoch_node_id"]) do
           {stream, consumer} -> row["subscription"] in ["sub-" <> consumer, "event-currents/#{stream}/sub-#{consumer}"]
           _ -> false
         end)

    case Registry.fetch_checkpoint(row["epoch_node_id"]) do
      {:ok, _existing} -> :ok
      _ ->
        if valid? do
          case Ledger.exec(
                 "INSERT INTO continuum_current_checkpoints (epoch_node_id, subscription, stream_seq, consumer_seq, checkpoint_at, receipt_id) " <>
                   "VALUES (#{lit(row["epoch_node_id"])}, #{lit(Registry.full_subscription(row["epoch_node_id"], row["subscription"]))}, #{row["stream_seq"]}, " <>
                   "#{row["consumer_seq"]}, #{lit(row["checkpoint_at"])}, #{lit(receipt_id)})"
               ) do
            :ok ->
              case Registry.fetch_checkpoint(row["epoch_node_id"]) do
                {:ok, _restored} -> :ok
                _ -> {:error, :checkpoint_restore_missing}
              end

            {:error, _} = error ->
              error
          end
        else
          {:error, :checkpoint_restore_invalid}
        end
    end
  end

  # F-6: the checkpoint DELETE itself carries a successor guard, so
  # a successor seeded after the pre-delete has_seeded_successor?
  # check still blocks the delete atomically (no TOCTOU window).
  defp checkpoint_delete_sql(receipt_id, node_id, captured, guard) when is_map(captured) do
    {stream, consumer} = epoch_parts(node_id) || {nil, nil}
    prefix = if stream, do: "event-currents/#{stream}/", else: ""
    full = captured["subscription"]
    bare = if consumer, do: "sub-#{consumer}", else: full

    _ = {stream, full, bare, prefix}
    # No successor guard: rollback of an unlanded epoch must delete
    # its checkpoint even if a successor seeded against it (that
    # successor fail-closes under the LANDED predecessor check).
    "DELETE FROM continuum_current_checkpoints WHERE epoch_node_id = #{lit(node_id)} AND receipt_id = #{lit(receipt_id)}" <> guard
  end

  defp checkpoint_delete_sql(receipt_id, node_id, _captured, guard),
    do: "DELETE FROM continuum_current_checkpoints WHERE epoch_node_id = #{lit(node_id)} AND receipt_id = #{lit(receipt_id)}" <> guard

  defp append_delete(acc, true, sql), do: acc ++ [sql]
  defp append_delete(acc, false, _sql), do: acc

  # True when a proven row with a greater consumer_seq already
  # exists for this subscription (F-4 successor guard; unreadable
  # reads fail closed).
  defp has_seeded_successor?(row) when is_map(row) do
    case Registry.checkpoints_for(row["subscription"]) do
      {:ok, rows} ->
        Enum.any?(rows, fn r ->
          r["epoch_node_id"] != row["epoch_node_id"] and is_integer(r["consumer_seq"]) and
            is_integer(row["consumer_seq"]) and r["consumer_seq"] > row["consumer_seq"]
        end)

      _ ->
        true
    end
  end

  defp has_seeded_successor?(_row), do: true

  # F-3: same canonical source as Registry.landed?/1 — fetch_snapshot_row
  # state/value (never fetch_snapshot status), fail closed when unreadable.
  defp not_landed?(node_id) do
    snapshot_ok =
      case Ledger.fetch_snapshot_row(node_id) do
        {:ok, _} -> not Registry.snapshot_landed?(node_id)
        :none -> true
        _ -> false
      end

    no_land_transition =
      case Ledger.transitions(node_id) do
        {:ok, transitions} -> not Enum.any?(transitions, &(&1["event"] == "LAND"))
        _ -> false
      end

    snapshot_ok and no_land_transition and not Registry.landed?(node_id)
  end

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"

  defp insert_checkpoint_row(nil, _capability), do: :ok
  defp insert_checkpoint_row(row, capability), do: Registry.insert_checkpoint(row, seed_capability: capability)

  # ------------------------------------------------------------------
  # The LAND guard, composed over a pure machine (the conformance
  # core — the same three layers, in the same order, that the live
  # path applies: machine guard, ledger resolution, outcome-typed
  # guard; the lookups are injected so the plane-disabled suite can
  # prove each layer)

  @doc """
  Attempt a LAND on a pure machine under all three evidence layers:

    1. machine layer — an empty ref is refused before anything else;
    2. driver layer — the ref must resolve (`:resolve_fun`, default
       `Ledger.resolve_evidence/1`): a fabricated ref is refused;
    3. currents layer (proposed K11) — `LandGuard.check/3` with the
       injected `:policy_fun` / `:outcome_fun` (defaults: the
       learning store): on an outcome-typed graph a fail outcome, a
       self-scored pass, or a bare receipt is refused. This is the
       layer that makes a consumer's self-reported checkpoint —
       however it is dressed up — unable to land its own epoch: only
       a verifier- (or gate-) scored pass satisfies it.

  Returns `{:ok, machine, record}`, or `{:refused, why, machine}`
  with the machine unchanged — a refusal is never mirrored
  (SPEC §3).
  """
  def land(machine, evidence_ref, opts \\ []) do
    node_id = machine["context"]["nodeId"]
    # Live, caller-injected lookup funs are never trusted: the plane
    # lookups are the only authority. (Plane-disabled, the injected
    # seams are the test surface and must still mutually bind — see
    # pure_checkpoint_bound?/3's explicit-seam requirement.)
    opts =
      if Ledger.enabled?() do
        Keyword.drop(opts, [:resolve_fun, :policy_fun, :outcome_fun, :checkpoint_fun, :receipt_fun, :seed_fun, :cleanup_fun, :rollback_fun])
      else
        opts
      end

    resolve_fun = Keyword.get(opts, :resolve_fun, &Ledger.resolve_evidence/1)
    at = Keyword.get(opts, :at, Continuum.iso_now())

    cond do
      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref", machine}

      currents_node?(node_id) and is_nil(epoch_parts(node_id)) ->
        {:refused, "only epoch nodes LAND in event currents (#{node_id} is not an epoch node)", machine}

      safe_resolve(resolve_fun, evidence_ref) == :unresolvable ->
        {:refused, "evidence ref does not resolve", machine}

      true ->
        case guard_check(node_id, evidence_ref, opts) do
          :ok ->
            cond do
              not outcome_bound?(node_id, evidence_ref, opts) ->
                {:refused, "evidence outcome is not bound to node #{node_id}", machine}

              not live_checkpoint_bound?(node_id, evidence_ref, opts) ->
                {:refused, "no proven checkpoint row bound to #{node_id} under this evidence ref", machine}

              true ->
                land_on_machine(machine, evidence_ref, at)
            end

          {:refused, why} ->
            {:refused, why, machine}
        end
    end
  end

  defp currents_node?(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      ["event-currents", stream, _leaf] -> Registry.valid_segment?(stream)
      _ -> false
    end
  end

  defp currents_node?(_node_id), do: false

  # F-49: a guard lookup failure (a raising policy/outcome seam) is
  # a refusal — never an exception out of the LAND path, and never
  # a silent downgrade to existence policy.
  defp guard_check(node_id, evidence_ref, opts) do
    LandGuard.check(node_id, evidence_ref, guard_opts(opts))
  rescue
    _ -> {:refused, "evidence guard could not be evaluated for node #{node_id}"}
  catch
    _, _ -> {:refused, "evidence guard could not be evaluated for node #{node_id}"}
  end

  defp land_on_machine(machine, evidence_ref, at) do
    # F-5: a raising Machine.send seam is a refusal, never a crash.
    case safe_machine_send(machine, %{"type" => "LAND", "evidenceRef" => evidence_ref, "at" => at}) do
      {:ok, landed, record} ->
        # F-6/F-78: revoke the seed cap at landing, whoever drove it.
        # The pure Machine.send/2 success IS the landing proof here:
        # it writes no snapshot/transition row, so the DB-gated
        # revoke_seed_capability_after_landing/2 (Registry.landed?/1)
        # would be a no-op and strand the cap minted by
        # seed_evidence/4. Revoke assertively on the pure proof.
        revoke_seed_cap_after_pure_landing(machine["context"]["nodeId"], evidence_ref)
        {:ok, landed, record}
      _ -> {:refused, "machine refused LAND in state #{safe_state(machine)}", machine}
    end
  rescue
    _ -> {:refused, "machine refused LAND", machine}
  catch
    _, _ -> {:refused, "machine refused LAND", machine}
  end

  # F-78: pure-landing revoke — called only after Machine.send/2 has
  # accepted the LAND, so no DB landed? proof is required (and none
  # is ever written by the pure path). Mirrors the assertive delete
  # in revoke_seed_capability_after_landing/2 (F-69).
  defp revoke_seed_cap_after_pure_landing(node_id, evidence_ref) do
    if Ledger.enabled?() do
      case LandGuard.outcome_id_from_ref(evidence_ref) do
        id when is_binary(id) ->
          _ =
            Ledger.exec(
              "DELETE FROM continuum_current_seed_caps WHERE receipt_id = #{lit(id)} AND node_id = #{lit(node_id)}"
            )

          :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  defp safe_machine_send(machine, event) do
    Machine.send(machine, event)
  rescue
    _ -> :refused
  catch
    _, _ -> :refused
  end

  defp safe_state(machine) do
    Machine.state(machine)
  rescue
    _ -> "unknown"
  catch
    _, _ -> "unknown"
  end

  # F-5: a raising seed seam is an error tuple for the caller to
  # normalise to {:refused,_,machine}, never a crash.
  defp safe_seed(:ok, seed_fun, receipt_id, verification) do
    seed_fun.(receipt_id, verification)
  rescue
    _ -> {:error, :seed_raised}
  catch
    _, _ -> {:error, :seed_raised}
  end

  defp safe_seed(other, _seed_fun, _receipt_id, _verification), do: other

  # When an outcome row backs the ref, any node-binding fields it
  # carries must name this machine's node — a verifier pass for a
  # different epoch cannot land this one. (Existence-policy refs
  # with no outcome row keep the kernel's behaviour.)
  defp outcome_bound?(node_id, evidence_ref, opts) do
    outcome_fun = Keyword.get(opts, :outcome_fun, &Store.fetch_outcome/1)
    policy_fun = Keyword.get(opts, :policy_fun, &Store.policy/1)

    # F-49: fail closed — a policy lookup failure must not downgrade
    # to existence policy; it demands a verifier/gate pass outcome.
    {outcome_typed, policy_unknown} =
      try do
        p = policy_fun.(Continuum.graph_of(node_id))
        {p == "outcome-typed", false}
      rescue
        _ -> {false, true}
      catch
        _, _ -> {false, true}
      end

    fetch = fn id ->
      try do
        outcome_fun.(id)
      rescue
        _ -> :error
      catch
        _, _ -> :error
      end
    end

    currents_epoch = not is_nil(epoch_parts(node_id))

    case LandGuard.outcome_id_from_ref(evidence_ref) do
      nil ->
        not outcome_typed and not policy_unknown and not currents_epoch

      id ->
        case fetch.(id) do
          {:ok, outcome} ->
            # F-1: a currents epoch requires an outcome bound exactly
            # to this node citing this node's checkpoint — loose or
            # existence-policy evidence never lands it, whatever the
            # graph policy lookup returned.
            # Bound to THIS node's checkpoint row: the ref must name
            # this epoch node exactly (any other node's checkpoint
            # ref, however well-formed, never lands it).
            bound_ref? =
              Enum.any?(outcome["evidence_refs"] || [], fn ref ->
                case Regex.run(~r/^checkpoint:(.*)@consumer_seq=(\d+)$/, to_string(ref)) do
                  # F-8: greedy capture must name exactly this epoch and
                  # parse as a valid currents epoch (valid segments —
                  # no '@'/'=' spoofing of the delimiter).
                  [_, ref_node, _seq] -> ref_node == node_id and not is_nil(epoch_parts(ref_node))
                  _ -> false
                end
              end)

            strict =
              outcome["node_id"] == node_id and outcome["episode_id"] == node_id and
                (is_nil(outcome["artefact_ref"]) or outcome["artefact_ref"] == "" or outcome["artefact_ref"] == node_id) and
                bound_ref?

            loose =
              Enum.all?(~w(node_id episode_id artefact_ref), fn field ->
                value = outcome[field]
                is_nil(value) or value == "" or value == node_id
              end)

            (if outcome_typed, do: strict, else: loose) and
              # F-62: an existing outcome row must be a verifier/gate pass
              # on every policy — existence policy only covers bare refs.
              outcome["verdict"] == "pass" and outcome["scorer_kind"] in ["verifier", "gate"]

          :none ->
            # A definitive "no outcome row": bare existence evidence
            # never lands a currents epoch (F-1) and never satisfies
            # an outcome-typed graph or an unknown policy.
            not outcome_typed and not policy_unknown and not currents_epoch

          _unreadable ->
            # F-37: a currents epoch never passes on an unreadable
            # outcome either (same guard as the :none branch).
            not outcome_typed and not policy_unknown and not currents_epoch
        end
    end
  end

  # F-3 (live plane only): the ref must name this node's proven
  # checkpoint row under the same receipt — an orphaned seeded pass
  # with no matching (or a mismatched) checkpoint row cannot LAND.
  # Plane-disabled pure seams keep the injected behaviour.
  defp live_checkpoint_bound?(node_id, evidence_ref, opts) do
    if Ledger.enabled?() do
      with id when is_binary(id) <- LandGuard.outcome_id_from_ref(evidence_ref),
           {:ok, row} <- Registry.fetch_checkpoint(node_id),
           true <- row["receipt_id"] == id,
           true <- non_neg_int?(row["stream_seq"]) and non_neg_int?(row["consumer_seq"]),
           {stream, consumer} <- epoch_parts(node_id),
           true <- row["subscription"] in ["sub-" <> consumer, "event-currents/#{stream}/sub-#{consumer}"],
           {:ok, outcome} <- Store.fetch_outcome(id),
           # F-1: exact-seq binding — the outcome must cite THIS
           # node's checkpoint at THIS row's consumer_seq.
           true <- ("checkpoint:#{node_id}@consumer_seq=#{row["consumer_seq"]}") in (outcome["evidence_refs"] || []) and
                     outcome["node_id"] == node_id and outcome["episode_id"] == node_id and
                     outcome["verdict"] == "pass" and outcome["scorer_kind"] in ["verifier", "gate"],
           {:ok, receipt} <- Ledger.fetch_receipt(id),
           true <- receipt["tool"] == @tool and receipt["outcome"] == "pass" and
                     receipt["correlation_id"] == node_id,
           {:ok, detail} <- Jason.decode(receipt["detail"] || ""),
           true <- detail["epoch_node_id"] == node_id and
                     detail["subscription"] in [row["subscription"], Registry.bare_subscription(row["subscription"])] and
                     detail["observed_stream_seq"] == row["stream_seq"] and
                     detail["observed_consumer_seq"] == row["consumer_seq"] and
                     is_integer(detail["window_start"]) and is_integer(detail["observed_stream_seq"]) and is_integer(detail["observed_consumer_seq"]) and detail["window_end"] == detail["observed_consumer_seq"] and
                     is_list(detail["checks"]) and Enum.all?(detail["checks"], &(&1["result"] == "pass")),
           {:ok, previous} <-
             (case Registry.predecessor_for(row["subscription"], row["consumer_seq"], node_id) do
                {:ok, p} -> {:ok, p}
                :none -> {:ok, nil}
                {:error, _} -> {:error, :predecessor_unreadable}
              end),
           true <- is_nil(previous) or Registry.proven_predecessor?(previous),
           {:ok, pattern} <- seed_pattern_checked(detail),
           :ok <-
             reverify_evidence(
               %{"tool" => receipt["tool"], "outcome" => receipt["outcome"], "verdict" => receipt["outcome"],
                 "checks" => detail["checks"],
                 "failing" => for(c <- detail["checks"] || [], c["result"] == "fail", do: c["name"]),
                 "gap" => detail["gap"], "detail" => detail, "checkpoint" => Registry.checkpoint_row(Map.put_new(row, "window_start", detail["window_start"])), "at" => detail["verified_at"]},
               id, previous, subject_pattern: pattern
             ),
           # F-1: fresh trusted-observer re-read at LAND time — frozen
           # receipt detail alone never lands a live epoch whose
           # actual consumer position has moved on.
           :ok <- if Keyword.get(opts, :fresh_read, true) == false, do: :ok, else: verify_independent_position(%{"detail" => detail}, node_id) do
        true
      else
        _ -> false
      end
    else
      pure_checkpoint_bound?(node_id, evidence_ref, opts)
    end
  end

  # Plane-disabled pure path: a currents epoch LANDs only when a
  # checkpoint row + receipt + outcome mutually bind (the injected
  # :checkpoint_fun/:receipt_fun seams, defaulting to the registry/
  # ledger lookups which fail closed when disabled). Fabricated
  # outcome-only evidence therefore cannot land an epoch; a
  # non-currents node keeps the kernel existence behaviour.
  defp pure_checkpoint_bound?(node_id, evidence_ref, opts) do
    cond do
      not currents_node?(node_id) ->
        true

      is_nil(epoch_parts(node_id)) ->
        false

      # Fabricated resolve/policy/outcome funs alone never land an
      # epoch: the checkpoint-row and receipt seams must be supplied
      # explicitly and mutually bind below.
      not (Keyword.has_key?(opts, :checkpoint_fun) and Keyword.has_key?(opts, :receipt_fun)) ->
        false

      true ->
        checkpoint_fun = Keyword.get(opts, :checkpoint_fun, &Registry.fetch_checkpoint/1)
        receipt_fun = Keyword.get(opts, :receipt_fun, &Ledger.fetch_receipt/1)
        outcome_fun = Keyword.get(opts, :outcome_fun, &Store.fetch_outcome/1)

        with id when is_binary(id) <- LandGuard.outcome_id_from_ref(evidence_ref),
             {:ok, row} <- safe_lookup(checkpoint_fun, node_id),
             true <-
               is_map(row) and row["receipt_id"] == id and row["epoch_node_id"] == node_id and
                 non_neg_int?(row["stream_seq"]) and non_neg_int?(row["consumer_seq"]),
             {stream, consumer} <- epoch_parts(node_id),
             true <- row["subscription"] in ["sub-" <> consumer, "event-currents/#{stream}/sub-#{consumer}"],
             {:ok, receipt} <- safe_lookup(receipt_fun, id),
             {:ok, detail} <- receipt_detail(receipt),
             true <-
               receipt["tool"] == @tool and receipt["outcome"] == "pass" and
                 receipt["correlation_id"] == node_id and detail["epoch_node_id"] == node_id and
                 detail["observed_stream_seq"] == row["stream_seq"] and
                 detail["observed_consumer_seq"] == row["consumer_seq"] and
                 is_integer(detail["window_start"]) and detail["window_start"] >= 0 and
                 detail["window_end"] == detail["observed_consumer_seq"] and
                 is_list(detail["checks"]) and Enum.all?(detail["checks"], &(&1["result"] == "pass")),
             {:ok, outcome} <- safe_lookup(outcome_fun, id),
             true <-
               ("checkpoint:#{node_id}@consumer_seq=#{row["consumer_seq"]}") in
                 (outcome["evidence_refs"] || []) do
          true
        else
          _ -> false
        end
    end
  end

  defp receipt_detail(receipt) when is_map(receipt) do
    case receipt["detail"] do
      %{} = detail -> {:ok, detail}
      binary when is_binary(binary) -> Jason.decode(binary)
      _ -> :error
    end
  end

  defp receipt_detail(_receipt), do: :error

  defp safe_resolve(fun, ref) do
    fun.(ref)
  rescue
    _ -> :unresolvable
  catch
    _, _ -> :unresolvable
  end

  defp safe_lookup(fun, arg) do
    fun.(arg)
  rescue
    _ -> {:error, :lookup_failed}
  catch
    _, _ -> {:error, :lookup_failed}
  end

  defp guard_opts(opts) do
    []
    |> maybe_put(:policy_fun, Keyword.get(opts, :policy_fun))
    |> maybe_put(:outcome_fun, Keyword.get(opts, :outcome_fun))
  end

  defp maybe_put(keywords, _key, nil), do: keywords
  defp maybe_put(keywords, key, fun), do: Keyword.put(keywords, key, fun)

  # ------------------------------------------------------------------
  # Verify + land (or block), over a pure machine

  @doc """
  Verify an epoch's checkpoint and drive its machine accordingly:

    * **pass** — the evidence is seeded (`:seed_fun`, default
      `seed_evidence/3`) and the epoch LANDs under the three-layer
      guard (`land/3`, same opts): `{:ok, machine, %{record,
      evidence_ref, verification}}`;
    * **fail** — the evidence is seeded (a fail is evidence too) and
      the epoch is `BLOCK`ed with the failing checks as the reason —
      held with its origin recorded, never a failed state:
      `{:blocked, machine, %{record, evidence_ref, verification}}`.
      A non-zero delivery gap lands here, never in `landed`;
    * a guard refusal on the pass path, or a machine refusal of the
      BLOCK, is `{:refused, why, machine}` with nothing landed.

  The machine must be the epoch node's machine in `active` state
  (LAND and BLOCK both leave from `active`/`gated`).
  """
  def verify_and_land(machine, input, opts \\ []) do
    node_id = machine["context"]["nodeId"]

    case bind_input_to_node(node_id, input) do
      {:refused, why} ->
        {:refused, why, machine}

      {:ok, input} ->
        # F-8: live receipt ids are always freshly generated, never
        # caller-controllable (squattable seed-cap slot).
        receipt_id = if Ledger.enabled?(), do: receipt_id(), else: Keyword.get(opts, :receipt_id, receipt_id())
        verification = verify(Map.put(input, "receipt_id", receipt_id))
        ref = evidence_ref(receipt_id)
        # Forward opts (incl. :observe_fun, and its aliases) so the
        # default seeding path can satisfy seed_evidence/4 live (F-26).
        # F-79: live, a caller-injected :seed_fun must never write (or
        # skip writing) verifier evidence — drop it and always seed
        # through seed_evidence/4's trusted checks.
        opts =
          if Ledger.enabled?(),
            do: Keyword.drop(opts, [:seed_fun, :cleanup_fun, :rollback_fun]),
            else: opts

        seed_fun =
          Keyword.get(opts, :seed_fun, fn id, v ->
            observe_fun =
              Keyword.get(opts, :observe_fun) || Keyword.get(opts, :observed_fun) ||
                Keyword.get(opts, :observer_fun) || Keyword.get(opts, :position_fun)

            # F-42: only forward a real observer fun, never nil.
            seed_opts = if is_function(observe_fun), do: Keyword.put(opts, :observe_fun, observe_fun), else: Keyword.delete(opts, :observe_fun)
            seed_evidence(id, v, node_id, seed_opts)
          end)
        injected_seed = Keyword.has_key?(opts, :seed_fun)

        cleanup = fn cap ->
          cleanup_seeded(opts, injected_seed, receipt_id, verification, node_id, cap)
        end

        event =
          if verification["verdict"] == "pass" do
            %{"type" => "LAND", "evidenceRef" => ref, "at" => verification["at"]}
          else
            %{"type" => "BLOCK", "reason" => block_reason(verification), "at" => verification["at"]}
          end

        # Preflight the pure machine before seeding anything: a
        # machine refusal leaves no reusable evidence behind.
        case safe_machine_send(machine, event) do
          :refused ->
            {:refused,
             "machine refused #{event["type"]} in state #{safe_state(machine)} (preflight; nothing seeded)",
             machine}

          {:ok, _simulated, _record} ->
            # F-54: live, an injected seed_fun still requires the independent read.
            live_independence =
              if injected_seed and Ledger.enabled?() do
                independent_position_ok?(verification, node_id, opts)
              else
                :ok
              end

            seeded =
              case safe_seed(live_independence, seed_fun, receipt_id, verification) do
                :ok -> {:ok, nil}
                {:ok, cap} -> {:ok, cap}
                other -> other
              end

            case seeded do
              {:ok, seed_cap} ->
                if verification["verdict"] == "pass" do
                  # F-89: land at the verification timestamp, as preflighted.
                  case land(machine, ref, Keyword.put(opts, :at, verification["at"])) do
                    {:ok, landed, record} ->
                      # F-52/F-78: land/3 revokes the seed cap on the
                      # pure landing proof (land_on_machine/3), and the
                      # held cap is consumed here as on the BLOCK path
                      # so no capability minted by seed_evidence/4 is
                      # discarded stranded. A missing cap means land/3
                      # already revoked it — the goal state, not an
                      # error. Landed — never roll back landed evidence.
                      base = %{"record" => record, "evidence_ref" => ref, "verification" => verification}

                      case consume_seed_capability(receipt_id, node_id, seed_cap) do
                        :ok -> {:ok, landed, base}
                        {:error, :seed_capability_missing} -> {:ok, landed, base}
                        consume_error -> {:ok, landed, Map.put(base, "seed_capability_error", inspect(consume_error))}
                      end

                    {:refused, why, unchanged} ->
                      # F-87/F-6: normalised to {:refused,_,_} contract.
                      case cleanup.(seed_cap) do
                        :ok -> {:refused, why, unchanged}
                        {:error, reason} -> {:refused, inspect(reason), unchanged}
                        {:refused, cleanup_why} -> {:refused, cleanup_why, unchanged}
                        _other -> {:refused, why, unchanged}
                      end
                  end
                else
                  case safe_machine_send(machine, event) do
                    {:ok, held, record} ->
                      # F-89: a BLOCK retains its fail evidence, so the
                      # seed capability must not survive to delete it.
                      case consume_seed_capability(receipt_id, node_id, seed_cap) do
                        :ok ->
                          {:blocked, held, %{"record" => record, "evidence_ref" => ref, "verification" => verification}}

                        consume_error ->
                          {:blocked, held,
                           %{
                             "record" => record,
                             "evidence_ref" => ref,
                             "verification" => verification,
                             "seed_capability_error" => inspect(consume_error)
                           }}
                      end

                    :refused ->
                      case cleanup.(seed_cap) do
                        :ok -> {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
                        {:error, reason} -> {:refused, inspect(reason), machine}
                        {:refused, cleanup_why} -> {:refused, cleanup_why, machine}
                        _other -> {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
                      end
                  end
                end

              {:error, reason} ->
                {:refused, inspect(redact_capability(reason)), machine}

              {:refused, why} ->
                {:refused, why, machine}

              other ->
                {:refused, inspect(redact_capability(other)), machine}
            end
        end
    end
  end

  # The input must name this machine's node: epoch_node_id is the
  # machine node, subscription is that epoch's sub-<consumer>, and
  # the stream subject belongs to that stream. Missing fields are
  # derived from the node; mismatched fields are refused.
  defp bind_input_to_node(node_id, input) do
    cond do
      input["epoch_node_id"] not in [nil, node_id] ->
        {:refused,
         "checkpoint epoch_node_id #{inspect(input["epoch_node_id"])} is not bound to node #{node_id}"}

      true ->
        case epoch_parts(node_id) do
          nil ->
            {:ok, Map.put(input, "epoch_node_id", node_id)}

          {stream, consumer} ->
            subscription = "event-currents/#{stream}/sub-#{consumer}"
            subject = input["stream_subject"]

            cond do
              input["subscription"] not in [nil, subscription, "sub-" <> consumer] ->
                {:refused,
                 "checkpoint subscription #{inspect(input["subscription"])} is not bound to node #{node_id} (expected #{subscription})"}

              is_nil(subject) ->
                {:refused, "checkpoint stream_subject is required for node #{node_id}"}

              not (is_binary(subject) and (subject == stream or String.starts_with?(subject, stream <> ".")) and Enum.all?(String.split(subject, "."), &(&1 != ""))) ->
                {:refused, "checkpoint stream_subject #{inspect(subject)} is not bound to stream #{stream} of node #{node_id}"}

              true ->
                {:ok,
                 input
                 |> Map.put("epoch_node_id", node_id)
                 |> Map.put("subscription", subscription)
                 |> Map.put("stream_subject", subject)}
            end
        end
    end
  end

  defp cleanup_seeded(opts, injected_seed, receipt_id, verification, node_id, cap) do
    fun = Keyword.get(opts, :cleanup_fun) || Keyword.get(opts, :rollback_fun)

    try do
      cond do
        is_function(fun, 2) -> fun.(receipt_id, verification)
        is_function(fun, 1) -> fun.(receipt_id)
        not injected_seed -> rollback_evidence(receipt_id, node_id, cap)
        # F-79/F-89: an injected seed that returned a real capability
        # still rolls back — never a no-op leaving orphaned evidence.
        is_binary(cap) and cap != "" -> rollback_evidence(receipt_id, node_id, cap)
        true -> :ok
      end
    rescue
      _ -> {:error, :cleanup_raised}
    catch
      _, _ -> {:error, :cleanup_raised}
    end
  end
end
