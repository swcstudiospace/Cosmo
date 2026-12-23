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
  def monotonicity_check(nil, _window_start, _consumer_seq), do: :ok

  def monotonicity_check(previous, window_start, consumer_seq) do
    prev_seq = previous["consumer_seq"]

    cond do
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
    |> Enum.all?(fn [a, b] -> is_integer(a) and is_integer(b) and b > a end)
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
  def verify(input) do
    at = input["at"] || Continuum.iso_now()
    claimed = input["claimed"] || %{}
    observed = input["observed"] || %{}
    window_start = input["window_start"]
    window_end = input["window_end"]
    gap = if is_integer(window_end) and is_integer(observed["consumer_seq"]), do: window_end - observed["consumer_seq"]

    mono =
      case monotonicity_check(input["previous"], window_start, observed["consumer_seq"]) do
        :ok -> "pass"
        {:refused, _why} -> "fail"
      end

    checks = [
      %{
        "name" => "window-bounds",
        "result" =>
          if(is_integer(window_start) and is_integer(window_end) and window_end >= window_start,
            do: "pass",
            else: "fail"
          )
      },
      %{
        "name" => "integer-sequences",
        "result" =>
          if(is_integer(claimed["stream_seq"]) and is_integer(claimed["consumer_seq"]) and
               is_integer(observed["stream_seq"]) and is_integer(observed["consumer_seq"]),
             do: "pass",
             else: "fail"
           )
      },
      %{
        "name" => "claimed-matches-observed",
        "result" => if(claimed == observed and observed != %{}, do: "pass", else: "fail")
      },
      %{"name" => "window-complete", "result" => if(gap == 0, do: "pass", else: "fail")},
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
          "receipt_id" => input["receipt_id"]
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

  @doc "The BLOCK reason a failed verification carries: the failing checks, named."
  def block_reason(verification) do
    "checkpoint verification failed: " <> Enum.join(verification["failing"], ", ")
  end

  @doc "A fresh verification receipt/outcome id (`currents-ckpt-<ms>-<hex6>`)."
  def receipt_id do
    "currents-ckpt-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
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
  verifier, never the consumer. With the plane disabled this is a
  no-op `:ok` (the unit suite's posture, as in
  `OmegaHost.Learning.record_outcome/1`); live, any write failure is
  an error, never a silent pass.
  """
  def seed_evidence(receipt_id, verification, node_id) do
    if Ledger.enabled?() do
      with {:ok, validated} <- Outcome.validate(outcome_attrs(verification, receipt_id, node_id)),
           :ok <- Store.ensure_tables(),
           :ok <- Registry.ensure_tables(),
           {:ok, _seeded} <-
             Driver.seed_receipt(receipt_id, @tool, verification["outcome"], Jason.encode!(verification["detail"]), node_id),
           :ok <- Store.insert_outcome(validated),
           :ok <- insert_checkpoint_row(verification["checkpoint"]) do
        :ok
      else
        {:error, reasons} when is_list(reasons) -> {:error, reasons}
        {:error, _} = error -> error
      end
    else
      :ok
    end
  end

  defp insert_checkpoint_row(nil), do: :ok
  defp insert_checkpoint_row(row), do: Registry.insert_checkpoint(row)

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
    resolve_fun = Keyword.get(opts, :resolve_fun, &Ledger.resolve_evidence/1)
    at = Keyword.get(opts, :at, Continuum.iso_now())

    cond do
      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref", machine}

      resolve_fun.(evidence_ref) == :unresolvable ->
        {:refused, "evidence ref does not resolve", machine}

      true ->
        case LandGuard.check(node_id, evidence_ref, guard_opts(opts)) do
          :ok ->
            case Machine.send(machine, %{"type" => "LAND", "evidenceRef" => evidence_ref, "at" => at}) do
              {:ok, landed, record} -> {:ok, landed, record}
              :refused -> {:refused, "machine refused LAND in state #{Machine.state(machine)}", machine}
            end

          {:refused, why} ->
            {:refused, why, machine}
        end
    end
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
    receipt_id = Keyword.get(opts, :receipt_id, receipt_id())
    verification = verify(Map.put(input, "receipt_id", receipt_id))
    ref = evidence_ref(receipt_id)
    seed_fun = Keyword.get(opts, :seed_fun, fn id, v -> seed_evidence(id, v, node_id) end)

    case seed_fun.(receipt_id, verification) do
      :ok ->
        if verification["verdict"] == "pass" do
          case land(machine, ref, opts) do
            {:ok, landed, record} ->
              {:ok, landed, %{"record" => record, "evidence_ref" => ref, "verification" => verification}}

            {:refused, why, unchanged} ->
              {:refused, why, unchanged}
          end
        else
          block = %{"type" => "BLOCK", "reason" => block_reason(verification), "at" => verification["at"]}

          case Machine.send(machine, block) do
            {:ok, held, record} ->
              {:blocked, held, %{"record" => record, "evidence_ref" => ref, "verification" => verification}}

            :refused ->
              {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
          end
        end

      {:error, reason} ->
        {:error, reason, machine}
    end
  end
end
