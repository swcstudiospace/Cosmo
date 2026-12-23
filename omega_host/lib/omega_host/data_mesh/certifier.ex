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
  def certify(input, opts \\ []) do
    at = input["at"] || Continuum.iso_now()
    contract = input["contract"] || %{}
    contract_id = contract["contract_id"] || input["contract_id"]
    contract_version = contract["version"] || input["contract_version"]
    contract_content = input["contract_content"] || contract["contract_content"]
    contract_sha256 = hash_or_nil(contract_content)
    contract_path = input["contract_path"] || contract["contract_path"]

    # Bind the candidate to its target release node: product and
    # dataset are taken from the node id (supplied by the facade /
    # machine path via opts[:node_id]) when the input does not name
    # them, and the registered row must match them (F-2/F-4).
    node_id = opts[:node_id] || input["node_id"]
    {node_product, node_dataset} = node_product_dataset(node_id)
    expected_product = input["product_id"] || contract["product_id"] || node_product
    expected_dataset = input["dataset"] || contract["dataset"] || node_dataset

    # When contract content is presented, checks come only from that
    # content: an unparsable / check-less body never falls back to
    # publisher-supplied checks (F-3).
    parsed_checks = parsed_contract_checks(contract_content)

    checks_source =
      if is_binary(contract_content) and contract_content != "" do
        parsed_checks
      else
        contract["checks"]
      end

    checks_present = is_list(checks_source) and checks_source != []

    # Measurements are never taken verbatim from the caller: they are
    # derived by the trusted measurer seam (:measurement_fun, applied
    # to data_content) and an absent/failing measurer yields no
    # measurements, so every contract check fails (F-2).
    {measurements, measurements_trusted} =
      derive_measurements(opts[:measurement_fun], input["data_content"], checks_source)

    # The contract is loaded from the registry (seam :contract_fun,
    # default Registry.fetch_contract_version/4) and its content hash
    # must match the registered row for this product/dataset/version.
    registered_raw =
      if is_binary(contract_id) and is_binary(contract_content) and contract_content != "" do
        verify_registered_contract(
          opts,
          contract_id,
          contract_version,
          contract_sha256,
          expected_product,
          expected_dataset,
          contract_path
        )
      else
        false
      end

    registered = registered_raw and checks_present

    registered_check = %{
      "name" => "contract-registered",
      "metric" => "contract_sha256",
      "op" => "registered",
      "threshold" => nil,
      "measured" => contract_sha256,
      "result" => if(registered, do: "pass", else: "fail")
    }

    expected_schema = opts[:expected_schema_hash] || input["expected_schema_hash"] || input["expected_schema_sha256"]
    expected_data = opts[:expected_data_hash] || input["expected_data_hash"] || input["expected_data_sha256"]
    data_hash = hash_or_nil(input["data_content"])

    schema_check =
      case input["schema_content"] do
        content when is_binary(content) and content != "" ->
          measured = schema_hash(content)
          ok = (is_binary(input["schema_path"]) and input["schema_path"] != "") and (is_nil(expected_schema) or normalize_hash(expected_schema) == measured)
          %{"name" => "schema-hash", "metric" => "schema_sha256", "op" => "present", "threshold" => nil, "measured" => measured, "result" => if(ok, do: "pass", else: "fail")}

        _ ->
          %{"name" => "schema-hash", "metric" => "schema_sha256", "op" => "present", "threshold" => nil, "measured" => nil, "result" => "fail"}
      end

    # Data must be present and hashed here; a supplied data_hash is
    # only a claim to check against the computed hash, never a substitute.
    data_ok =
      is_binary(input["data_content"]) and input["data_content"] != "" and is_binary(data_hash) and
        (is_nil(input["data_hash"]) or normalize_hash(input["data_hash"]) == data_hash) and
        (is_nil(expected_data) or normalize_hash(expected_data) == data_hash)

    data_check = %{"name" => "data-hash", "metric" => "data_sha256", "op" => "present", "threshold" => nil, "measured" => data_hash, "result" => if(data_ok, do: "pass", else: "fail")}

    contract_checks =
      case checks_source do
        checks when is_list(checks) and checks != [] ->
          Enum.map(checks, &evaluate_check(&1, measurements))

        _ ->
          [%{"name" => "contract-checks", "metric" => nil, "op" => "present", "threshold" => nil, "measured" => nil, "result" => "fail"}]
      end

    checks = [schema_check, data_check, registered_check] ++ contract_checks
    failing = for c <- checks, c["result"] == "fail", do: c["name"]
    verdict = if failing == [], do: "pass", else: "fail"

    detail = %{
      "schema" => input["schema_path"],
      "schema_sha256" => schema_check["measured"],
      "contract_id" => contract_id,
      "contract_version" => contract_version,
      "contract_sha256" => contract_sha256,
      "contract_ref" => contract_ref(contract_path, contract_sha256),
      "contract_verified" => registered,
      "node_id" => node_id,
      "product_id" => expected_product,
      "dataset" => expected_dataset,
      "measurements_trusted" => measurements_trusted,
      "checks" => checks,
      "row_count" => input["row_count"],
      "data_hash" => data_hash,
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

  defp hash_or_nil(content) when is_binary(content) and content != "", do: schema_hash(content)
  defp hash_or_nil(_), do: nil

  defp normalize_hash(h) when is_binary(h), do: if String.starts_with?(h, "sha256:"), do: h, else: "sha256:" <> h
  defp normalize_hash(_), do: nil

  defp contract_ref(path, sha) when is_binary(path) and is_binary(sha), do: path <> " " <> sha
  defp contract_ref(_path, sha) when is_binary(sha), do: sha
  defp contract_ref(_, _), do: nil

  defp parsed_contract_checks(content) when is_binary(content) do
    case Jason.decode(content) do
      {:ok, %{"checks" => checks}} when is_list(checks) -> checks
      _ -> nil
    end
  end

  defp parsed_contract_checks(_), do: nil

  alias OmegaHost.DataMesh.Registry

  defp node_product_dataset(node_id) when is_binary(node_id) do
    case Regex.run(~r{\Adata-mesh/([^/]+)/release-(.+)-v[1-9][0-9]*\z}, node_id) do
      [_, product, dataset] -> {product, dataset}
      _ -> {nil, nil}
    end
  end

  defp node_product_dataset(_), do: {nil, nil}

  defp derive_measurements(nil, _data, _checks), do: {%{}, false}

  defp derive_measurements(fun, data, checks) when is_function(fun) do
    result =
      case :erlang.fun_info(fun, :arity) do
        {:arity, 1} -> fun.(data)
        {:arity, 2} -> fun.(data, checks)
        _ -> :unsupported
      end

    case result do
      {:ok, m} when is_map(m) -> {stringify_meas(m), true}
      m when is_map(m) -> {stringify_meas(m), true}
      _ -> {%{}, false}
    end
  rescue
    _ -> {%{}, false}
  end

  defp derive_measurements(_, _data, _checks), do: {%{}, false}

  defp stringify_meas(m), do: Map.new(m, fn {k, v} -> {to_string(k), v} end)

  defp fetch_registered_row(opts, contract_id, product, dataset, version, path) do
    case Keyword.get(opts, :contract_fun) do
      nil ->
        Registry.fetch_contract_version(contract_id, product, dataset, to_string(version))

      fun when is_function(fun) ->
        case :erlang.fun_info(fun, :arity) do
          {:arity, 1} -> fun.(contract_id)
          {:arity, 4} -> fun.(contract_id, product, dataset, version)
          {:arity, 5} -> fun.(contract_id, product, dataset, version, path)
          _ -> {:error, :unsupported_contract_fun_arity}
        end

      _ ->
        {:error, :invalid_contract_fun}
    end
  end

  defp verify_registered_contract(opts, contract_id, version, sha, product, dataset, path) do
    cond do
      is_nil(version) or version == "" ->
        false

      is_nil(product) or product == "" or is_nil(dataset) or dataset == "" ->
        false

      true ->
        case fetch_registered_row(opts, contract_id, product, dataset, version, path) do
          {:ok, row} when is_map(row) ->
            ref = row["contract_ref"] || ""

            digest_ok =
              case Regex.run(~r/sha256:([0-9a-fA-F]{64})/, ref) do
                [_, hex] -> sha == "sha256:" <> String.downcase(hex)
                _ -> false
              end

            path_ok =
              if is_binary(path) and path != "" do
                case Regex.run(~r{\A(.+)\s+sha256:[0-9a-fA-F]{64}\z}, ref) do
                  [_, row_path] -> row_path == path
                  _ -> false
                end
              else
                true
              end

            row["contract_id"] == contract_id and row["product_id"] == product and
              row["dataset"] == dataset and
              to_string(row["version"]) == to_string(version) and digest_ok and path_ok

          _ ->
            false
        end
    end
  rescue
    _ -> false
  end

  @doc """
  nil when `outcome` is not bound to a different node than
  `node_id`, else a refusal reason. Bindings naming another node
  (episode/node/artefact fields, or a mesh node ref in
  evidence_refs) refuse replay of another node's receipt.
  """
  def outcome_binding_mismatch(outcome, node_id) do
    bound = Enum.find(["episode_id", "node_id", "artefact_ref"], fn k ->
      v = outcome[k]; is_binary(v) and v != "" and v != node_id
    end)

    refs = outcome["evidence_refs"] || []
    ref_mismatch = is_list(refs) and Enum.find(refs, fn r -> is_binary(r) and String.starts_with?(r, "data-mesh/") and r != node_id end)

    bound_present =
      Enum.any?(["episode_id", "node_id", "artefact_ref"], fn k -> outcome[k] == node_id end) or
        (is_list(refs) and node_id in refs)

    cond do
      bound -> "evidence outcome is bound to #{outcome[bound]} via #{bound}, not #{node_id}"
      ref_mismatch -> "evidence_refs cite #{ref_mismatch}, not #{node_id}"
      bound_present -> nil
      true -> "evidence outcome is not bound to #{node_id}"
    end
  end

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
    detail = cert["detail"] || %{}

    evidence =
      [node_id, detail["schema_sha256"], detail["data_hash"], detail["contract_ref"] || detail["contract_sha256"]]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    evidence = if evidence == [], do: ["contract:#{detail["contract_id"]}@v#{detail["contract_version"]}"], else: evidence

    # Only a certification verified against the registered contract
    # (and bound schema/data hashes) may be stamped verifier; any
    # other cert a caller hands us is self-scored.
    scorer =
      if detail["contract_verified"] == true and detail["measurements_trusted"] == true,
        do: @scorer_kind,
        else: "self"

    %{
      "outcome_id" => outcome_id,
      "episode_id" => node_id,
      "node_id" => node_id,
      "artefact_ref" => node_id,
      "scorer_kind" => scorer,
      "scorer_id" => @scorer_id,
      "verdict" => cert["verdict"],
      "evidence_refs" => evidence,
      "scored_at" => cert["at"],
      "supersedes" => nil
    }
  end

  defp cert_consistent?(cert) do
    checks = cert["checks"] || []
    failing = for c <- checks, c["result"] == "fail", do: c["name"]
    verdict = if checks != [] and failing == [], do: "pass", else: "fail"
    verdict == cert["verdict"] and failing == (cert["failing"] || [])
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

  @doc "Delete a seeded receipt + outcome (single-use: a refused LAND consumes its evidence)."
  def revoke_evidence(receipt_id) do
    if Ledger.enabled?() do
      lit = "'#{Ledger.esc(to_string(receipt_id))}'"

      with :ok <- Ledger.exec("DELETE FROM continuum_outcomes WHERE outcome_id = #{lit}"),
           :ok <- Ledger.exec("DELETE FROM continuum_receipts WHERE receipt_id = #{lit}") do
        :ok
      end
    else
      :ok
    end
  rescue
    _ -> {:error, :revoke_failed}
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
      not OmegaHost.DataMesh.release_node?(node_id) ->
        {:refused, "only release nodes LAND in the data mesh (#{node_id})", machine}

      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref", machine}

      resolve_fun.(evidence_ref) == :unresolvable ->
        {:refused, "evidence ref does not resolve", machine}

      true ->
        case LandGuard.check(node_id, evidence_ref, guard_opts(opts)) do
          :ok ->
            case bound_mismatch(evidence_ref, node_id, opts) do
              nil ->
                case Machine.send(machine, %{"type" => "LAND", "evidenceRef" => evidence_ref, "at" => at}) do
                  {:ok, landed, record} -> {:ok, landed, record}
                  :refused -> {:refused, "machine refused LAND in state #{Machine.state(machine)}", machine}
                end

              why ->
                {:refused, why, machine}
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

  # Fail-closed binding check (F-1/F-6): on an outcome-typed graph the
  # outcome must be fetchable and bound to this node; existence-policy
  # graphs keep their prior behaviour.
  defp bound_mismatch(evidence_ref, node_id, opts) do
    policy_fun = Keyword.get(opts, :policy_fun, &Store.policy/1)
    outcome_fun = Keyword.get(opts, :outcome_fun, &Store.fetch_outcome/1)

    if policy_fun.(Continuum.graph_of(node_id)) == "outcome-typed" do
      case LandGuard.outcome_id_from_ref(evidence_ref) do
        nil ->
          "evidence ref does not name an outcome bound to #{node_id}"

        id ->
          case outcome_fun.(id) do
            {:ok, outcome} -> outcome_binding_mismatch(outcome, node_id)
            _ -> "evidence outcome #{id} could not be verified as bound to #{node_id}"
          end
      end
    end
  rescue
    _ -> "evidence outcome could not be verified as bound to #{node_id}"
  end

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

    if not OmegaHost.DataMesh.release_node?(node_id) do
      {:refused, "only release nodes are certified and landed in the data mesh (#{node_id})", machine}
    else
      cert = certify(input, Keyword.put(opts, :node_id, node_id))
      receipt_id = receipt_id()
      ref = evidence_ref(receipt_id)
      seed_fun = Keyword.get(opts, :seed_fun, fn id, c -> seed_evidence(id, c, node_id) end)
      revoke_fun = Keyword.get(opts, :revoke_fun, &revoke_evidence/1)

      case seed_fun.(receipt_id, cert) do
        :ok ->
          if cert["verdict"] == "pass" do
            case land(machine, ref, opts) do
              {:ok, landed, record} ->
                {:ok, landed, %{"record" => record, "evidence_ref" => ref, "certification" => cert}}

              {:refused, why, unchanged} ->
                revoke_fun.(receipt_id)
                {:refused, why, unchanged}
            end
          else
            block = %{"type" => "BLOCK", "reason" => block_reason(cert), "at" => cert["at"]}

            case Machine.send(machine, block) do
              {:ok, held, record} ->
                {:blocked, held, %{"record" => record, "evidence_ref" => ref, "certification" => cert}}

              :refused ->
                revoke_fun.(receipt_id)
                {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
            end
          end

        {:error, reason} ->
          {:error, reason, machine}
      end
    end
  end
end
