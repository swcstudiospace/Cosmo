defmodule OmegaHost.DataMesh.Certifier do
  @moduledoc """
  The Data Mesh certifier (W1 design §4): the checker that decides
  whether a `release` node may LAND, and writes the evidence that
  proves it.

  The certifier is a **pure core with the plane-writing seam
  injected**, in the design's shape: `certify/1` evaluates a release
  candidate — schema artefact hash, contract version, per-check
  results over supplied measurements — with no ledger, no flow, no
  process. It is therefore fully testable in the plane-disabled test
  env (census §7.3), and the same verdict drives both the pure
  machine-level path (`certify_and_land/3`) and the live driver path
  (`OmegaHost.DataMesh.certify_and_land/3`).

  Evidence discipline (design §4):

    * the evidence is written **by the checker, not the publisher**:
      a receipt with `tool: "data-mesh.certify"` and
      `outcome: "pass" | "fail"`, whose detail cites, per dataset
      version, the schema artefact path + `sha256:…`, the contract
      id + version, per-check results (name, measured value,
      threshold), the row count and data hash where computed, and
      the checker's run timestamp;
    * the receipt's id is also a `continuum_outcomes` row id (the
      Learning §1.3 convention) with `scorer_kind = "verifier"` —
      the certifier is a deterministic checker, never the publisher
      scoring itself — so a mesh LAND under the outcome-typed
      policy (proposed K11) is satisfied by a pass and refused by a
      fail or by any self-scored evidence;
    * `ledger://receipts/<id>` remains the sole LAND-resolving ref
      form; `sha256:…` and other schemes appear **inside** the
      detail only.

  A failed certification is not a state and not a failed node: the
  release is `BLOCK`ed (held, origin recorded) with the failing
  checks as the reason — see `certify_and_land/3`.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Driver, Ledger, Machine}
  alias OmegaHost.Learning.{LandGuard, Outcome, Store}

  @tool "data-mesh.certify"
  @scorer_kind "verifier"
  @scorer_id "data-mesh.certifier"

  def tool, do: @tool
  def scorer_kind, do: @scorer_kind
  def scorer_id, do: @scorer_id

  # ------------------------------------------------------------------
  # Pure core: hashing + check evaluation + the certification record

  @doc "The `sha256:<hex>` of an artefact's content — the only hash form the mesh cites."
  def schema_hash(content) when is_binary(content) do
    "sha256:" <> Base.encode16(:crypto.hash(:sha256, content), case: :lower)
  end

  @doc """
  Evaluate one contract check against the supplied measurements.
  A check is `%{"name", "metric", "op", "threshold"}` with
  `op ∈ {">=", "<=", ">", "<", "=="}`; the result cites the measured
  value and the threshold. A missing measurement is a failed check
  (measured `nil`) — an unmeasured release never certifies.
  """
  def evaluate_check(check, measurements) do
    measured = Map.get(measurements, check["metric"])
    threshold = check["threshold"]

    result =
      if is_number(measured) and is_number(threshold) and
           compare(check["op"], measured, threshold) do
        "pass"
      else
        "fail"
      end

    %{
      "name" => check["name"],
      "metric" => check["metric"],
      "op" => check["op"],
      "threshold" => threshold,
      "measured" => measured,
      "result" => result
    }
  end

  defp compare(">=", measured, threshold), do: measured >= threshold
  defp compare("<=", measured, threshold), do: measured <= threshold
  defp compare(">", measured, threshold), do: measured > threshold
  defp compare("<", measured, threshold), do: measured < threshold
  defp compare("==", measured, threshold), do: measured == threshold
  defp compare(_other, _measured, _threshold), do: false

  @doc """
  Certify a release candidate. Pure: no plane, no process.

  Input (string keys):

    * `"schema_path"`, `"schema_content"` — the schema artefact;
      its sha256 is computed here, never taken on trust;
    * `"contract"` — `%{"contract_id", "version", "checks" => [...]}`;
    * `"measurements"` — `%{metric => number}` the checker measured;
    * `"row_count"`, `"data_content"` / `"data_hash"` — cited in the
      detail where supplied;
    * `"at"` — the checker's run timestamp (defaults to now).

  Returns the certification: the verdict (`"pass"` only when the
  schema artefact is present *and* every contract check passes),
  the per-check results, the failing check names, and the `detail`
  map the evidence receipt carries.
  """
  def certify(input) do
    at = input["at"] || Continuum.iso_now()
    contract = input["contract"] || %{}
    measurements = input["measurements"] || %{}

    schema_check =
      case input["schema_content"] do
        content when is_binary(content) and content != "" ->
          %{
            "name" => "schema-hash",
            "metric" => "schema_sha256",
            "op" => "present",
            "threshold" => nil,
            "measured" => schema_hash(content),
            "result" => "pass"
          }

        _ ->
          %{
            "name" => "schema-hash",
            "metric" => "schema_sha256",
            "op" => "present",
            "threshold" => nil,
            "measured" => nil,
            "result" => "fail"
          }
      end

    # Fail closed: no contract (or no checks in it) means no quality
    # was evaluated, so it can never certify — like a missing schema
    # or a missing measurement.
    contract_checks =
      case contract["checks"] do
        checks when is_list(checks) and checks != [] ->
          Enum.map(checks, &evaluate_check(&1, measurements))

        _ ->
          [
            %{
              "name" => "contract-checks",
              "metric" => nil,
              "op" => "present",
              "threshold" => nil,
              "measured" => nil,
              "result" => "fail"
            }
          ]
      end

    checks = [schema_check] ++ contract_checks
    failing = for c <- checks, c["result"] == "fail", do: c["name"]
    verdict = if failing == [], do: "pass", else: "fail"

    detail = %{
      "schema" => input["schema_path"],
      "schema_sha256" => schema_check["measured"],
      "contract_id" => contract["contract_id"],
      "contract_version" => contract["version"],
      "checks" => checks,
      "row_count" => input["row_count"],
      "data_hash" => input["data_hash"] || hash_or_nil(input["data_content"]),
      "certified_at" => at
    }

    %{
      "tool" => @tool,
      "outcome" => verdict,
      "verdict" => verdict,
      "checks" => checks,
      "failing" => failing,
      "detail" => detail,
      "at" => at
    }
  end

  defp hash_or_nil(content) when is_binary(content), do: schema_hash(content)
  defp hash_or_nil(_), do: nil

  @doc "The BLOCK reason a failed certification carries: the failing checks, named."
  def block_reason(cert) do
    "quality checks failed: " <> Enum.join(cert["failing"], ", ")
  end

  @doc "A fresh certification receipt/outcome id (`mesh-cert-<ms>-<hex6>`)."
  def receipt_id do
    "mesh-cert-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end

  @doc "The evidence ref a certification receipt resolves under."
  def evidence_ref(receipt_id), do: "ledger://receipts/" <> receipt_id

  @doc """
  The outcome-contract attrs for a certification (Learning §1.3
  shape): the outcome's id **is** the receipt id, the scorer is the
  certifier as `verifier`, and the cited evidence is the schema
  hash (or the contract ref when no schema was presented).
  """
  def outcome_attrs(cert, outcome_id, node_id) do
    detail = cert["detail"]

    evidence =
      case detail["schema_sha256"] do
        hash when is_binary(hash) -> [hash]
        _ -> ["contract:#{detail["contract_id"]}@v#{detail["contract_version"]}"]
      end

    %{
      "outcome_id" => outcome_id,
      "episode_id" => node_id,
      "node_id" => node_id,
      "artefact_ref" => node_id,
      "scorer_kind" => @scorer_kind,
      "scorer_id" => @scorer_id,
      "verdict" => cert["verdict"],
      "evidence_refs" => evidence,
      "scored_at" => cert["at"],
      "supersedes" => nil
    }
  end

  # ------------------------------------------------------------------
  # The plane-writing seam (production writer)

  @doc """
  Write a certification's evidence to the plane: the
  `continuum_receipts` receipt (`tool: "data-mesh.certify"`) and the
  `continuum_outcomes` row whose id is the receipt id. Written by
  the checker, never the publisher. With the plane disabled this is
  a no-op `:ok` (the unit suite's posture, as in
  `OmegaHost.Learning.record_outcome/1`); live, any write failure is
  an error, never a silent pass.
  """
  def seed_evidence(receipt_id, cert, node_id) do
    if Ledger.enabled?() do
      with {:ok, validated} <- Outcome.validate(outcome_attrs(cert, receipt_id, node_id)),
           :ok <- Store.ensure_tables(),
           {:ok, _seeded} <-
             Driver.seed_receipt(receipt_id, @tool, cert["outcome"], Jason.encode!(cert["detail"]), node_id),
           :ok <- Store.insert_outcome(validated) do
        :ok
      else
        {:error, reasons} when is_list(reasons) -> {:error, reasons}
        {:error, _} = error -> error
      end
    else
      :ok
    end
  end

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
    3. mesh layer (proposed K11) — `LandGuard.check/3` with the
       injected `:policy_fun` / `:outcome_fun` (defaults: the
       learning store): on an outcome-typed graph a fail outcome, a
       self-scored pass, or a bare receipt is refused.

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
  # Certify + land (or block), over a pure machine

  @doc """
  Certify a release candidate and drive its machine accordingly:

    * **pass** — the evidence is seeded (`:seed_fun`, default
      `seed_evidence/3`) and the release LANDs under the three-layer
      guard (`land/3`, same opts): `{:ok, machine, %{record,
      evidence_ref, certification}}`;
    * **fail** — the evidence is seeded (a fail is evidence too) and
      the release is `BLOCK`ed with the failing checks as the
      reason — held with its origin recorded, never a failed state:
      `{:blocked, machine, %{record, evidence_ref, certification}}`;
    * a guard refusal on the pass path, or a machine refusal of the
      BLOCK, is `{:refused, why, machine}` with nothing landed.

  The machine must be the release node's machine in `active` state
  (LAND and BLOCK both leave from `active`/`gated`).
  """
  def certify_and_land(machine, input, opts \\ []) do
    node_id = machine["context"]["nodeId"]
    cert = certify(input)
    receipt_id = Keyword.get(opts, :receipt_id, receipt_id())
    ref = evidence_ref(receipt_id)
    seed_fun = Keyword.get(opts, :seed_fun, fn id, c -> seed_evidence(id, c, node_id) end)

    case seed_fun.(receipt_id, cert) do
      :ok ->
        if cert["verdict"] == "pass" do
          case land(machine, ref, opts) do
            {:ok, landed, record} ->
              {:ok, landed, %{"record" => record, "evidence_ref" => ref, "certification" => cert}}

            {:refused, why, unchanged} ->
              {:refused, why, unchanged}
          end
        else
          block = %{"type" => "BLOCK", "reason" => block_reason(cert), "at" => cert["at"]}

          case Machine.send(machine, block) do
            {:ok, held, record} ->
              {:blocked, held, %{"record" => record, "evidence_ref" => ref, "certification" => cert}}

            :refused ->
              {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
          end
        end

      {:error, reason} ->
        {:error, reason, machine}
    end
  end
end
