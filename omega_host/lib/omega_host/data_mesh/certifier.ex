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
  def evaluate_check(check, measurements) when is_map(check) do
    measurements = if is_map(measurements), do: measurements, else: %{}
    measured = Map.get(measurements, check["metric"])
    threshold = check["threshold"]

    result =
      if is_number(measured) and is_number(threshold) and
           measured_in_domain?(check["metric"], measured) and
           compare(check["op"], measured, threshold) do
        "pass"
      else
        "fail"
      end

    name =
      if is_binary(check["name"]) and check["name"] != "",
        do: check["name"],
        else: "malformed-check"

    %{
      "name" => name,
      "metric" => check["metric"],
      "op" => check["op"],
      "threshold" => threshold,
      "measured" => measured,
      "result" => result
    }
  end

  # Non-map check entries (e.g. decoded `[123]` / `["x"]`) fail closed
  # instead of raising BadMapError on `check["metric"]` (F-2).
  def evaluate_check(_check, _measurements) do
    %{
      "name" => "malformed-check",
      "metric" => nil,
      "op" => nil,
      "threshold" => nil,
      "measured" => nil,
      "result" => "fail"
    }
  end

  defp compare(">=", measured, threshold), do: measured >= threshold
  defp compare("<=", measured, threshold), do: measured <= threshold
  defp compare(">", measured, threshold), do: measured > threshold
  defp compare("<", measured, threshold), do: measured < threshold
  defp compare("==", measured, threshold), do: measured == threshold
  defp compare(_other, _measured, _threshold), do: false

  # Out-of-domain measurer values fail closed (F-3): ratio metrics
  # live in [0,1], percent in [0,100], counts/sizes are non-negative
  # integers, freshness/duration families are non-negative.
  defp measured_in_domain?(metric, value) when is_binary(metric) and is_number(value) do
    m = String.downcase(metric)
    percent? = String.contains?(m, "percent") or String.ends_with?(m, "_pct") or String.contains?(m, "_percentage")
    ratio? = Enum.any?(~w(ratio completeness coverage accuracy quality proportion validity integrity compliance pass_rate success_rate), &String.contains?(m, &1))
    count? = m == "count" or String.ends_with?(m, "_count") or String.contains?(m, "num_rows") or String.contains?(m, "row_count") or String.contains?(m, "record_count")
    large? = String.contains?(m, "bytes") or String.contains?(m, "size")
    integral? = is_integer(value) or (is_float(value) and value == trunc(value))
    non_neg_duration? = String.contains?(m, "freshness") or String.contains?(m, "staleness") or String.ends_with?(m, "_minutes") or String.ends_with?(m, "_seconds") or String.ends_with?(m, "_age") or String.contains?(m, "duration") or String.contains?(m, "latency") or String.contains?(m, "elapsed")

    cond do
      percent? -> value >= 0 and value <= 100
      ratio? -> value >= 0 and value <= 1
      count? -> integral? and value >= 0
      large? -> integral? and value >= 0
      non_neg_duration? -> value >= 0
      true -> true
    end
  end

  defp measured_in_domain?(_, _value), do: false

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
    input = if is_map(input), do: input, else: %{}
    # F-7/F-66: caller timestamp honoured only behind test seams;
    # on the live plane the certifier stamps now, never a
    # caller-supplied past/future time that would shift expiry.
    at =
      if seams_allowed?() and parse_iso(input["at"]) != :error,
        do: input["at"],
        else: Continuum.iso_now()
    contract = if is_map(input["contract"]), do: input["contract"], else: %{}
    contract_id = contract["contract_id"] || input["contract_id"]
    contract_version = contract["version"] || input["contract_version"]
    contract_content = input["contract_content"] || contract["contract_content"]
    contract_sha256 = hash_or_nil(contract_content)
    contract_path = input["contract_path"] || contract["contract_path"]

    # Bind the candidate to its target release node: product and
    # dataset are taken from the node id (supplied by the facade /
    # machine path via opts[:node_id]) when the input does not name
    # them, and the registered row must match them (F-2/F-4).
    # F-2: expected product/dataset derive ONLY from the target
    # release node supplied via opts[:node_id] by the facade/machine
    # path. input["node_id"]/input/contract product/dataset are
    # caller claims: they may corroborate the node, never choose the
    # expected values; any mismatch (or a missing node) fails closed.
    node_id = opts[:node_id]
    {expected_product, expected_dataset} = node_product_dataset(node_id)

    node_bound? =
      is_binary(expected_product) and is_binary(expected_dataset) and
        input["node_id"] in [nil, node_id] and
        input["product_id"] in [nil, expected_product] and
        contract["product_id"] in [nil, expected_product] and
        input["dataset"] in [nil, expected_dataset] and
        contract["dataset"] in [nil, expected_dataset]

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
      derive_measurements(trusted_measurement_fun(opts), input["data_content"], checks_source)

    # F-1: schema is validated against the actual data rows (required
    # fields), not only hashed — fabricated id+timestamp rows missing
    # required columns cannot earn completeness/freshness trust.
    schema_conform? = schema_rows_conform?(input["schema_content"], input["data_content"])
    measurements_trusted = measurements_trusted and schema_conform?

    # The contract is loaded from the registry (seam :contract_fun,
    # default Registry.fetch_contract_version/4) and its content hash
    # must match the registered row for this product/dataset/version.
    registered_raw =
      if node_bound? and is_binary(contract_id) and is_binary(contract_content) and contract_content != "" do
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

    # F-34: presence (not truthiness) decides — false/0/non-binary
    # expected values are present-but-invalid and fail closed, never
    # skipped via `||` fallthrough to a vacuous absent check.
    expected_schema_status = expected_status(opts, input, :expected_schema_hash, ["expected_schema_hash", "expected_schema_sha256"])
    expected_data_status = expected_status(opts, input, :expected_data_hash, ["expected_data_hash", "expected_data_sha256"])
    expected_matches = fn
      :absent, _measured -> true
      {:ok, norm}, measured -> norm == measured
      :invalid, _measured -> false
    end

    data_hash = hash_or_nil(input["data_content"])

    schema_check =
      case input["schema_content"] do
        content when is_binary(content) and content != "" ->
          measured = schema_hash(content)
          ok = (is_binary(input["schema_path"]) and input["schema_path"] != "") and schema_conform? and expected_matches.(expected_schema_status, measured)
          %{"name" => "schema-hash", "metric" => "schema_sha256", "op" => "present", "threshold" => nil, "measured" => measured, "result" => if(ok, do: "pass", else: "fail")}

        _ ->
          %{"name" => "schema-hash", "metric" => "schema_sha256", "op" => "present", "threshold" => nil, "measured" => nil, "result" => "fail"}
      end

    # Data must be present and hashed here; a supplied data_hash is
    # only a claim to check against the computed hash, never a substitute.
    data_hash_claim_ok =
      not Map.has_key?(input, "data_hash") or normalize_hash(input["data_hash"]) == data_hash

    data_ok =
      is_binary(input["data_content"]) and input["data_content"] != "" and is_binary(data_hash) and
        data_hash_claim_ok and expected_matches.(expected_data_status, data_hash)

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
    # F-3/F-12: a vacuous contract check (>= threshold <= 0 can never
    # fail a non-negative metric) certifies nothing — fail closed.
    failing = if Enum.any?(contract_checks, &vacuous_check?/1), do: failing ++ ["vacuous-contract-check"], else: failing
    # F-13: a permissive contract registered through the approval
    # path certifies when the same second credential is presented
    # here; without it the permissive failure stands.
    # F-31: an identity-only contract enforces no quality at all —
    # approval never makes it certifiable (other permissive contracts
    # may still be approved per F-13).
    contract_approval_accepted =
      permissive_contract?(contract_checks) and not identity_only_contract?(contract_checks) and
        contract_approval_authorized?(opts, input)

    failing =
      if permissive_contract?(contract_checks) and not contract_approval_accepted,
        do: failing ++ ["permissive-contract-check"],
        else: failing
    # F-34: a pass over contract checks requires trusted measurements;
    # unmeasured/untrusted values certify nothing (also covers checks
    # whose measured values happen to pass vacuously).
    failing =
      if is_list(checks_source) and checks_source != [] and not measurements_trusted,
        do: failing ++ ["measurements-untrusted"],
        else: failing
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
      "contract_approval_accepted" => contract_approval_accepted,
      "checks" => checks,
      # Measurer-derived only (never caller input["row_count"]): the
      # proof-bound detail must agree with the hashed data_content.
      "row_count" => valid_row_count(measurements),
      "data_hash" => data_hash,
      "certified_at" => at
    }

    cert = %{
      "tool" => @tool,
      "outcome" => verdict,
      "verdict" => verdict,
      "checks" => checks,
      "failing" => failing,
      "detail" => detail,
      "at" => at
    }

    # Provenance tying this cert to certify/1 execution (F-3): a
    # caller-built map has no valid proof and can never earn the
    # verifier stamp from outcome_attrs/3 / seed_evidence/3.
    Map.put(cert, "_proof", cert_proof(cert))
  end

  # Only a non-negative integer row/record count is proof-bound;
  # any other measurer value is dropped to nil, never HMAC-bound.
  # F-1: when the schema declares required fields, every JSON data
  # row must carry them non-blank. No required fields / non-JSON data
  # (measurer domain) imposes no constraint here.
  defp schema_rows_conform?(schema_content, data_content) when is_binary(schema_content) and is_binary(data_content) and schema_content != "" and data_content != "" do
    case schema_required_fields(schema_content) do
      :unparsable ->
        false

      required ->
        case data_rows(data_content) do
          {:ok, rows} ->
            declared = schema_declared_fields(schema_content)
            types = schema_property_types(schema_content)
            # F-39: bind to required fields when declared, else to all
            # declared properties; every bound field must be present,
            # non-blank, and of its declared type, every cell in the
            # row must be non-blank, and repeated identical rows
            # (padding, differing at most in timestamps) never conform.
            bound = if required == [], do: declared, else: required
            bound != [] and rows != [] and not padded_rows?(rows) and
              Enum.all?(rows, fn row ->
                is_map(row) and row != %{} and
                  Enum.all?(Map.values(row), fn v -> not (is_nil(v) or (is_binary(v) and String.trim(v) == "")) end) and
                  Enum.all?(bound, fn k ->
                    Map.has_key?(row, k) and not (is_nil(row[k]) or (is_binary(row[k]) and String.trim(row[k]) == "")) and
                      declared_type_ok?(Map.get(types, k), row[k])
                  end) and
                  Enum.all?(types, fn {k, t} ->
                    not Map.has_key?(row, k) or declared_type_ok?(t, row[k])
                  end)
              end)

          _ ->
            false
        end
    end
  rescue
    _ -> false
  end

  # F-39: declared property types (`properties`, optionally under
  # `items`) — a value of the wrong JSON type does not conform even
  # when non-blank.
  defp schema_property_types(content) do
    props =
      case Jason.decode(content) do
        {:ok, %{"properties" => p}} when is_map(p) -> p
        {:ok, %{"items" => %{"properties" => p}}} when is_map(p) -> p
        _ -> %{}
      end

    Map.new(props, fn {k, spec} -> {k, if(is_map(spec), do: spec["type"])} end)
  rescue
    _ -> %{}
  end

  defp declared_type_ok?(nil, _value), do: true
  defp declared_type_ok?("string", v), do: is_binary(v) and String.trim(v) != ""
  defp declared_type_ok?("number", v), do: is_number(v)
  defp declared_type_ok?("integer", v), do: is_integer(v) or (is_float(v) and v == trunc(v))
  defp declared_type_ok?("boolean", v), do: is_boolean(v)
  defp declared_type_ok?("object", v), do: is_map(v)
  defp declared_type_ok?("array", v), do: is_list(v)
  defp declared_type_ok?(_other, _value), do: true

  # F-39/F-41: padding signature — every row identical once timestamp
  # fields are dropped, and also once seq-like / suffix-varying
  # identifier fields are dropped (varying seq or an id suffix per
  # row must not defeat padding detection).
  defp padded_rows?(rows) when is_list(rows) and length(rows) >= 2 do
    # F-49: timestamps are real data — homogeneous time-series rows
    # differing only in a timestamp are not padding, so timestamp
    # fields are never dropped. Identifier-like fields (seq names,
    # suffix-varying ids, any all-unique-valued field such as a
    # random nonce) are dropped below, so varying one per row
    # cannot defeat padding detection either.
    seq_names = ["seq", "sequence", "index", "row_number", "row_num", "n", "num", "number"]

    str_rows =
      Enum.map(rows, fn
        %{} = row -> Map.new(row, fn {k, v} -> {to_string(k), v} end)
        other -> other
      end)

    suffix_varying =
      if Enum.all?(str_rows, &is_map/1) do
        keys = str_rows |> Enum.flat_map(&Map.keys/1) |> Enum.uniq()

        Enum.filter(keys, fn k ->
          vals = Enum.map(str_rows, &Map.get(&1, k))

          k in seq_names or
            (Enum.all?(vals, &is_binary/1) and length(Enum.uniq(vals)) == length(vals) and
               length(vals) > 1) or
            (Enum.all?(vals, &is_integer/1) and length(Enum.uniq(vals)) == length(vals))
        end)
      else
        []
      end

    str_rows
    |> Enum.map(fn
      %{} = row -> Map.drop(row, suffix_varying)
      other -> other
    end)
    |> Enum.uniq()
    |> length()
    |> Kernel.==(1)
  end

  defp padded_rows?(_rows), do: false

  defp schema_rows_conform?(_, _), do: false

  # F-19: fields a schema declares via `properties` (top-level or
  # under `items`), even when none are `required`.
  defp schema_declared_fields(content) do
    case Jason.decode(content) do
      {:ok, %{"properties" => props}} when is_map(props) -> Map.keys(props)
      {:ok, %{"items" => %{"properties" => props}}} when is_map(props) -> Map.keys(props)
      _ -> []
    end
  rescue
    _ -> []
  end

  defp schema_required_fields(content) do
    case Jason.decode(content) do
      {:ok, %{"required" => req}} when is_list(req) -> Enum.filter(req, &is_binary/1)
      {:ok, %{"items" => %{"required" => req}}} when is_list(req) -> Enum.filter(req, &is_binary/1)
      {:ok, _} -> []
      _ -> :unparsable
    end
  end

  defp data_rows(data) do
    case Jason.decode(data) do
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      {:ok, %{"rows" => rows}} when is_list(rows) -> {:ok, rows}
      {:ok, %{} = row} -> {:ok, [row]}
      _ -> :error
    end
  end

  defp valid_row_count(measurements) do
    Enum.find([measurements["row_count"], measurements["record_count"]], &(is_integer(&1) and &1 >= 0))
  end

  # F-2: fail closed — no fresh random secret per call (certify and
  # seed in one call must share one secret, and an unavailable secret
  # must never mint a valid proof). Configure
  # :data_mesh_certifier_secret in app env for durable proofs; the
  # ephemeral Agent secret is per-boot only. Note: any in-process
  # (BEAM VM) caller is inside the trust boundary — app env/Agent
  # secrets stop out-of-process forgery, not same-VM callers.
  defp proof_secret do
    # F-5: no per-boot Agent secret — any in-process caller could
    # Agent.get/2 it and forge proofs. App-env secret only (test
    # config sets a test value); absent secret fails closed (nil).
    case Application.get_env(:omega_host, :data_mesh_certifier_secret) do
      # F-44: the repo-known test secret is forgeable — honoured only
      # in the test env (Mix.env/0), never if test config leaks into
      # a prod-like boot.
      "data-mesh-test-certifier-secret" ->
        try do
          if Mix.env() == :test, do: "data-mesh-test-certifier-secret", else: nil
        rescue
          _ -> nil
        end

      s when is_binary(s) and s != "" -> s
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # F-62/F-76: heuristic denylist bounded by declared metric domains,
  # keyed on metric families (not exact names) so a renamed metric
  # (`completeness >= 0`) cannot evade it: ratio-family metrics live
  # in [0,1], percent-family in [0,100], freshness/age durations are
  # non-negative with meaningful ceilings far below 1e6 minutes.
  @ratio_fragments ~w(ratio completeness coverage accuracy quality proportion validity integrity compliance pass_rate success_rate score qual)
  @identity_metrics ["row_count", "record_count", "data_size_bytes", "size_bytes", "data_size", "size", "byte_size", "bytes"]
  # F-58: identity classification is by metric family, not exact
  # name — a renamed monotonic proxy (payload_size_bytes,
  # freshness_bytes, total_rows) is still identity/size, so it
  # cannot evade @identity_metrics by prefix/suffix renaming.
  defp identity_metric?(metric) when is_binary(metric) do
    m = String.downcase(metric)

    m in @identity_metrics or String.contains?(m, "bytes") or String.contains?(m, "size") or
      Enum.any?(
        ~w(row_count record_count num_rows rows_count records_count row_total record_total total_rows total_records),
        &String.contains?(m, &1)
      )
  end

  defp identity_metric?(_metric), do: false
  # Ceilings are feasible-payload bounds, not domain maxima: an upper
  # bound at/above them can never fail on a payload this in-memory
  # certifier can hold/measure, so it certifies nothing. Count bounds
  # >= 100_000 errors/rows and byte-size bounds >= 1 GiB are vacuous
  # here even though they sit below the old 1e6 / 1e12 ceilings.
  # F-2: ceilings tightened to meaningful quality bars — an upper
  # bound at/above them certifies dirty/stale payloads honestly
  # measured (9999 errors, ~7 days stale, ~100 MB), so it is vacuous:
  # >100 errors/generic units, >24h staleness, >10 MB never fails a
  # payload this certifier should refuse.
  @count_ceiling 100
  @freshness_ceiling_minutes 1_440
  @freshness_ceiling_seconds 86_400
  @large_ceiling 10_000_000
  @doc "True when a contract check can never fail for a feasible payload (vacuous; F-3)."
  def vacuous_check?(%{"op" => op, "threshold" => t, "metric" => metric}) when is_number(t) and is_binary(metric) do
    m = String.downcase(metric)
    ratio? = Enum.any?(@ratio_fragments, &String.contains?(m, &1))
    percent? = String.contains?(m, "percent") or String.ends_with?(m, "_pct") or String.contains?(m, "_percentage")
    freshness? =
      String.contains?(m, "fresh") or String.contains?(m, "staleness") or
        String.contains?(m, "recency") or String.contains?(m, "age") or
        String.ends_with?(m, "_minutes") or String.ends_with?(m, "_seconds") or
        String.ends_with?(m, "_hours") or String.ends_with?(m, "_days") or
        String.ends_with?(m, "_hour") or String.ends_with?(m, "_day") or
        String.ends_with?(m, "_mins") or String.ends_with?(m, "_min") or String.ends_with?(m, "_secs") or
        String.ends_with?(m, "_hrs")

    count_metric? =
      m == "count" or String.ends_with?(m, "_count") or String.contains?(m, "num_rows") or
        String.contains?(m, "row_count") or String.contains?(m, "record_count") or
        String.contains?(m, "error") or String.contains?(m, "err") or String.contains?(m, "defect") or
        String.contains?(m, "bad_row") or String.contains?(m, "invalid")

    large_domain? =
      String.contains?(m, "bytes") or String.contains?(m, "size")

    cond do
      # F-9: no unconditional wrong-direction clause — an upper bound
      # on a percent/ratio metric (accuracy_pct <= 95) is not vacuous
      # regardless of direction; only the threshold-aware domain
      # tautologies below (t >= domain max) are vacuous.
      # Equality to the dirty floor (0) on a higher-better metric
      # certifies nothing; other weak equalities are permissive.
      (percent? or ratio?) and op == "==" -> t <= 0
      # Percent family first: a *_pct metric containing a ratio word
      # (e.g. accuracy_pct) lives in [0,100], not [0,1].
      percent? and op in [">=", ">"] -> if(op == ">=", do: t <= 0, else: t < 0)
      percent? and op in ["<=", "<"] -> if(op == "<=", do: t >= 100, else: t > 100)
      ratio? and op in [">=", ">"] -> if(op == ">=", do: t <= 0, else: t < 0)
      ratio? and op in ["<=", "<"] -> if(op == "<=", do: t >= 1, else: t > 1)
      freshness? and op in ["<=", "<"] ->
        ceiling = freshness_ceiling_minutes(m)
        if(op == "<=", do: t >= ceiling, else: t > ceiling)
      freshness? and op in [">=", ">"] -> if(op == ">=", do: t <= 0, else: t < 0)
      # Count metrics are non-negative too: row_count >= 0 /
      # error_count >= 0 can never fail and certify nothing.
      count_metric? and op in [">=", ">"] -> if(op == ">=", do: t <= 0, else: t < 0)
      # F-27: strict > ceiling — a bound exactly at the ceiling can
      # still fail (100 errors / 100 rows), so it is permissive (below),
      # not vacuous. No generic unknown-metric upper bound: latency_ms
      # <= 500 is a legitimate strong check on a millisecond scale.
      count_metric? and op in ["<=", "<"] -> t > @count_ceiling
      large_domain? and op in ["<=", "<"] -> if(op == "<=", do: t >= @large_ceiling, else: t > @large_ceiling)
      # Generic fail-closed: only a lower bound at/below zero on any
      # non-count metric is tautological regardless of novel name.
      not count_metric? and op in [">=", ">"] -> if(op == ">=", do: t <= 0, else: t < 0)
      true -> false
    end
  end

  def vacuous_check?(_), do: false

  # Unit-aware freshness ceiling (F-4): renamed units (age_days,
  # recency_hours) get their own 24h ceiling, not the minutes one.
  defp freshness_ceiling_minutes(m) do
    cond do
      String.contains?(m, "second") -> @freshness_ceiling_seconds
      String.contains?(m, "hour") -> 24
      String.contains?(m, "day") -> 1
      true -> @freshness_ceiling_minutes
    end
  end

  # F-3: a *permissive* (non-vacuous but weak) check — a ratio floor
  # below 0.9/90%, staleness beyond 24h, or an error/size allowance
  # above the vacuity ceilings. Registering one weakens the quality
  # bar, so it requires a second credential (contract approval) in
  # addition to the registrar token; see Registry/DataMesh.
  @doc "True when a contract check is permissive: it can pass on clearly dirty/stale payloads (F-3)."
  def permissive_check?(%{"op" => op, "threshold" => t, "metric" => metric}) when is_number(t) and is_binary(metric) do
    m = String.downcase(metric)
    percent? = String.contains?(m, "percent") or String.ends_with?(m, "_pct") or String.contains?(m, "_percentage")
    ratio? = Enum.any?(@ratio_fragments, &String.contains?(m, &1))
    freshness_ceiling = freshness_ceiling_minutes(m)
    freshness? =
      String.contains?(m, "fresh") or String.contains?(m, "staleness") or
        String.contains?(m, "recency") or String.contains?(m, "age") or
        String.ends_with?(m, "_minutes") or String.ends_with?(m, "_seconds") or
        String.ends_with?(m, "_hours") or String.ends_with?(m, "_days") or
        String.ends_with?(m, "_hour") or String.ends_with?(m, "_day") or
        String.ends_with?(m, "_mins") or String.ends_with?(m, "_min") or String.ends_with?(m, "_secs") or
        String.ends_with?(m, "_hrs")

    count? =
      m == "count" or String.ends_with?(m, "_count") or String.contains?(m, "num_rows") or
        String.contains?(m, "row_count") or String.contains?(m, "record_count") or
        String.contains?(m, "error") or String.contains?(m, "err") or String.contains?(m, "defect") or
        String.contains?(m, "bad_row") or String.contains?(m, "invalid")

    # F-38: a metric in no recognised family is unverifiable by name —
    # any bound/equality on it is permissive (approval-gated), so
    # renaming (custom_quality, custom_metric) cannot evade the bar.
    recognized? =
      ratio? or percent? or freshness? or count? or large? or m in @identity_metrics or
        String.contains?(m, "latency") or String.contains?(m, "duration") or
        String.contains?(m, "elapsed") or String.ends_with?(m, "_ms")
    large? = String.contains?(m, "bytes") or String.contains?(m, "size")

    lower_better_count? =
      String.contains?(m, "error") or String.contains?(m, "defect") or
        String.contains?(m, "bad_row") or String.contains?(m, "invalid")

    cond do
      # F-9: vacuous checks are reported as vacuous only, never also
      # permissive (completeness_ratio >= 0 fails with exactly
      # ["vacuous-contract-check"]).
      vacuous_check?(%{"op" => op, "threshold" => t, "metric" => metric}) -> false
      # F-9: threshold-aware wrong direction — no unconditional clause
      # for percent/ratio upper bounds (accuracy_pct <= 95 is neither
      # vacuous nor permissive); an inverted lower-better bound is
      # permissive only above the vacuous floor (t > 0).
      freshness? and op in [">=", ">"] -> if(op == ">=", do: t > 0, else: t >= 0)
      lower_better_count? and op in [">=", ">"] -> if(op == ">=", do: t > 0, else: t >= 0)
      percent? and op in [">=", ">"] -> t < 90
      ratio? and op in [">=", ">"] -> t < 0.9
      # Threshold-aware equality (F-1): weak equalities are permissive
      # exactly where the matching bound would be; strong equalities
      # (completeness_ratio==1.0, error_count==0, freshness==0) are not.
      percent? and op == "==" -> t < 90
      ratio? and op == "==" -> t < 0.9
      # F-10: any positive equality on a lower-better metric passes
      # only on exactly that dirty/stale value (error_count == 50,
      # freshness_minutes == 60) and fails clean 0 — permissive;
      # only == 0 is strong.
      freshness? and op == "==" -> t > 0
      lower_better_count? and op == "==" -> t > 0
      large? and op == "==" -> t > @large_ceiling
      # F-20: equality on an identity/count metric (row_count,
      # record_count, num_rows, data size) certifies only padding —
      # permissive at any threshold, not only below 90. (Lower-better
      # counts already handled above: ==0 is strong, >0 permissive;
      # freshness ==0 strong likewise.)
      # F-48: only identity counts (row/record/num_rows) are padding
      # at any equality threshold. A generic exact-count contract
      # (valid_count == 5000) is strong; only equality to the dirty
      # floor 0 on a non-lower-better count is weak. Lower-better
      # (error_count == 0) and freshness == 0 were handled above.
      identity_metric?(m) and op == "==" -> true
      count? and op == "==" -> t == 0
      op == "==" and not count? and not large? and not freshness? -> t < 90
      freshness? and op in ["<=", "<"] -> t > freshness_ceiling
      # F-27: exactly at the ceiling is permissive, not vacuous.
      count? and op in ["<=", "<"] -> if(op == "<=", do: t >= @count_ceiling, else: t > @count_ceiling)
      large? and op in ["<=", "<"] -> t > @large_ceiling
      op in ["<=", "<"] -> t > @count_ceiling
      # F-2: a weak floor on any other (renamed/novel) metric is
      # permissive too — a renamed ratio floor (e.g. yield >= 0.5,
      # upstream_indicator >= 0.01) must not evade the ratio-floor
      # rule by name alone. Unknown-metric floors below the percent
      # quality bar (90) are permissive regardless of name fragments.
      op in [">=", ">"] and not count? and not large? and not freshness? -> t < 90
      # F-50: unrecognized metrics fall through to the generic
      # threshold clauses above, so a strong bound on a novel metric
      # (p95_latency <= 500, custom_sla >= 95) is not permissive;
      # only an otherwise-unclassified op on one fails closed.
      not recognized? -> true
      true -> false
    end
  end

  def permissive_check?(_), do: false

  @doc "True when any check in `checks` is permissive (F-3), or the contract is identity-only (F-4)."
  def permissive_contract?(checks) when is_list(checks),
    do: identity_only_contract?(checks) or Enum.any?(checks, &permissive_check?/1)

  def permissive_contract?(_checks), do: false

  # F-4: a contract whose every check is an identity metric
  # (row/record count, byte size) enforces no quality at all —
  # padding to the count passes with no completeness/freshness/
  # error check ever running. Such a contract is permissive:
  # registration needs the approval credential and certification
  # never passes on it.
  @doc "True when `checks` is a non-empty list of only identity metrics (row/record count, byte size)."
  def identity_only_contract?(checks) when is_list(checks) and checks != [] do
    # F-58: a vacuous filler check adds no quality enforcement, so
    # it cannot disable identity-only classification — a contract
    # is identity-only when every check is identity-family or
    # vacuous (no effective quality check at all).
    Enum.all?(checks, fn
      %{"metric" => m} = check when is_binary(m) -> identity_metric?(m) or vacuous_check?(check)
      _ -> false
    end)
  end

  def identity_only_contract?(_checks), do: false

  defp cert_proof(cert) do
    detail = detail_map(cert)

    # F-15: contract_verified is proof-bound, so the write-time
    # recompute in seed_evidence/3 cannot flip it under a stolen proof.
    payload =
      {cert["tool"], cert["verdict"], cert["outcome"], cert["failing"], cert["checks"], cert["at"],
       detail["schema_sha256"], detail["data_hash"], detail["contract_sha256"], detail["contract_ref"],
       detail["contract_id"], detail["contract_version"], detail["node_id"], detail["product_id"],
       detail["dataset"], detail["measurements_trusted"], detail["schema"], detail["row_count"],
       detail["certified_at"], detail["contract_verified"], detail["contract_approval_accepted"]}

    case proof_secret() do
      s when is_binary(s) ->
        :crypto.mac(:hmac, :sha256, s, :erlang.term_to_binary(payload))
        |> Base.encode16(case: :lower)

      _ ->
        ""
    end
  rescue
    _ -> ""
  end

  # F-2: constant-time proof comparison (digest both sides first so
  # length differences do not short-circuit the fold).
  defp proof_valid?(cert) do
    is_binary(cert["_proof"]) and cert["_proof"] != "" and
      secure_compare(cert["_proof"], cert_proof(cert))
  rescue
    _ -> false
  end

  defp secure_compare(a, b) when is_binary(a) and is_binary(b) do
    :crypto.hash_equal(:crypto.hash(:sha256, a), :crypto.hash(:sha256, b))
  rescue
    _ -> false
  end

  defp secure_compare(_, _), do: false

  # F-30: land credential for the pure certify_and_land/3 path
  # (mirrors DataMesh.land_authorized?/1: land token only).
  defp land_token_ok?(opts) do
    token = Application.get_env(:omega_host, :data_mesh_land_token)
    supplied = if is_list(opts), do: opts[:land_token], else: nil
    is_binary(token) and token != "" and is_binary(supplied) and secure_compare(supplied, token)
  end

  # F-13: the second contract-approval credential (app env
  # :data_mesh_contract_approval_token), presented via opts or input.
  defp contract_approval_authorized?(opts, input) do
    token = Application.get_env(:omega_host, :data_mesh_contract_approval_token)
    supplied = opts[:contract_approval_token] || opts[:approval_token] || input["contract_approval_token"] || input["approval_token"]
    is_binary(token) and token != "" and is_binary(supplied) and secure_compare(supplied, token)
  rescue
    _ -> false
  end

  # F-34: first *present* source wins (opts key first, then input keys);
  # present-but-invalid (non-binary/false/0/malformed) is :invalid.
  defp expected_status(opts, input, key, input_keys) do
    cond do
      opt_present?(opts, key) ->
        hash_status_value(opt_value(opts, key))

      true ->
        case Enum.find(input_keys, &Map.has_key?(input, &1)) do
          nil -> :absent
          found -> hash_status_value(input[found])
        end
    end
  end

  defp hash_status_value(value) do
    case normalize_hash(value) do
      h when is_binary(h) -> if valid_hash_string?(h), do: {:ok, h}, else: :invalid
      _ -> :invalid
    end
  end

  defp hash_or_nil(content) when is_binary(content) and content != "", do: schema_hash(content)
  defp hash_or_nil(_), do: nil

  # F-61: one shared normalization — lowercase 'sha256:' form on
  # both sides (prefix case-insensitive, hex case-insensitive).
  def normalize_hash(h) when is_binary(h) do
    down = String.downcase(h)
    if String.starts_with?(down, "sha256:"), do: down, else: "sha256:" <> down
  end
  def normalize_hash(_), do: nil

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

  # F-54: the single anchored contract_ref parser — '<path> sha256:<64-hex>'.
  def parse_contract_ref(ref) when is_binary(ref) do
    case Regex.run(~r/\A(.+) sha256:([0-9a-fA-F]{64})\z/, ref) do
      [_, path, hex] ->
        if String.contains?(path, " sha256:") or Regex.match?(~r/\s/, path),
          do: :error,
          else: {:ok, path, String.downcase(hex)}

      _ ->
        :error
    end
  end

  def parse_contract_ref(_), do: :error

  # F-60: delegate to DataMesh's single shared release parser
  # (greedy final -v<n>, segment-alphabet validated).
  defp node_product_dataset(node_id) when is_binary(node_id) do
    case OmegaHost.DataMesh.release_node_parts(node_id) do
      {_product, dataset, _version} = parts -> {elem(parts, 0), elem(parts, 1)}
      _ -> {nil, nil}
    end
  end

  defp node_product_dataset(_), do: {nil, nil}

  # F-3/F-8: measurement/contract/guard seams in caller opts are
  # test & conformance seams only — honoured solely while the plane
  # is disabled (the pure suite). On the live plane they are ignored
  # (fail-closed to the registry defaults / no measurer) unless the
  # host operator configured a trusted seam in app env, which a
  # publisher cannot influence via opts.
  # F-53: caller seams are a trusted seam only behind the explicit
  # test-only opt-in (app env :data_mesh_allow_test_seams, set in
  # test config) on the disabled plane — a runtime-disabled plane
  # alone never re-opens measurement/contract/guard seams, the
  # ephemeral proof secret, or verifier stamping.
  def test_seams_allowed? do
    not Ledger.enabled?() and Application.get_env(:omega_host, :data_mesh_allow_test_seams, false) == true and
      Mix.env() == :test
  rescue
    _ -> false
  end

  defp seams_allowed?, do: test_seams_allowed?()

  # Fail-closed: no app-env measurer (and no test-seam measurer)
  # means no trusted measurements — never fall back to
  # default_measurer/2, which derives values solely from
  # caller-supplied data_content and so cannot earn verifier trust.
  # Returns {fun, source}: :app_env (operator-configured) or
  # :test_seam (caller opts, explicit test opt-in only).
  defp trusted_measurement_fun(opts) do
    {fun, source} =
      case Application.get_env(:omega_host, :data_mesh_measurement_fun) do
        fun when is_function(fun) -> {fun, :app_env}
        _ -> if(seams_allowed?(), do: {opts[:measurement_fun], :test_seam}, else: {nil, :test_seam})
      end

    # F-2/F-1: default_measurer/2 derives solely from publisher-supplied
    # content, so wiring it (even via app env, directly or through a
    # capturing wrapper) can never earn trust.
    cond do
      default_measurer_fun?(fun) -> {nil, source}
      source == :app_env and anonymous_fun?(fun) -> {nil, source}
      true -> {fun, source}
    end
  end

  defp anonymous_fun?(fun) when is_function(fun) do
    case :erlang.fun_info(fun) do
      info ->
        name = to_string(info[:function] || "")
        String.contains?(name, "-fun-") or String.starts_with?(name, "-")
    end
  rescue
    _ -> true
  end

  defp anonymous_fun?(_), do: true

  defp default_literal_fun?(fun) when is_function(fun) do
    case :erlang.fun_info(fun) do
      info -> info[:module] == __MODULE__ and info[:function] == :default_measurer
    end
  rescue
    _ -> false
  end

  # F-1: an anonymous wrapper capturing the default measurer
  # (`dm = &Certifier.default_measurer/2; fn d, c -> dm.(d, c) end`)
  # evades the fun_info module check — scan captured env recursively.
  defp default_measurer_fun?(fun) when is_function(fun) do
    default_literal_fun?(fun) or scan_captured(fun, 3)
  end

  defp scan_captured(fun, depth) when is_function(fun) and depth >= 0 do
    default_literal_fun?(fun) or
      case :erlang.fun_info(fun, :env) do
        {:env, env} -> depth > 0 and Enum.any?(env, &scan_term(&1, depth - 1))
        _ -> false
      end
  rescue
    _ -> false
  end

  defp scan_term(term, depth) when is_function(term), do: scan_captured(term, depth)
  defp scan_term(term, depth) when is_list(term), do: Enum.any?(term, &scan_term(&1, depth))
  defp scan_term(term, depth) when is_tuple(term), do: term |> Tuple.to_list() |> Enum.any?(&scan_term(&1, depth))
  defp scan_term(%{} = term, depth), do: term |> Map.values() |> Enum.any?(&scan_term(&1, depth))
  defp scan_term(_, _), do: false

  defp default_measurer_fun?(_), do: false

  @doc """
  A reference measurer, **not** a trusted measurer: derives values
  solely from caller-supplied data content — completeness (filled-cell
  ratio over JSON rows), row/record and error counts, byte size, and
  freshness from the newest embedded timestamp. Returns
  `{:ok, measurements}` only when every requested contract metric
  could actually be measured; otherwise `:error` (untrusted, fail
  closed). It is **not** wired as an app-env default in
  config/runtime.exs, and `trusted_measurement_fun/1` deliberately
  never falls back to it: configuring it as
  `:data_mesh_measurement_fun` would make measurements self-attested
  while earning the verifier stamp. Operators must configure an
  independent trusted measurer instead.
  """
  # F-11: recompute per call (data is hashed/bound elsewhere).
  def default_measurer(data, checks) when is_binary(data) and data != "" do
    compute_default_measurer(data, checks)
  rescue
    _ -> :error
  end

  def default_measurer(_, _), do: :error

  defp compute_default_measurer(data, checks) when is_binary(data) and data != "" do
    case measure_rows(data) do
      :error ->
        :error

      {rows, completeness, errors, count} ->
        base0 = %{
          "completeness_ratio" => completeness,
          "completeness" => completeness,
          "row_count" => count,
          "record_count" => count,
          "error_count" => errors,
          "data_size_bytes" => byte_size(data),
          "size_bytes" => byte_size(data)
        }

        case maybe_freshness(base0, rows) do
          :error ->
            :error

          base ->
            requested =
              cond do
                is_nil(checks) -> []
                is_list(checks) and Enum.all?(checks, &is_map/1) ->
                  checks |> Enum.map(&(&1["metric"] || &1[:metric])) |> Enum.filter(&is_binary/1)

                true -> nil
              end

            if is_list(requested) and Enum.all?(requested, &Map.has_key?(base, &1)), do: {:ok, base}, else: :error
        end
    end
  end

  # Only structured JSON rows are measurable: a list of maps, a
  # %{"rows" => [maps]} document, or a single map row. Scalar JSON
  # and non-JSON text are unmeasurable (:error), never 1.0-complete.
  defp measure_rows(data) do
    case Jason.decode(data) do
      {:ok, rows} when is_list(rows) -> json_rows_stats(rows)
      {:ok, %{"rows" => rows}} when is_list(rows) -> json_rows_stats(rows)
      {:ok, %{} = row} when map_size(row) > 0 -> json_rows_stats([row])
      _ -> :error
    end
  end

  defp json_rows_stats(rows) do
    if rows == [] do
      :error
    else
      # Schema = union of keys over map rows. Every row (non-map,
      # empty-map, or missing keys) contributes (columns - filled)
      # blank cells to the completeness denominator; a row is an
      # error when it is not a map, is empty/all-blank, or carries
      # any nil/"" value — so error_count can be non-zero.
      columns =
        rows
        |> Enum.filter(&is_map/1)
        |> Enum.flat_map(&Map.keys/1)
        |> Enum.uniq()

      if columns == [] do
        :error
      else
        blank? = fn v -> is_nil(v) or (is_binary(v) and String.trim(v) == "") end

        filled =
          Enum.reduce(rows, 0, fn
            %{} = row, acc -> acc + Enum.count(Map.values(row), &(not blank?.(&1)))
            _, acc -> acc
          end)

        total = length(rows) * length(columns)
        completeness = filled / total

        errors =
          Enum.count(rows, fn
            %{} = row ->
              row == %{} or Enum.all?(Map.values(row), blank?) or
                Enum.any?(Map.values(row), blank?)

            _ ->
              true
          end)

        {rows, completeness, errors, length(rows)}
      end
    end
  end

  defp maybe_freshness(base, rows) do
    stamps =
      Enum.flat_map(rows, fn
        %{} = row ->
          Enum.flat_map(["at", "timestamp", "updated_at", "created_at", "time", "ts"], fn k ->
            case row_value(row, k) do
              nil -> []
              v -> [v]
            end
          end)

        _ ->
          []
      end)
      |> Enum.map(&stamp_to_datetime/1)
      |> Enum.filter(&match?({:ok, _}, &1))
      |> Enum.map(fn {:ok, dt} -> dt end)

    # F-2: freshness is the age of the OLDEST embedded stamp, and a
    # payload mixing stamped/unstamped rows is unmeasurable — a
    # single current timestamp must not mask bulk staleness.
    stamped_rows =
      Enum.count(rows, fn
        %{} = row ->
          Enum.any?(["at", "timestamp", "updated_at", "created_at", "time", "ts"], fn k ->
            match?({:ok, _}, stamp_to_datetime(row_value(row, k)))
          end)

        _ ->
          false
      end)

    case stamps do
      [] ->
        base

      _ when stamped_rows != length(rows) ->
        :error

      _ ->
        oldest = Enum.min_by(stamps, &DateTime.to_unix(&1, :second))
        # F-9: one captured now per call and whole-minute freshness,
        # so repeated calls on the same bytes are identical within
        # a minute instead of drifting across a minute boundary.
        now = DateTime.utc_now()
        diff = DateTime.diff(now, oldest, :second)

        # Future-dated rows are unmeasurable, never freshness 0:
        # signal :error so default_measurer/2 fails closed.
        if diff < 0 do
          :error
        else
          minutes = div(diff, 60)
          Map.merge(base, %{"freshness_minutes" => minutes, "freshness" => minutes})
        end
    end
  end

  defp row_value(row, key), do: row[key] || row[String.to_atom(key)]

  defp stamp_to_datetime(v) when is_binary(v) do
    case parse_iso(v) do
      {:ok, dt, _} -> {:ok, dt}
      _ -> :error
    end
  end

  defp stamp_to_datetime(n) when is_integer(n) and n > 0 do
    sec = if n > 100_000_000_000, do: div(n, 1000), else: n
    {:ok, DateTime.from_unix!(sec)}
  rescue
    _ -> :error
  end

  defp stamp_to_datetime(_), do: :error

  defp trusted_contract_fun(opts) do
    Application.get_env(:omega_host, :data_mesh_contract_fun) ||
      if(seams_allowed?(), do: opts[:contract_fun])
  end

  defp derive_measurements(nil, _data, _checks), do: {%{}, false}

  defp derive_measurements({fun, source}, data, checks) when is_function(fun) do
    case measurer_candidate(fun, data, checks) do
      nil ->
        {%{}, false}

      m ->
        # F-4: explicit precedence — an invalid row/record count is
        # dropped (valid_row_count/1 falls back to the other key),
        # never trusted/proof-bound in its invalid form.
        meas = m |> stringify_meas() |> drop_invalid_row_keys()

        requested =
          (checks || [])
          |> Enum.map(fn c -> if(is_map(c), do: c["metric"] || c[:metric]) end)
          |> Enum.filter(&is_binary/1)

        trusted =
          meas != %{} and
            Enum.all?(requested, fn k -> is_number(meas[k]) and measured_in_domain?(k, meas[k]) end) and
            row_keys_absent_or_valid?(meas) and not default_derived?(meas, data, checks, requested, source, fun) and
            data_sensitive?(fun, source, meas, data, checks)

        if(trusted, do: {meas, true}, else: {%{}, false})
    end
  rescue
    _ -> {%{}, false}
  end

  defp measurer_candidate(fun, data, checks) do
    result =
      case :erlang.fun_info(fun, :arity) do
        {:arity, 1} -> fun.(data)
        {:arity, 2} -> fun.(data, checks)
        _ -> :unsupported
      end

    case result do
      {:ok, m} when is_map(m) -> m
      m when is_map(m) and m != %{} -> m
      _ -> nil
    end
  end

  defp valid_row_key?(v), do: is_integer(v) and v >= 0

  defp drop_invalid_row_keys(meas) do
    Enum.reduce(["row_count", "record_count"], meas, fn k, acc ->
      if Map.has_key?(acc, k) and not valid_row_key?(acc[k]), do: Map.delete(acc, k), else: acc
    end)
  end

  defp row_keys_absent_or_valid?(meas) do
    Enum.all?(["row_count", "record_count"], fn k -> not Map.has_key?(meas, k) or valid_row_key?(meas[k]) end)
  end

  # F-4: an app-env measurer returning a constant map independent of
  # the data earns no trust — probe it with altered data and require
  # its output to change. Test-seam doubles are exempt (explicit
  # test opt-in); a probe crash/error counts as data-sensitive.
  defp data_sensitive?(_fun, :test_seam, _meas, _data, _checks), do: true

  defp data_sensitive?(fun, :app_env, meas, data, checks) when is_binary(data) and data != "" do
    # F-1: an error/nil on the probe is NOT data-sensitivity — a
    # wrapper erroring on altered data must fail closed, not earn
    # trust. The probe is a valid altered copy (extra row inside the
    # JSON array when parseable) so honest measurers can answer it.
    # F-5: randomized probe (tag + extra row) so a wrapper cannot
    # recognize the probe by fixed bytes and answer ground truth
    # only for it while clamping real data.
    probe_tag = "__data_mesh_probe_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> "__"
    # F-37: probe rows are copies of the real rows' own shape — one
    # blanked copy (moves completeness/error metrics) and one
    # aged-timestamp copy (moves freshness) — not a lone tagged row.
    old = DateTime.utc_now() |> DateTime.add(-(2 * 86_400 + :rand.uniform(3_600)), :second) |> DateTime.to_iso8601()
    ts_keys = ["at", "timestamp", "updated_at", "created_at", "time", "ts"]

    probe =
      case data_rows(data) do
        {:ok, [template | _] = rows} when is_map(template) ->
          blanked = Map.new(template, fn {k, _v} -> {k, nil} end)

          aged =
            Map.new(template, fn {k, v} ->
              if to_string(k) in ts_keys, do: {k, old}, else: {k, v}
            end)

          Jason.encode!(rows ++ [blanked, aged])

        _ ->
          data <> "\n" <> Jason.encode!(%{probe_tag => nil}) <> "\n" <> Jason.encode!(%{"id" => "probe-" <> probe_tag, "at" => old})
      end

    case measurer_candidate(fun, probe, checks) do
      nil ->
        false

      m ->
        # F-37: every *requested* non-identity quality metric must be
        # present and move — a novel metric moving while every
        # requested metric is clamped to a constant earns no trust.
        # With no requested quality metric, fall back to any
        # non-identity returned metric moving.
        probe_meas = stringify_meas(drop_invalid_row_keys(stringify_meas(m)))
        requested = (checks || []) |> Enum.map(fn c -> if(is_map(c), do: c["metric"] || c[:metric]) end) |> Enum.filter(&is_binary/1)
        requested_quality = Enum.reject(requested, &identity_metric?(&1))

        moved? = fn k -> is_number(probe_meas[k]) and probe_meas[k] != meas[k] end

        if requested_quality != [] do
          Enum.all?(requested_quality, moved?)
        else
          returned_quality = meas |> Map.keys() |> Enum.reject(&identity_metric?(&1))
          returned_quality != [] and Enum.any?(returned_quality, moved?)
        end
    end
  rescue
    _ -> false
  end

  defp data_sensitive?(_, _, _, _, _), do: true

  defp derive_measurements(_, _data, _checks), do: {%{}, false}

  # F-1: a wrapper delegating to default_measurer/2 and tweaking one
  # requested metric (or returning its superset) still derives from
  # publisher content: any non-identity requested metric equal to the
  # default measurer's value marks the whole map default-derived.
  # Identity metrics (row/record count, byte size) are excluded —
  # every honest measurer of the same bytes agrees on them.
  # @identity_metrics is defined above (with the vacuity bars).
  defp default_derived?(meas, data, checks, requested, source \\ :test_seam, fun \\ nil) do
    derived =
      case default_measurer(data, checks) do
        {:ok, dm} ->
          meas == dm or
            Enum.any?(requested, fn k ->
              not identity_metric?(k) and Map.has_key?(dm, k) and Map.has_key?(meas, k) and meas[k] == dm[k]
            end)

        _ ->
          # Fail closed for app-env measurers: when the reference
          # measurer cannot measure this data, fabricated values earn
          # no trust. Test-seam doubles may still be probed below.
          source == :app_env
      end

    derived or probe_default_derived?(fun, data, checks, requested, source)
  rescue
    _ -> source == :app_env
  end

  # A (possibly named) wrapper around default_measurer/2 evades the
  # captured-env scan and, by perturbing every non-identity metric,
  # the equality check above. Probe with clean vs dirty synthetic
  # rows: a wrapper preserving default deltas (by any offset) is
  # still default-derived, while constant test doubles (zero delta)
  # and independent measurers (different deltas) are not flagged.
  defp probe_default_derived?(fun, _data, checks, requested, source) when is_function(fun) do
    metrics = Enum.filter(requested, &(not identity_metric?(&1)))

    if metrics == [] do
      # F-4: identity-only requests have no comparable quality metric
      # to probe — an app-env measurer here is unverifiable, fail
      # closed instead of trusting honest-looking identity values.
      requested != [] and source == :app_env
    else
      # F-3/F-5: probes must not be recognizable — no c-/d- prefixes
      # (one shared random token for both), no fixed two-row shape
      # (random row counts). A probe-aware wrapper therefore cannot
      # answer ground truth only on probes while clamping real data.
      now = Continuum.iso_now()
      token = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      old = DateTime.utc_now() |> DateTime.add(-(2 * 86_400 + :rand.uniform(3_600)), :second) |> DateTime.to_iso8601()

      # F-12: probes must not be recognizable by an id/at-only keyset,
      # uniform timestamps, or a 4–7 row count — per-row jittered
      # stamps, an extra field, and a wider row-count range.
      mk_rows = fn n, at, blank_even? ->
        {:ok, base, _} = DateTime.from_iso8601(at)

        Enum.map(1..n, fn i ->
          id = if blank_even? and rem(i, 2) == 0, do: "", else: token <> "-" <> Integer.to_string(i)
          stamp = base |> DateTime.add(-:rand.uniform(1800), :second) |> DateTime.to_iso8601()
          # F-18: no "seq" (or any constant marker) field — probe
          # rows must not be recognisable by a measurer.
          %{"id" => id, "at" => stamp}
        end)
      end

      # F-36: probes are mutations of the *actual* data (same keyset,
      # row shapes and count) whenever it is JSON rows, so a wrapper
      # cannot recognise probes by row count/keyset/id shape and
      # answer ground truth only there while clamping real data.
      # Synthetic fallback uses row counts outside any narrow band.
      {:ok, now_dt, _} = DateTime.from_iso8601(now)
      {:ok, old_dt, _} = DateTime.from_iso8601(old)
      ts_keys = ["at", "timestamp", "updated_at", "created_at", "time", "ts"]

      {clean, dirty} =
        case data_rows(_data) do
          {:ok, rows} when rows != [] and Enum.all?(rows, &is_map/1) ->
            # F-40: random subset size/order and per-cell random filler/
            # blanking/jitter — never a recognisable fixed-size copy.
            cap = min(length(rows), 25)
            take_n = if cap < 2, do: cap, else: Enum.random(2..cap)
            rows = rows |> Enum.shuffle() |> Enum.take(take_n)

            clean_rows =
              Enum.map(rows, fn row ->
                Map.new(row, fn {k, v} ->
                  cond do
                    to_string(k) in ts_keys -> {k, now_dt |> DateTime.add(-:rand.uniform(900), :second) |> DateTime.to_iso8601()}
                    is_nil(v) or v == "" -> {k, Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)}
                    true -> {k, v}
                  end
                end)
              end)

            dirty_rows =
              Enum.map(rows, fn row ->
                first_key = row |> Map.keys() |> Enum.find(&(to_string(&1) not in ts_keys))
                blank? = :rand.uniform(2) == 1

                Map.new(row, fn {k, v} ->
                  cond do
                    to_string(k) in ts_keys -> {k, old_dt |> DateTime.add(-:rand.uniform(3600), :second) |> DateTime.to_iso8601()}
                    k == first_key and blank? -> {k, ""}
                    true -> {k, v}
                  end
                end)
              end)

            {Jason.encode!(clean_rows), Jason.encode!(dirty_rows)}

          _ ->
            {Jason.encode!(mk_rows.(Enum.random([2, 3, 11, 12, 15]), now, false)),
             Jason.encode!(mk_rows.(Enum.random([2, 3, 11, 12, 15]), old, true))}
        end

      with {:ok, dc} <- default_measurer(clean, checks),
           {:ok, dd} <- default_measurer(dirty, checks),
           cand_c when is_map(cand_c) <- measurer_candidate(fun, clean, checks),
           cand_d when is_map(cand_d) <- measurer_candidate(fun, dirty, checks) do
        cand_c = stringify_meas(cand_c)
        cand_d = stringify_meas(cand_d)

        # F-1: compare over every comparable non-identity metric the
        # candidate actually returns (not only requested names) — a
        # named wrapper clamping/perturbing all of them still shows.
        comparable =
          (metrics ++ Map.keys(dc)) |> Enum.uniq() |> Enum.reject(&identity_metric?(&1)) |>
            Enum.filter(fn k ->
              is_number(dc[k]) and is_number(dd[k]) and is_number(cand_c[k]) and is_number(cand_d[k])
            end)

        compared = Enum.filter(comparable, &(abs(dc[&1] - dd[&1]) > 0))

        delta_derived =
          compared != [] and
            # F-26: per-metric delta bound is the sum of both probe
            # tolerances, so offsets within ground-truth tolerance on
            # both probes (±tolerance, incl. boundary equality) can
            # never break delta_derived while passing ground truth.
            Enum.all?(compared, fn k ->
              abs((cand_c[k] - cand_d[k]) - (dc[k] - dd[k])) <=
                probe_tolerance(k, dc[k]) + probe_tolerance(k, dd[k])
            end)

        # F-1: a named app-env wrapper inverting/clamping
        # default_measurer/2 output preserves no delta, but it
        # disagrees with the known ground truth of the synthetic
        # clean/dirty probes (clean completeness is 1.0, dirty is
        # 0.5, clean freshness ~0). App-env trust requires agreeing
        # with that ground truth on every comparable metric, and
        # fails closed when no metric is comparable at all (novel
        # names the reference cannot verify) instead of passing.
        ground_truth_bad =
          source == :app_env and
            (comparable == [] or
               Enum.any?(comparable, fn k ->
                 abs(cand_c[k] - dc[k]) > probe_tolerance(k, dc[k]) or
                   abs(cand_d[k] - dd[k]) > probe_tolerance(k, dd[k])
               end))

        delta_derived or ground_truth_bad
      else
        # F-1: an app-env measurer that cannot answer the valid
        # synthetic probes (error/nil) is unverifiable — fail closed.
        _ -> source == :app_env
      end
    end
  rescue
    # F-3: raising on the synthetic probes evades the checks —
    # fail closed for app-env measurers, like the with-else branch.
    _ -> source == :app_env
  end

  defp probe_default_derived?(_, _, _, _, _), do: false

  # F-46: tolerances calibrated to probe construction — clean rows
  # are stamped within 900s and dirty rows within 3600s of their
  # anchors, and freshness is whole minutes, so an honest measurer
  # (newest-stamp or minute-boundary differences) can differ by up
  # to 15m on fresh probes and 61m on stale ones. Ratio/percent
  # values over known probe rows are deterministic rationals, so
  # they get a tight bound, not 2% of value.
  defp probe_tolerance(metric, value) do
    m = String.downcase(to_string(metric))
    v = if is_number(value), do: abs(value), else: 0.0

    cond do
      String.contains?(m, "fresh") or String.contains?(m, "stale") or
          String.contains?(m, "age") or String.contains?(m, "recency") ->
        cond do
          String.contains?(m, "second") or String.ends_with?(m, "_secs") -> 3661.0
          String.contains?(m, "hour") or String.ends_with?(m, "_hrs") -> 2.0
          String.contains?(m, "day") -> 1.0
          v <= 120 -> 16.0
          true -> 61.0
        end

      String.contains?(m, "byte") or String.contains?(m, "size") -> max(1.0, v * 0.02)
      String.contains?(m, "count") or String.contains?(m, "error") -> 1.0
      String.contains?(m, "percent") or String.ends_with?(m, "_pct") -> max(0.5, v * 0.005)
      true -> max(0.005, v * 0.005)
    end
  end

  defp stringify_meas(m), do: Map.new(m, fn {k, v} -> {to_string(k), v} end)

  defp fetch_registered_row(opts, contract_id, product, dataset, version, path) do
    case trusted_contract_fun(opts) do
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

            {digest_ok, path_ok} =
              case parse_contract_ref(ref) do
                {:ok, row_path, hex} ->
                  {sha == "sha256:" <> hex,
                   is_binary(path) and path != "" and row_path == path}

                _ ->
                  {false, false}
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

    # Only typed binding fields count: free-form evidence_refs are
    # caller-influenced and never establish binding on their own —
    # outcome_attrs/3 legitimately places the composed contract_ref
    # (which may itself begin "data-mesh/") there, so evidence_refs
    # must never override the typed fields.
    bound_present =
      Enum.any?(["episode_id", "node_id", "artefact_ref"], fn k -> outcome[k] == node_id end)

    cond do
      bound -> "evidence outcome is bound to #{outcome[bound]} via #{bound}, not #{node_id}"
      bound_present -> nil
      true -> "evidence outcome is not bound to #{node_id}"
    end
  end

  @doc "The BLOCK reason a failed certification carries: the failing checks, named."
  def block_reason(cert) do
    "quality checks failed: " <> Enum.join(cert["failing"], ", ")
  end

  # F-48: the receipt id is the LAND bearer credential, so it carries
  # 128 bits of strong randomness (16 bytes, hex), not a guessable
  # 24-bit suffix on a predictable timestamp.
  @doc "A fresh certification receipt/outcome id (`mesh-cert-<ms>-<32 hex chars, 128 bits of randomness>`)."
  def receipt_id do
    "mesh-cert-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower))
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
    # F-6: a forged cert with a non-map detail (string/list) or a
    # non-map cert must degrade to self-scored attrs, never raise
    # BadMapError on detail["..."] access.
    cert = if is_map(cert), do: cert, else: %{}
    detail = detail_map(cert)

    evidence =
      [node_id, detail["schema_sha256"], detail["data_hash"], detail["contract_ref"] || detail["contract_sha256"]]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    evidence = if evidence == [], do: ["contract:#{detail["contract_id"]}@v#{detail["contract_version"]}"], else: evidence

    # Only a certification verified against the registered contract
    # (and bound schema/data hashes) may be stamped verifier; any
    # other cert a caller hands us is self-scored.
    # F-1: the verifier stamp is never taken from the cert map's
    # flags alone — it requires a cert that is internally consistent
    # (verdict/checks/failing/detail/node/hash binding all recomputed
    # in cert_consistent?/2) *in addition to* both provenance flags.
    scorer =
      if verifier_stamp?(cert, node_id), do: @scorer_kind, else: "self"

    %{
      "outcome_id" => outcome_id,
      "episode_id" => node_id,
      "node_id" => node_id,
      "artefact_ref" => node_id,
      "scorer_kind" => scorer,
      "scorer_id" => @scorer_id,
      "verdict" => cert["verdict"],
      "evidence_refs" => evidence,
      "scored_at" => valid_scored_at(cert),
      "supersedes" => nil
    }
  end

  defp verifier_stamp?(cert, node_id) do
    detail = detail_map(cert)

    proof_valid?(cert) and cert_consistent?(cert, node_id) and
      detail["contract_verified"] == true and detail["measurements_trusted"] == true
  end

  # Recompute every claim a forged cert could make: tool/outcome,
  # verdict vs per-check results, failing list, detail checks copy,
  # the mandatory schema/data/contract-registered checks, 64-hex
  # hash formats, and product/dataset/node binding to the target.
  defp cert_consistent?(cert, node_id) do
    checks = cert["checks"]
    detail = detail_map(cert)
    checks = if is_list(checks), do: checks, else: []
    all_maps = checks != [] and Enum.all?(checks, &is_map/1)
    failing = for c <- checks, is_map(c) and c["result"] == "fail", do: c["name"]

    # F-51: certify/1 appends synthetic failures that are not per-check
    # results; recompute them exactly as certify/1 derives the verdict
    # (vacuous first, then untrusted) so a legitimately minted fail cert
    # whose only failure is synthetic can be consistent.
    mandatory = ["schema-hash", "data-hash", "contract-registered"]

    # Drop only the first occurrence of each mandatory name (the
    # mandatory entries certify/2 prepends); a contract check sharing
    # a mandatory name remains a contract entry.
    contract_check_entries =
      Enum.reduce(mandatory, checks, fn name, acc ->
        case Enum.find_index(acc, &(is_map(&1) and &1["name"] == name)) do
          nil -> acc
          idx -> List.delete_at(acc, idx)
        end
      end)

    synthetic =
      []
      |> then(fn acc ->
        if Enum.any?(contract_check_entries, &vacuous_check?/1),
          do: acc ++ ["vacuous-contract-check"],
          else: acc
      end)
      |> then(fn acc ->
        if permissive_contract?(contract_check_entries) and detail["contract_approval_accepted"] != true,
          do: acc ++ ["permissive-contract-check"],
          else: acc
      end)
      |> then(fn acc ->
        # F-55: mirror certify/1 exactly — checks_source is a
        # non-empty list iff there is a real (non-placeholder)
        # contract entry; append whenever not trusted then.
        untrusted? =
          detail["measurements_trusted"] != true and
            Enum.any?(contract_check_entries, &(is_map(&1) and &1["name"] != "contract-checks"))

        if untrusted?, do: acc ++ ["measurements-untrusted"], else: acc
      end)

    expected_failing = failing ++ synthetic
    names = Enum.map(checks, fn c -> if is_map(c), do: c["name"] end)
    # First occurrence wins: mandatory checks are prepended, so a
    # contract check reusing a mandatory name cannot overwrite them.
    by_name =
      Enum.reduce(checks, %{}, fn
        %{} = c, acc -> Map.put_new(acc, c["name"], c)
        _, acc -> acc
      end)
    registered_pass = match?(%{"result" => "pass"}, by_name["contract-registered"])

    hash_ok = fn v, required ->
      (is_binary(v) and Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, v)) or (not required and is_nil(v))
    end

    pass = cert["verdict"] == "pass"
    hashes_ok = Enum.all?(["schema_sha256", "data_hash", "contract_sha256"], &hash_ok.(detail[&1], pass))
    row_count_ok = is_nil(detail["row_count"]) or (is_integer(detail["row_count"]) and detail["row_count"] >= 0)
    {product, dataset} = node_product_dataset(node_id)

    node_ok =
      is_binary(node_id) and is_binary(product) and detail["node_id"] == node_id and
        detail["product_id"] == product and detail["dataset"] == dataset

    mandatory_shapes = %{"schema-hash" => {"schema_sha256", "present"}, "data-hash" => {"data_sha256", "present"}, "contract-registered" => {"contract_sha256", "registered"}}

    mandatory_indices =
      Enum.reduce(mandatory_shapes, MapSet.new(), fn {name, {metric, op}}, acc ->
        case Enum.find_index(checks, &(is_map(&1) and &1["name"] == name and &1["metric"] == metric and &1["op"] == op and is_nil(&1["threshold"]))) do
          nil -> acc
          idx -> MapSet.put(acc, idx)
        end
      end)

    mandatory_ok =
      match?(%{"result" => r, "measured" => m} when r in ["pass", "fail"], by_name["schema-hash"]) and
        by_name["schema-hash"]["measured"] == detail["schema_sha256"] and
        by_name["schema-hash"]["metric"] == "schema_sha256" and by_name["schema-hash"]["op"] == "present" and is_nil(by_name["schema-hash"]["threshold"]) and
        by_name["data-hash"]["measured"] == detail["data_hash"] and
        by_name["data-hash"]["metric"] == "data_sha256" and by_name["data-hash"]["op"] == "present" and is_nil(by_name["data-hash"]["threshold"]) and
        by_name["contract-registered"]["measured"] == detail["contract_sha256"] and
        by_name["contract-registered"]["metric"] == "contract_sha256" and by_name["contract-registered"]["op"] == "registered" and is_nil(by_name["contract-registered"]["threshold"]) and
        map_size(mandatory_indices) == 3

    contract_checks_ok =
      checks
      |> Enum.with_index()
      |> Enum.all?(fn {c, idx} ->
        cond do
          idx in mandatory_indices ->
            c["result"] in ["pass", "fail"]

          true ->
            # F-47: mirror evaluate_check/2 exactly — an unmeasured /
            # out-of-domain / non-number value is a legitimate "fail"
            # (e.g. the measurements-untrusted path), never inconsistent.
            pass? =
              is_number(c["measured"]) and is_number(c["threshold"]) and
                measured_in_domain?(c["metric"], c["measured"]) and
                compare(c["op"], c["measured"], c["threshold"])

            is_map(c) and is_binary(c["name"]) and c["name"] != "" and
              c["result"] == if(pass?, do: "pass", else: "fail")
        end
      end)

    is_list(cert["checks"]) and all_maps and cert["tool"] == @tool and
      cert["verdict"] in ["pass", "fail"] and cert["outcome"] == cert["verdict"] and
      pass == (expected_failing == []) and is_list(cert["failing"]) and expected_failing == cert["failing"] and
      detail["checks"] == cert["checks"] and mandatory_ok and contract_checks_ok and
      "schema-hash" in names and "data-hash" in names and "contract-registered" in names and
      (detail["contract_verified"] != true or registered_pass) and hashes_ok and node_ok and
      row_count_ok and parse_iso(cert["at"]) != :error and parse_iso(detail["certified_at"]) != :error
  rescue
    _ -> false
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
  defp safe_encode_detail(term) do
    case Jason.encode(term) do
      {:ok, json} -> {:ok, json}
      {:error, _} -> {:error, :unencodable_receipt_detail}
    end
  rescue
    _ -> {:error, :unencodable_receipt_detail}
  end

  defp detail_map(cert) when is_map(cert), do: if(is_map(cert["detail"]), do: cert["detail"], else: %{})
  defp detail_map(_cert), do: %{}

  defp receipt_detail_candidate(cert) when is_map(cert) do
    detail = if is_map(cert["detail"]), do: cert["detail"], else: %{}
    Map.put(detail, "_proof", cert["_proof"])
  end

  defp receipt_detail_candidate(_cert), do: %{}

  def seed_evidence(receipt_id, cert, node_id) do
    case safe_encode_detail(receipt_detail_candidate(cert)) do
      {:ok, _json} -> seed_evidence_checked(receipt_id, cert, node_id)
      {:error, _} = error -> error
    end
  end

  defp seed_evidence_checked(receipt_id, cert, node_id) do
    # F-53: disabled plane without explicit test opt-in never mints
    # verifier-stamped evidence.
    if not Ledger.enabled?() and not test_seams_allowed?() do
      {:error, "data-mesh ledger plane is disabled: seeding evidence requires the enabled plane or explicit test seams"}
    else
    if Ledger.enabled?() do
      # F-1: provenance is recomputed from the registry at write
      # time — contract_verified is replaced by a fresh lookup for
      # the node-derived product/dataset, so a forged cert map
      # claiming verified=true is downgraded to self-scored here.
      # F-36: capture pre-recompute provenance; if recompute flips
      # contract_verified the original proof (bound to the old value)
      # must not carry over — clear it so the stamp downgrades.
      cert = if is_map(cert), do: cert, else: %{}
      orig_verified = detail_map(cert)["contract_verified"]
      orig_proof_valid = proof_valid?(cert)
      cert = recompute_contract_verified(cert, node_id)

      cert =
        if detail_map(cert)["contract_verified"] == orig_verified and orig_proof_valid,
          do: cert,
          else: Map.put(cert, "_proof", "")

      # F-70: a true->false flip must downgrade the stored checks/
      # verdict too, so the receipt never carries pass checks beside
      # a cleared proof / self-scored outcome.
      cert =
        if orig_verified == true and detail_map(cert)["contract_verified"] == false,
          do: downgrade_unregistered(cert),
          else: cert

      # F-2: carry the certify proof into the stored receipt detail
      # so ledger readers can re-validate provenance offline.
      receipt_detail = Map.put(detail_map(cert), "_proof", cert["_proof"])

      # F-4: re-encode AFTER downgrade (detail["checks"] is now the
      # top-level cert checks, which may carry tuples/pids the
      # pre-check never saw) — unencodable returns {:error,_}.
      case safe_encode_detail(receipt_detail) do
        {:error, _} = error -> error
        {:ok, receipt_json} ->
      with {:ok, validated} <- Outcome.validate(outcome_attrs(cert, receipt_id, node_id)),
           :ok <- Store.ensure_tables(),
           {:ok, _seeded} <-
             Driver.seed_receipt(receipt_id, @tool, cert["outcome"], receipt_json, node_id) do
        case Store.insert_outcome(validated) do
          :ok -> :ok
          {:error, _} = error -> _ = revoke_evidence(receipt_id); error
        end
      else
        {:error, reasons} when is_list(reasons) -> {:error, reasons}
        {:error, _} = error -> error
      end
      end
    else
      :ok
    end
    end
  end

  defp downgrade_unregistered(cert) do
    cert = if is_map(cert), do: cert, else: %{}
    # F-1: Map.put (never %{c | _}), so a forged contract-registered
    # check lacking "result" downgrades instead of raising KeyError.
    checks =
      Enum.map(if(is_list(cert["checks"]), do: cert["checks"], else: []), fn c ->
        if is_map(c) and c["name"] == "contract-registered", do: Map.put(c, "result", "fail"), else: c
      end)

    synthetic =
      Enum.filter(if(is_list(cert["failing"]), do: cert["failing"], else: []), &(&1 in ["vacuous-contract-check", "permissive-contract-check", "measurements-untrusted"]))
    failing = (for c <- checks, is_map(c) and c["result"] == "fail", do: c["name"]) ++ synthetic
    verdict = if failing == [], do: "pass", else: "fail"
    cert = if is_map(cert), do: cert, else: %{}
    detail = Map.put(detail_map(cert), "checks", checks)

    cert
    |> Map.put("checks", checks)
    |> Map.put("detail", detail)
    |> Map.put("failing", failing)
    |> Map.put("verdict", verdict)
    |> Map.put("outcome", verdict)
  end

  # F-1 write-time recompute: replace detail["contract_verified"]
  # with a fresh registry lookup bound to the node-derived
  # product/dataset (never caller-chosen values, F-2).
  defp recompute_contract_verified(cert, node_id) do
    cert = if is_map(cert), do: cert, else: %{}
    detail = detail_map(cert)
    {product, dataset} = node_product_dataset(node_id)

    # F-1: only binaries are coerced — a forged map/tuple/list digest
    # or ref downgrades to verified=false instead of raising
    # Protocol.UndefinedError from to_string/1 on the live plane.
    expected_hex =
      if is_binary(detail["contract_sha256"]) and is_binary(detail["contract_ref"]) do
        detail["contract_sha256"] |> String.replace_prefix("sha256:", "") |> String.downcase()
      else
        ""
      end

    verified =
      with true <- is_binary(product) and is_binary(dataset) and is_binary(detail["contract_id"]),
           true <- is_binary(detail["contract_version"]) or is_integer(detail["contract_version"]),
           {:ok, path, hex} <- parse_contract_ref(if(is_binary(detail["contract_ref"]), do: detail["contract_ref"], else: "")),
           true <- hex == expected_hex and Regex.match?(~r/\A[0-9a-f]{64}\z/, expected_hex),
           true <-
             verify_registered_contract(
               [],
               detail["contract_id"],
               detail["contract_version"],
               "sha256:" <> expected_hex,
               product,
               dataset,
               path
             ),
           true <- detail["node_id"] == node_id and detail["product_id"] == product and detail["dataset"] == dataset do
        true
      else
        _ -> false
      end

    Map.put(cert, "detail", Map.put(detail, "contract_verified", verified))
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

  @doc "Delete only the outcome row (consumes the replayable credential; the receipt may still resolve for the Driver pre-check)."
  def revoke_outcome(receipt_id) do
    if Ledger.enabled?() do
      Ledger.exec("DELETE FROM continuum_outcomes WHERE outcome_id = '#{Ledger.esc(to_string(receipt_id))}'")
    else
      :ok
    end
  rescue
    _ -> {:error, :revoke_failed}
  end

  @doc "Delete only the receipt row (cleanup after the outcome is consumed and the node has landed)."
  def revoke_receipt(receipt_id) do
    if Ledger.enabled?() do
      Ledger.exec("DELETE FROM continuum_receipts WHERE receipt_id = '#{Ledger.esc(to_string(receipt_id))}'")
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
    # F-8: caller guard seams are honoured only on the plane-disabled
    # conformance path; live, resolution always hits the ledger.
    resolve_fun =
      if(seams_allowed?(), do: Keyword.get(opts, :resolve_fun, &Ledger.resolve_evidence/1), else: &Ledger.resolve_evidence/1)
    # F-29: caller :at is a disabled-plane seam only; live land uses now.
    at = if(seams_allowed?(), do: Keyword.get(opts, :at, Continuum.iso_now()), else: Continuum.iso_now())

    cond do
      not OmegaHost.DataMesh.release_node?(node_id) ->
        {:refused, "only release nodes LAND in the data mesh (#{node_id})", machine}

      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref", machine}

      resolve_fun.(evidence_ref) == :unresolvable ->
        # F-22: unresolvable refs consume parseable evidence like
        # bound/guard refusals, so a real outcome whose receipt was
        # deleted cannot be replayed/probed alive via another ref.
        refuse_consuming(evidence_ref, opts, "evidence ref does not resolve", machine)

      Machine.state(machine) != "active" ->
        # F-65: a non-landable machine refuses before any consuming
        # check, so its evidence stays retryable after RESUME/ACTIVATE.
        {:refused, "machine refused LAND in state #{Machine.state(machine)}", machine}

      true ->
        # F-30: bound check first (same order as the live facade),
        # then LandGuard; either refusal consumes the single-use
        # evidence (checked). A non-landable machine state refuses
        # BEFORE consumption so the attempt stays retryable (F-28).
        case bound_mismatch(evidence_ref, node_id, opts) do
          nil ->
            case LandGuard.check(node_id, evidence_ref, guard_opts(opts)) do
              :ok ->
                if Machine.state(machine) != "active" do
                  {:refused, "machine refused LAND in state #{Machine.state(machine)}", machine}
                else
                  # F-24/F-28: consume before Machine.send only after
                  # every pre-check (incl. landable state) passed, so
                  # the send cannot refuse with evidence destroyed.
                  case consume_evidence(evidence_ref, opts) do
                    :ok ->
                      case Machine.send(machine, %{"type" => "LAND", "evidenceRef" => evidence_ref, "at" => at}) do
                        {:ok, landed, record} -> {:ok, landed, record}
                        :refused -> {:refused, "machine refused LAND in state #{Machine.state(machine)}", machine}
                      end

                    {:error, _} = e ->
                      {:error, e, machine}
                  end
                end

              {:refused, why} ->
                refuse_consuming(evidence_ref, opts, why, machine)
            end

          why ->
            refuse_consuming(evidence_ref, opts, why, machine)
        end
    end
  end

  # F-1/F-6: single-use consumption after a successful LAND — the
  # default revoke is always applied (plane-disabled it is a no-op
  # :ok), and a revoke failure is never silently discarded.
  defp consume_evidence(evidence_ref, opts) do
    fun =
      if seams_allowed?(),
        do: Keyword.get(opts, :revoke_fun, &revoke_evidence/1),
        else: &revoke_evidence/1

    case LandGuard.outcome_id_from_ref(evidence_ref) do
      id when is_binary(id) -> revoke_checked(fun, id)
      _ -> {:error, :revoke_failed}
    end
  end

  # F-30: a guard/binding refusal consumes single-use evidence;
  # a consume failure surfaces as an error, never a silent refusal.
  defp refuse_consuming(evidence_ref, opts, why, machine) do
    if LandGuard.outcome_id_from_ref(evidence_ref) == nil do
      {:refused, why, machine}
    else
      case consume_evidence(evidence_ref, opts) do
        :ok -> {:refused, why, machine}
        {:error, _} = e -> {:error, e, machine}
      end
    end
  end

  @doc """
  nil when `outcome`'s cited data/schema hashes match the expected
  hashes (from `opts[:expected_data_hash]`/`[:expected_schema_hash]`
  or computed from `opts[:data_content]`/`[:schema_content]`), else
  a refusal reason — a pass minted for one candidate cannot land
  different content (F-6). No expected hash supplied: no comparison.
  """
  def outcome_hash_mismatch(outcome, opts) do
    refs = outcome["evidence_refs"] || []
    refs = if is_list(refs), do: Enum.map(refs, &normalize_hash/1), else: []

    expected = [
      {"data_hash", :expected_data_hash, :data_content},
      {"schema_hash", :expected_schema_hash, :schema_content}
    ]

    Enum.find_value(expected, fn {label, exp_key, content_key} ->
      cited = outcome[label] || outcome[String.replace(label, "_hash", "_sha256")]

      case expected_hash_status(opts, exp_key, content_key) do
        :invalid ->
          "evidence outcome is not bound to the expected #{label}: supplied expected hash/content is invalid"

        :absent ->
          nil

        {:ok, exp} ->
          # F-11: a present cited hash that disagrees refuses even if the
          # expected hash appears somewhere in evidence_refs.
          if (is_binary(cited) and normalize_hash(cited) != exp) or exp not in refs do
            "evidence outcome is not bound to the expected #{label} #{exp}"
          end
      end
    end)
  end

  def missing_expected_hash(opts) do
    case {expected_hash_status(opts, :expected_data_hash, :data_content),
          expected_hash_status(opts, :expected_schema_hash, :schema_content)} do
      {{:ok, _}, {:ok, _}} ->
        nil

      {:invalid, _} ->
        "expected_data_hash must be a sha256 hash string to bind LAND evidence"

      {_, :invalid} ->
        "expected_schema_hash must be a sha256 hash string to bind LAND evidence"

      _ ->
        "expected data_hash and schema_hash (or content) are required to bind LAND evidence to the content being released"
    end
  end

  # {:ok, normalized} | :absent | :invalid — a present-but-invalid
  # expected hash/content is never silently treated as absent (F-18).
  def expected_hash_status(opts, exp_key, content_key) do
    cond do
      opt_present?(opts, exp_key) ->
        case normalize_hash(opt_value(opts, exp_key)) do
          h when is_binary(h) -> if valid_hash_string?(h), do: {:ok, h}, else: :invalid
          _ -> :invalid
        end

      opt_present?(opts, content_key) ->
        case opt_value(opts, content_key) do
          c when is_binary(c) and c != "" -> {:ok, hash_or_nil(c)}
          _ -> :invalid
        end

      true ->
        :absent
    end
  end

  def opt_present?(opts, key) when is_list(opts), do: Keyword.has_key?(opts, key)
  def opt_present?(opts, key) when is_map(opts), do: Map.has_key?(opts, key)
  def opt_present?(_, _), do: false

  def opt_value(opts, key) when is_list(opts) or is_map(opts), do: opts[key]
  def opt_value(_, _), do: nil

  def valid_hash_string?(value) when is_binary(value) do
    case normalize_hash(value) do
      "sha256:" <> hex -> Regex.match?(~r/\A[0-9a-fA-F]{64}\z/, hex)
      _ -> false
    end
  end

  def valid_hash_string?(_), do: false

  def outcome_verdict_mismatch(outcome) do
    cond do
      outcome["verdict"] != "pass" -> "evidence outcome verdict is not pass"
      outcome["scorer_kind"] not in ["verifier", "gate"] -> "evidence outcome scorer_kind is not verifier/gate"
      true -> nil
    end
  end

  @doc """
  nil when `outcome` is fresh at `opts[:at]` (default now) within
  `opts[:evidence_ttl_seconds]` (default 3600s) of its `scored_at`,
  else an expiry refusal. Absent/unparseable timestamps: no expiry
  claim is made (the binding checks still apply) (F-6).
  """
  def outcome_expired(outcome, opts \\ []) do
    ttl = effective_ttl(opts)
    # F-29/F-41: caller :at honoured only on the disabled plane;
    # structs/DateTimes parse directly (no to_string coercion).
    at = if(seams_allowed?(), do: Keyword.get(opts, :at, Continuum.iso_now()), else: Continuum.iso_now())

    with {:ok, scored, _} <- parse_iso(outcome["scored_at"]),
         {:ok, now, _} <- parse_iso(at) do
      diff = DateTime.diff(now, scored, :second)

      cond do
        # F-7: far-future scored_at (beyond a 48h clock-skew
        # allowance) never expires on its own terms — refuse it.
        diff < -172_800 ->
          "evidence outcome scored_at #{outcome["scored_at"]} is in the future"

        diff > ttl ->
          "evidence outcome expired (scored_at #{outcome["scored_at"]}, ttl #{ttl}s)"

        true ->
          nil
      end
    else
      _ -> "evidence outcome expired: scored_at is missing or unparseable"
    end
  rescue
    _ -> "evidence outcome expired: scored_at could not be verified"
  end

  # Caller-supplied TTL is capped at the default maximum: an
  # arbitrarily large TTL must never disable expiry (F-21). A
  # trusted app-env ceiling may only lower/raise within 1..86400
  # via :data_mesh_evidence_ttl_seconds handled by cap below.
  defp effective_ttl(opts) do
    max_ttl = trusted_ttl_cap()
    # F-6: caller TTL is honoured on every plane but capped at the
    # trusted ceiling, so it can only tighten (or reach) expiry —
    # never disable it. Requested 0/invalid falls back to the cap.
    requested = Keyword.get(opts, :evidence_ttl_seconds, max_ttl)
    if is_integer(requested) and requested >= 1, do: min(requested, max_ttl), else: max_ttl
  end

  defp trusted_ttl_cap do
    case Application.get_env(:omega_host, :data_mesh_evidence_ttl_seconds) do
      n when is_integer(n) and n >= 1 and n <= 86_400 -> n
      _ -> 3600
    end
  end

  defp valid_scored_at(cert) when is_map(cert) do
    detail = detail_map(cert)

    cond do
      seams_allowed?() ->
        case parse_iso(cert["at"]) do
          {:ok, _, _} -> cert["at"]
          _ -> Continuum.iso_now()
        end

      proof_valid?(cert) ->
        case parse_iso(detail["certified_at"]) do
          {:ok, dt, _} -> DateTime.to_iso8601(dt)
          _ -> Continuum.iso_now()
        end

      true ->
        Continuum.iso_now()
    end
  end

  defp valid_scored_at(_), do: Continuum.iso_now()

  defp parse_iso(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> {:ok, dt, 0}
      _ -> :error
    end
  end

  defp parse_iso(%DateTime{} = dt), do: {:ok, dt, 0}

  defp parse_iso(%NaiveDateTime{} = ndt) do
    case DateTime.from_naive(ndt, "Etc/UTC") do
      {:ok, dt} -> {:ok, dt, 0}
      _ -> :error
    end
  end

  defp parse_iso(_), do: :error

  defp guard_opts(opts) do
    # F-8: live, LandGuard always uses the production Store lookups.
    if seams_allowed?() do
      []
      |> maybe_put(:policy_fun, Keyword.get(opts, :policy_fun))
      |> maybe_put(:outcome_fun, Keyword.get(opts, :outcome_fun))
    else
      []
    end
  end

  defp maybe_put(keywords, _key, nil), do: keywords
  defp maybe_put(keywords, key, fun), do: Keyword.put(keywords, key, fun)

  # Fail-closed binding check (F-1/F-6/F-8): mesh releases always
  # require a bound verifier/gate pass outcome, whatever the graph
  # policy — a bare receipt never lands a release.
  defp bound_mismatch(evidence_ref, node_id, opts) do
    outcome_fun =
      if seams_allowed?(), do: Keyword.get(opts, :outcome_fun, &Store.fetch_outcome/1), else: &Store.fetch_outcome/1

    case LandGuard.outcome_id_from_ref(evidence_ref) do
      nil ->
        "evidence ref does not name an outcome bound to #{node_id}"

      id ->
        case outcome_fun.(id) do
          {:ok, outcome} ->
            # F-14: content binding is mandatory in the pure path too.
            missing_expected_hash(opts) || outcome_binding_mismatch(outcome, node_id) ||
              outcome_verdict_mismatch(outcome) || outcome_hash_mismatch(outcome, opts) ||
              outcome_expired(outcome, opts)

          _ ->
            "evidence outcome #{id} could not be verified as bound to #{node_id}"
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

    # F-30: outside the pure test seams, the pure path requires the
    # same land credential as the live facade — holding a machine
    # alone never lands.
    cond do
      not seams_allowed?() and not land_token_ok?(opts) ->
        {:refused, "land authorization required: a land credential is required to certify and land a data-mesh release", machine}

      not OmegaHost.DataMesh.release_node?(node_id) ->
        {:refused, "only release nodes are certified and landed in the data mesh (#{node_id})", machine}

      true ->
      cert = certify(input, Keyword.put(opts, :node_id, node_id))
      receipt_id = receipt_id()
      ref = evidence_ref(receipt_id)
      # F-8: opts are sanitized before land/3 — caller guard seams
      # never reach the guard live; the expected hashes are forced
      # from the certification just computed (F-6), never caller-set.
      default_seed = fn id, c -> seed_evidence(id, c, node_id) end
      default_revoke = &revoke_evidence/1
      seed_fun = if(seams_allowed?(), do: Keyword.get(opts, :seed_fun, default_seed), else: default_seed)
      revoke_fun = if(seams_allowed?(), do: Keyword.get(opts, :revoke_fun, default_revoke), else: default_revoke)

      # F-40: expected hashes derive independently from caller opts /
      # input content hashes — never copied from the cert just minted.
      # F-7: present-but-empty content derives a present-but-invalid
      # expected hash ("" sentinel, kept by drop_absent_expected/3 as
      # :invalid) — never silently absent when content was supplied.
      expected_data =
        cond do
          opt_present?(opts, :expected_data_hash) -> opts[:expected_data_hash]
          is_map(input) and Map.has_key?(input, "data_content") -> hash_or_nil(input["data_content"]) || ""
          true -> nil
        end

      expected_schema =
        cond do
          opt_present?(opts, :expected_schema_hash) -> opts[:expected_schema_hash]
          is_map(input) and Map.has_key?(input, "schema_content") -> hash_or_nil(input["schema_content"]) || ""
          true -> nil
        end

      land_opts =
        if seams_allowed?() do
          Keyword.take(opts, [:resolve_fun, :policy_fun, :outcome_fun, :revoke_fun, :at, :evidence_ttl_seconds])
        else
          # F-6: same opt surface as DataMesh.certify_and_land/3 —
          # guard seams are forced to the trusted defaults, but the
          # (capped) evidence TTL is forwarded, never silently dropped.
          [revoke_fun: default_revoke] ++ Keyword.take(opts, [:evidence_ttl_seconds])
        end
        # F-8: put the expected key only when a source was present
        # (opts or input content); absent sources omit the key
        # entirely instead of merging nil, on both seam paths.
        |> maybe_put_expected(opts, input, :expected_data_hash, "data_content", expected_data)
        |> maybe_put_expected(opts, input, :expected_schema_hash, "schema_content", expected_schema)

      case seed_fun.(receipt_id, cert) do
        :ok ->
          if cert["verdict"] == "pass" do
            case land(machine, ref, land_opts) do
              {:ok, landed, record} ->
                {:ok, landed, %{"record" => record, "evidence_ref" => ref, "certification" => cert}}

              {:refused, why, unchanged} ->
                case revoke_checked(revoke_fun, receipt_id) do
                  :ok -> {:refused, why, unchanged}
                  {:error, _} = e -> {:error, e, unchanged}
                end

              {:error, _why, unchanged} = error ->
                error
            end
          else
            block = %{"type" => "BLOCK", "reason" => block_reason(cert), "at" => cert["at"]}

            case Machine.send(machine, block) do
              {:ok, held, record} ->
                # F-23: fail evidence is consumed, never left resolvable.
                case revoke_checked(revoke_fun, receipt_id) do
                  :ok -> {:blocked, held, %{"record" => record, "certification" => cert}}
                  {:error, _} = e -> {:error, e, held}
                end

              :refused ->
                case revoke_checked(revoke_fun, receipt_id) do
                  :ok -> {:refused, "machine refused BLOCK in state #{Machine.state(machine)}", machine}
                  {:error, _} = e -> {:error, e, machine}
                end
            end
          end

        {:error, reason} ->
          case revoke_checked(revoke_fun, receipt_id) do
            :ok -> {:error, reason, machine}
            {:error, _} -> {:error, {:seed_and_revoke_failed, reason}, machine}
          end
    end
  end
  end

  defp maybe_put_expected(land_opts, opts, input, key, content_key, derived) do
    if opt_present?(opts, key) or (is_map(input) and Map.has_key?(input, content_key)),
      do: Keyword.put(land_opts, key, derived),
      else: Keyword.delete(land_opts, key)
  end

  defp drop_absent_expected(land_opts, opts, key) do
    if opt_present?(opts, key) or not is_nil(land_opts[key]),
      do: land_opts,
      else: Keyword.delete(land_opts, key)
  end

  defp revoke_checked(revoke_fun, receipt_id) do
    case revoke_fun.(receipt_id) do
      :ok -> :ok
      {:error, _} = e -> e
      _ -> {:error, :revoke_failed}
    end
  rescue
    _ -> {:error, :revoke_failed}
  end
end
