defmodule OmegaHost.DataMesh do
  @moduledoc """
  The Data Mesh Continuum (W1 design, built in W3): a domain layer
  on the existing continuum kernel. It adds **no state and no
  event** — the travellers (data products, datasets, schema
  versions, quality contracts, releases) move through the kernel's
  five states on its nine events, driven through
  `OmegaHost.Continuum.Driver` under the SPEC §6 discipline, exactly
  like every other continuum in this host.

  ## Shape

  One graph per data product: graph id `data-mesh/<product>`, node
  ids `<graph>/<node>` in the design's shapes —

    * `product`   — `data-mesh/<product>/product`
    * `dataset`   — `data-mesh/<product>/dataset-<name>`
    * `schema`    — `data-mesh/<product>/schema-<dataset>-v<n>`
    * `contract`  — `data-mesh/<product>/contract-<dataset>-v<n>`
    * `release`   — `data-mesh/<product>/release-<dataset>-v<n>`

  Node type is carried in the node id and in the registry row
  (`OmegaHost.DataMesh.Registry`), and in the machine context's
  existing `title` (see `node_spec/3`) — the kernel context shape is
  unchanged, and no kernel module is modified.

  One host convention shapes the wiring: `Continuum.graph_of/1`
  takes a node id's **first segment** as its ledger graph key, so
  every mesh node carries the ledger graph key `data-mesh`, and the
  mesh's outcome-typed evidence policy is declared on that key as
  well as on each product graph — that is what makes the *default*
  `OmegaHost.Learning.LandGuard` lookup (the one the harness's own
  LAND path uses) enforce the policy for every mesh node. The
  product graph remains the mesh's conformance scope: the
  `data-mesh/` prefix.

  ## Rules the layer enforces

    * **Only `release` nodes LAND** (`land/3`, `certify_and_land/3`
      refuse any other node type before any guard runs). A product
      or dataset is landed *by* its release, citing the same
      receipt — it never LANDs itself. `land/2` is a deprecated
      always-refusing stub (see its doc): it forwards no content
      binding, so it can never succeed — use `land/3`.
    * **Quality failure is a BLOCK**, never a state: a failed
      certification holds the release (origin recorded), and the
      release is RESUMEd, re-certified and landed once fixed.
    * **Landed versions are immutable**: no event exits `landed`
      (kernel), and a correction is a new version node
      (`schema_node/3` / `release_node/3` at `v<n+1>`) — the landed
      node's history is never reopened.
    * **LAND evidence is outcome-typed** (design §4, proposed K11):
      mesh graphs are born `evidence_policy: "outcome-typed"`, so a
      release lands only on a certifier-written outcome with
      `verdict = pass` and `scorer_kind ∈ {verifier, gate}`.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Driver, Ledger, Machine}
  alias OmegaHost.DataMesh.{Certifier, Registry}
  alias OmegaHost.Learning.{LandGuard, Store}

  @host_graph "data-mesh"
  @evidence_policy "outcome-typed"
  @node_types ~w(product dataset schema contract release)

  # ------------------------------------------------------------------
  # Identity: graph + node constructors (design §1.1)

  @doc "The product's graph id: `data-mesh/<product>`."
  def graph_id(product), do: @host_graph <> "/" <> valid_segment!(product, "product")

  @doc "The host ledger graph key every mesh node carries (`Continuum.graph_of/1`)."
  def host_graph, do: @host_graph

  @doc "The evidence policy mesh graphs are born with (design §4)."
  def evidence_policy, do: @evidence_policy

  @doc "The five mesh node types."
  def node_types, do: @node_types

  def product_node(product), do: graph_id(product) <> "/product"

  def dataset_node(product, name),
    do: graph_id(product) <> "/dataset-" <> valid_segment!(name, "dataset")

  def schema_node(product, dataset, version),
    do: graph_id(product) <> "/schema-" <> valid_segment!(dataset, "dataset") <> "-v" <> valid_version!(version)

  def contract_node(product, dataset, version),
    do: graph_id(product) <> "/contract-" <> valid_segment!(dataset, "dataset") <> "-v" <> valid_version!(version)

  def release_node(product, dataset, version),
    do: graph_id(product) <> "/release-" <> valid_segment!(dataset, "dataset") <> "-v" <> valid_version!(version)

  defp valid_version!(version) when is_integer(version) and version >= 1, do: Integer.to_string(version)

  defp valid_version!(version) do
    raise ArgumentError, "invalid version #{inspect(version)}: must be a positive integer"
  end

  # A path segment (product, dataset name) must be one non-empty
  # segment: a `/` or an empty value would smuggle extra segments
  # into the composed id and forge another node's type/product.
  # F-13: same strictness as Registry.valid_segment!/2 — whitespace,
  # quotes, SQL metachars and ".." are refused at construction too.
  defp valid_segment!(segment, label) when is_binary(segment) and segment != "" do
    if String.contains?(segment, "/") or segment in [".", ".."] or
         String.contains?(segment, "..") or
         not Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, segment) do
      raise ArgumentError,
            "invalid #{label} segment #{inspect(segment)}: must be a single segment without \"/\", whitespace, quotes, SQL metachars or \"..\""
    end

    segment
  end

  defp valid_segment!(segment, label) do
    raise ArgumentError, "invalid #{label} segment #{inspect(segment)}: must be a non-empty string"
  end

  @doc "The product a mesh node id belongs to (its graph's second segment), or nil."
  def product_of(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      [@host_graph, product, _node] when product != "" ->
        if valid_dataset_segment?(product), do: product, else: nil

      _ ->
        nil
    end
  end

  def product_of(_node_id), do: nil

  @doc "The mesh node type a node id names (`product|dataset|schema|contract|release`), or nil."
  def node_type(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      [@host_graph, product, leaf] when product != "" and leaf != "" ->
        if valid_dataset_segment?(product), do: leaf_type(leaf), else: nil

      _ ->
        nil
    end
  end

  def node_type(_node_id), do: nil

  # Versioned leaves must carry the documented `-v<n>` suffix with a
  # positive, canonical version — the only shape the constructors emit.
  # F-60: single shared parser — dataset segment must satisfy the
  # constructor alphabet; version parses from the final -v<n> (greedy).
  def valid_dataset_segment?(s) when is_binary(s) and s != "" do
    not String.contains?(s, "/") and s not in [".", ".."] and not String.contains?(s, "..") and
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, s)
  end

  def valid_dataset_segment?(_), do: false

  def parse_versioned_leaf(leaf, prefix) when is_binary(leaf) and is_binary(prefix) do
    case Regex.run(~r/\A#{Regex.escape(prefix)}-(.+)-v([1-9][0-9]*)\z/, leaf) do
      [_, dataset, version] -> if(valid_dataset_segment?(dataset), do: {dataset, version})
      _ -> nil
    end
  end

  def parse_versioned_leaf(_, _), do: nil

  @doc "Shared release parser: `{product, dataset, version}` (integer version) or nil (F-60/F-78)."
  def release_node_parts(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      [@host_graph, product, leaf] when product != "" ->
        case parse_versioned_leaf(leaf, "release") do
          {dataset, version} ->
            if valid_dataset_segment?(product), do: {product, dataset, String.to_integer(version)}

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  def release_node_parts(_), do: nil

  defp leaf_type(leaf) do
    cond do
      leaf == "product" -> "product"
      true -> leaf_type_rest(leaf)
    end
  end

  defp leaf_type_rest(leaf) do
    cond do
      dataset_leaf?(leaf) -> "dataset"
      match?({_, _}, parse_versioned_leaf(leaf, "schema")) -> "schema"
      match?({_, _}, parse_versioned_leaf(leaf, "contract")) -> "contract"
      match?({_, _}, parse_versioned_leaf(leaf, "release")) -> "release"
      true -> nil
    end
  end

  # F-81: Regex.run/2 returns a list (or nil); the dataset name is its
  # second element — elem/2 on that list raised ArgumentError for
  # every dataset leaf.
  defp dataset_leaf?(leaf) do
    case Regex.run(~r/\Adataset-(.+)\z/, leaf) do
      [_, segment] -> valid_dataset_segment?(segment)
      _ -> false
    end
  end

  @doc "True when the node id names a `release` node — the only kind that LANDs."
  def release_node?(node_id), do: node_type(node_id) == "release"

  @doc """
  The correction of a release: the **next version's** node id. A
  landed version is immutable, so a correction is always a new node
  at `v<n+1>` — never a reopening of the landed node.
  """
  def correction_release(product, dataset, version) when is_binary(version) do
    case Integer.parse(version) do
      {n, ""} when n >= 1 -> release_node(product, dataset, n + 1)
      _ -> raise ArgumentError, "invalid version #{inspect(version)}: must be a positive integer"
    end
  end

  def correction_release(product, dataset, version), do: release_node(product, dataset, version + 1)

  @doc """
  A driver-scenario node spec for a mesh node: the id, a title that
  carries the node type in the machine context's existing `title`
  field (`"<type>: <leaf>"`), and the owner. Node creation is
  `Machine.new/3` via the driver — a node exists in `proposed` from
  creation (design §2).
  """
  def node_spec(node_id, owner) do
    leaf = node_id |> String.split("/") |> List.last()
    %{"id" => node_id, "title" => "#{node_type(node_id)}: #{leaf}", "owner" => owner}
  end

  # ------------------------------------------------------------------
  # Registration (registry + graph + policy)

  @doc """
  Register a data product in the mesh: the registry row, the
  continuum graph, and the graph's outcome-typed evidence policy
  (declared on the product graph and on the host graph key — see
  the moduledoc). Returns `{:ok, row}` or `{:error, reason}`.

  The persistence step is injectable (`:persist_fun`, receiving the
  registry row) so the pure shape is testable with the plane
  disabled; the default writes through the ledger.
  """
  # F-4: on the live plane, registration needs the operator
  # registrar token (app env :data_mesh_registrar_token, supplied as
  # opts[:registrar_token]); unconfigured/disabled-plane callers use
  # the pure persist_fun seam only. Contract registration may
  # alternatively be authorized by the registered product owner.
  defp registrar_authorized?(opts) do
    token = Application.get_env(:omega_host, :data_mesh_registrar_token)
    supplied = opts[:registrar_token]
    is_binary(token) and token != "" and is_binary(supplied) and secure_compare(supplied, token)
  end

  defp secure_compare(a, b) when is_binary(a) and is_binary(b) do
    :crypto.hash_equal(:crypto.hash(:sha256, a), :crypto.hash(:sha256, b))
  rescue
    _ -> false
  end

  defp secure_compare(_, _), do: false

  # F-53/F-59/F-75: explicit test-only opt-in (app env + :test build,
  # mirroring Registry.test_seams_allowed?/0), never inferred from a
  # runtime-disabled plane.
  def test_seams_allowed? do
    not Ledger.enabled?() and Application.get_env(:omega_host, :data_mesh_allow_test_seams, false) == true and
      Mix.env() == :test
  rescue
    _ -> false
  end

  defp product_registration_refusal(opts) do
    if not registrar_authorized?(opts) and not test_seams_allowed?() do
      "registrar authorization required to register data-mesh products/contracts"
    end
  end

  def register_product(attrs, opts \\ []) do
    case product_registration_refusal(opts) do
      why when is_binary(why) -> {:error, why}
      nil -> do_register_product(attrs, opts)
    end
  end

  defp do_register_product(attrs, opts) do
    row = Registry.product_row(attrs)
    # F-37: caller persist_fun is a disabled-plane test seam only;
    # on the live plane registration always uses the trusted default.
    persist =
      if Ledger.enabled?(),
        do: fn row -> default_register_product(row, opts) end,
        else: Keyword.get(opts, :persist_fun, fn row -> default_register_product(row, opts) end)

    case persist.(row) do
      :ok -> {:ok, row}
      {:error, _} = error -> error
    end
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  defp default_register_product(row, opts \\ []) do
    with :ok <- Registry.ensure_tables(),
         :ok <- Ledger.register_graph(row["graph_id"], "Data product " <> row["product_id"], row["owner"]),
         :ok <- Store.declare_policy(row["graph_id"], @evidence_policy, "omega-host-data-mesh"),
         :ok <- Store.declare_policy(@host_graph, @evidence_policy, "omega-host-data-mesh"),
         :ok <- Registry.insert_product(row, opts) do
      :ok
    end
  end

  @doc """
  Declare a quality-contract version in the registry: the row's
  `contract_ref` is composed from the artefact path and the sha256
  of its content (computed here via the certifier's hash, never
  taken on trust). Persistence injectable as in
  `register_product/2`. Returns `{:ok, row}` or `{:error, reason}`.
  """
  # F-4: live contract registration requires the registrar token or
  # the registered product's owner (opts[:owner] matching the row).
  # F-22: owner is not a credential (stored/returned by fetch), so
  # contract registration requires the registrar token only.
  defp contract_registration_refusal(_attrs, opts) do
    if not registrar_authorized?(opts) and not test_seams_allowed?() do
      "registrar authorization required to register a contract"
    end
  end

  def register_contract(attrs, opts \\ []) do
    case contract_registration_refusal(attrs, opts) do
      why when is_binary(why) -> {:error, why}
      nil -> do_register_contract(attrs, opts)
    end
  end

  # F-3: a permissive contract (Certifier.permissive_contract?/1)
  # weakens the quality bar — the registrar credential alone never
  # suffices; a second contract-approval credential is required.
  defp approval_authorized?(opts) do
    token = Application.get_env(:omega_host, :data_mesh_contract_approval_token)
    supplied = opts[:contract_approval_token] || opts[:approval_token]
    is_binary(token) and token != "" and is_binary(supplied) and secure_compare(supplied, token)
  end

  defp permissive_registration_refusal(attrs, opts) when is_map(attrs) do
    from_content =
      case attrs["contract_content"] do
        c when is_binary(c) ->
          case Jason.decode(c) do
            {:ok, %{"checks" => checks}} when is_list(checks) -> checks
            _ -> []
          end

        _ ->
          []
      end

    direct = if is_list(attrs["checks"]), do: attrs["checks"], else: []

    # F-4: always screen the union — the exact same check set
    # Registry.contract_checks_from/1 screens — so neither source
    # can shadow the other at either layer.
    checks = from_content ++ direct

    # F-42: identity-only contracts can never certify (certify/2
    # excludes them from approval), so registering one — even with
    # approval — is a dead path; refuse it outright at both layers.
    if Certifier.identity_only_contract?(checks) do
      {:error, "identity-only contracts enforce no quality and cannot be registered: add a quality check"}
    else if Certifier.permissive_contract?(checks) and not approval_authorized?(opts) do
      {:error,
       "contract approval authorization required to register a permissive contract: " <>
         "a second credential (opts[:contract_approval_token]) is required in addition to the registrar token"}
    else
      :ok
    end
    end
  end

  defp permissive_registration_refusal(_attrs, _opts), do: :ok

  defp do_register_contract(attrs, opts) do
    case permissive_registration_refusal(attrs, opts) do
      {:error, _} = error -> error
      :ok -> do_register_contract_inner(attrs, opts)
    end
  end

  defp do_register_contract_inner(attrs, opts) do
    # Content is required and its digest computed here; any caller
    # contract_ref/contract_sha256 is discarded, never trusted.
    case attrs["contract_content"] do
      c when is_binary(c) and c != "" ->
        digest = c |> Certifier.schema_hash() |> String.replace_prefix("sha256:", "")

        attrs =
          attrs
          |> Map.put("contract_sha256", digest)
          |> Map.delete("contract_ref")

        row = Registry.contract_row(attrs)

        # F-4: the insert-time screen must see the same checks/content
        # screened here — forward them alongside the rebuilt row
        # (contract_row/1 discards them) so Registry.insert_contract/2
        # actually screens the persisted contract, defence in depth.
        screened_row = fn r ->
          r
          |> Map.put("checks", attrs["checks"])
          |> Map.put("contract_content", c)
        end

        persist =
          if Ledger.enabled?(),
            do: fn row -> Registry.insert_contract(screened_row.(row), opts) end,
            else: Keyword.get(opts, :persist_fun, fn row -> Registry.insert_contract(screened_row.(row), opts) end)

        case persist.(row) do
          :ok -> {:ok, row}
          {:error, _} = error -> error
        end

      _ ->
        {:error, "contract_content is required to register a contract"}
    end
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  # ------------------------------------------------------------------
  # Lifecycle — pure machine driving (the conformance core)

  @doc """
  Drive a fresh mesh node machine through `events` (pure). Returns
  `{:ok, machine, records}` or `{:refused, event, machine}` at the
  first refusal — the machine is returned unchanged by that event,
  as the kernel guarantees.
  """
  def drive_machine(node_id, title, owner, events) do
    machine = Machine.new(node_id, title, owner)

    Enum.reduce_while(events, {:ok, machine, []}, fn event, {:ok, m, records} ->
      event = Map.put_new(event, "at", Continuum.iso_now())

      case Machine.send(m, event) do
        {:ok, next, record} -> {:cont, {:ok, next, records ++ [record]}}
        :refused -> {:halt, {:refused, event, m}}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Lifecycle — live driver wiring (SPEC §6 via the existing Driver)

  @doc """
  Drive one kernel event on a live mesh node through the Driver.
  F-72: LAND events are refused here outright — only `land/3` (land
  token, content binding, bound verdict/expiry checks, single-use
  consumption) may land a release. Every other event (ACTIVATE,
  GATE, GATE_APPROVE, GATE_REJECT, HOLD, BLOCK, RESUME, REPROPOSE)
  requires the same land/registrar credential as `block/3` and
  `land/3`, fail-closed: an unauthenticated caller can neither
  resume a quality BLOCK nor self-approve a gate.
  """
  def transition(node_id, event, opts \\ []) do
    type = event_type(event)
    canonical = if is_map(event) and is_binary(type), do: Map.put(event, "type", type), else: event

    known_types = ~w(ACTIVATE GATE GATE_APPROVE GATE_REJECT HOLD BLOCK RESUME REPROPOSE LAND)

    cond do
      type == "LAND" ->
        {:refused, "only land/3 may LAND a data-mesh release node (land token, content binding and single-use evidence required)"}

      # F-5: unknown/malformed event types fail closed BEFORE any
      # authorization cond (nil type is not in any deny-list).
      type not in known_types ->
        {:refused, "unknown or malformed data-mesh event type #{inspect(type)}"}

      # F-5/F-10: registrar authority is narrow — a registrar holder
      # may only BLOCK (hold) a node; every lifecycle advance
      # (ACTIVATE/GATE/GATE_APPROVE/GATE_REJECT/HOLD/RESUME/REPROPOSE)
      # requires the land credential, keeping duties separated.
      not (land_authorized?(opts) or (registrar_authorized?(opts) and type == "BLOCK")) ->
        {:refused, "transition authorization required: a land credential is required for this data-mesh event (registrar credential suffices only for BLOCK)"}

      not Ledger.enabled?() ->
        {:refused, "data-mesh ledger plane is disabled: registration/ownership cannot be verified"}

      product_of(node_id) == nil ->
        {:refused, "invalid data-mesh node #{inspect(node_id)}"}

      match?({:ok, _}, Registry.fetch_product(product_of(node_id))) == false ->
        {:refused, "data product #{inspect(product_of(node_id))} is not registered"}

      type == "BLOCK" ->
        block(node_id, canonical["reason"] || canonical[:reason], opts)

      true ->
        Driver.transition(node_id, canonical)
    end
  end

  defp event_type(event) when is_map(event) do
    case event["type"] || event[:type] do
      t when is_binary(t) -> String.upcase(t)
      t when is_atom(t) and not is_nil(t) -> t |> Atom.to_string() |> String.upcase()
      _ -> nil
    end
  end

  defp event_type(_), do: nil

  @doc """
  BLOCK a live mesh node with a reason (a hold, never terminal).
  F-72: on the live plane this requires the land/registrar credential
  (`opts[:land_token]` / `opts[:registrar_token]`), fail-closed like
  `land/3`; the certifier's internal BLOCK path uses the Driver
  directly after seeding fail evidence.
  """
  def block(node_id, reason, opts \\ [])

  def block(node_id, reason, opts) do
    # F-2: same ledger/valid-node/registered-product gates as
    # transition/3 applies before delegating BLOCK here — a land-token
    # holder must not BLOCK arbitrary/non-mesh node ids.
    cond do
      not (land_authorized?(opts) or registrar_authorized?(opts)) ->
        {:refused, "block authorization required"}

      not Ledger.enabled?() ->
        {:refused, "data-mesh ledger plane is disabled: registration/ownership cannot be verified"}

      product_of(node_id) == nil ->
        {:refused, "invalid data-mesh node #{inspect(node_id)}"}

      match?({:ok, _}, Registry.fetch_product(product_of(node_id))) == false ->
        {:refused, "data product #{inspect(product_of(node_id))} is not registered"}

      true ->
        Driver.transition(node_id, %{"type" => "BLOCK", "reason" => reason})
    end
  end

  @doc """
  LAND a live mesh **release** node under the three evidence layers
  (machine guard in the Driver's pre-check order, ledger resolution
  in the Driver, and the outcome-typed guard here, evaluated before
  the node is touched — the harness `land` composition). Any other
  node type is refused outright: only release nodes LAND.
  """
  @doc """
  Deprecated always-refusing stub: forwards empty opts to `land/3`,
  where the mandatory content binding is absent, so it can never
  succeed on a release node. Retained only for call-shape
  compatibility — new callers must use `land/3` with independent
  content binding and a land credential.
  """
  # F-31/F-52: land/2 must not derive owner/hashes from the receipt or
  # registry itself (self-referential binding is no binding).
  def land(node_id, evidence_ref) do
    land(node_id, evidence_ref, [])
  end

  defp binding_ok?(opts, exp_key, content_key) do
    cond do
      Certifier.opt_present?(opts, exp_key) -> Certifier.valid_hash_string?(opts[exp_key])
      Certifier.opt_present?(opts, content_key) -> is_binary(opts[content_key]) and opts[content_key] != ""
      true -> false
    end
  end

  @doc """
  LAND with options: `:land_token` (or the registrar token as
  `:registrar_token`) — a real secret credential checked against
  app env `:data_mesh_land_token` / `:data_mesh_registrar_token`
  (F-47; the registered owner string is public and never a
  credential) — `:expected_data_hash` / `:expected_schema_hash` or
  `:data_content` / `:schema_content` (the content actually being
  released, compared against the outcome/receipt hashes, F-6), and
  `:evidence_ttl_seconds` for outcome expiry.
  """
  def land(node_id, evidence_ref, opts) do
    cond do
      not release_node?(node_id) ->
        {:refused, "only release nodes LAND in the data mesh (#{node_id} is a #{node_type(node_id) || "unknown"} node)"}

      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref"}

      true ->
        cond do
          not binding_ok?(opts, :expected_data_hash, :data_content) ->
            {:refused, "expected_data_hash or data_content is required to bind LAND evidence"}

          not binding_ok?(opts, :expected_schema_hash, :schema_content) ->
            {:refused, "expected_schema_hash or schema_content is required to bind LAND evidence"}

          not land_authorized?(opts) ->
            {:refused, "land authorization required"}

          true ->
            case registered_product_refusal(node_id, opts) do
              why when is_binary(why) ->
                {:refused, why}

              nil ->
                # F-28/F-30: bound check first, then LandGuard (same
                # order everywhere); either refusal consumes the
                # single-use evidence (checked). Driver LAND needs
                # only the receipt (verified just above), so the
                # outcome+receipt are consumed AFTER a successful
                # Driver transition, checked — a Driver refusal
                # leaves evidence retryable, a consume failure is loud.
                case bound_outcome_mismatch(node_id, evidence_ref, opts) do
                  nil ->
                    case LandGuard.check(node_id, evidence_ref) do
                      :ok ->
                        if Ledger.resolve_evidence(evidence_ref) == :unresolvable do
                          refuse_consuming_live(evidence_ref, "evidence ref does not resolve")
                        else
                          case Driver.transition(node_id, %{"type" => "LAND", "evidenceRef" => evidence_ref}) do
                            {:ok, record} ->
                              case consume_evidence_ref(evidence_ref) do
                                :ok -> {:ok, record}
                                _ ->
                                  case LandGuard.outcome_id_from_ref(evidence_ref) do
                                    id when is_binary(id) ->
                                      case Certifier.revoke_outcome(id) do
                                        :ok -> {:ok, record}
                                        _ -> {:landed_cleanup_failed, record}
                                      end

                                    _ -> {:landed_cleanup_failed, record}
                                  end
                              end

                            other ->
                              other
                          end
                        end

                      {:refused, why} ->
                        refuse_consuming_live(evidence_ref, why)
                    end

                  why ->
                    refuse_consuming_live(evidence_ref, why)
                end
            end
        end
    end
  end

  defp refuse_consuming_live(evidence_ref, why) do
    if LandGuard.outcome_id_from_ref(evidence_ref) == nil do
      {:refused, why}
    else
      case consume_evidence_ref(evidence_ref) do
        :ok -> {:refused, why}
        _ -> {:error, :revoke_failed}
      end
    end
  end

  # F-63: single checked consumption primitive (consume_evidence_ref/1
  # + revoke_checked/2); dead outcome-only/receipt-only helpers deleted.
  defp consume_evidence_ref(evidence_ref) do
    case LandGuard.outcome_id_from_ref(evidence_ref) do
      id when is_binary(id) ->
        case Certifier.revoke_evidence(id) do
          :ok -> :ok
          other -> other
        end

      _ ->
        {:error, :revoke_failed}
    end
  rescue
    _ -> {:error, :revoke_failed}
  end

  defp revoke_checked(receipt_id) do
    case Certifier.revoke_evidence(receipt_id) do
      :ok -> :ok
      {:error, _} = e -> e
      _ -> {:error, :revoke_failed}
    end
  rescue
    _ -> {:error, :revoke_failed}
  end

  # F-50: a failed revocation surfaces {:error, :revoke_failed} instead
  # of the refusal, so seeded evidence is never silently left replayable.
  defp revoke_or(receipt_id, fallback) do
    case revoke_checked(receipt_id) do
      :ok -> fallback
      {:error, _} -> {:error, :revoke_failed}
    end
  end

  # F-47: the registered owner string is public (fetch_product/
  # list_products return it unauthenticated) — never a credential and
  # never interpolated into a refusal. On the live plane LAND/BLOCK
  # requires a real secret: opts[:land_token] or opts[:registrar_token]
  # constant-time-matched against app env. Fail-closed.
  defp land_authorized?(opts) do
    token_ok = fn supplied, expected ->
      is_binary(supplied) and supplied != "" and is_binary(expected) and expected != "" and
        secure_compare(supplied, expected)
    end

    # The registrar token registers contracts; it is never a LAND
    # credential — separation keeps a registrar holder from landing
    # a release under a contract it registered itself.
    token_ok.(opts[:land_token], Application.get_env(:omega_host, :data_mesh_land_token))
  end

  defp registered_product_refusal(node_id, opts) do
    if not Ledger.enabled?() do
      "data-mesh ledger plane is disabled: registration/ownership cannot be verified"
    else
      product = product_of(node_id)

      case Registry.fetch_product(product) do
        {:ok, _row} ->
          if land_authorized?(opts), do: nil, else: "land authorization required for data product #{product}"

        _ ->
          "data product #{inspect(product)} is not registered"
      end
    end
  end

  # F-3/F-8: the live facade never forwards caller-injected seams.
  defp strip_caller_seams(opts, node_id) do
    opts
    |> Keyword.drop([
      :measurement_fun,
      :contract_fun,
      :policy_fun,
      :outcome_fun,
      :resolve_fun,
      :seed_fun,
      :revoke_fun,
      :persist_fun
    ])
    |> Keyword.put(:node_id, node_id)
  end

  # LAND evidence must be bound to this node: any episode/node/
  # artefact binding (or mesh node ref in evidence_refs) naming a
  # different node refuses the replay of another node's receipt.
  defp bound_outcome_mismatch(node_id, evidence_ref, opts \\ []) do
    case LandGuard.outcome_id_from_ref(evidence_ref) do
      nil ->
        "evidence ref does not name an outcome bound to #{node_id}"

      id ->
        case Store.fetch_outcome(id) do
          {:ok, outcome} ->
            Certifier.outcome_binding_mismatch(outcome, node_id) ||
              Certifier.outcome_verdict_mismatch(outcome) ||
              Certifier.missing_expected_hash(opts) ||
              Certifier.outcome_hash_mismatch(outcome, opts) ||
              Certifier.outcome_expired(outcome, opts) ||
              receipt_mismatch(id, node_id, opts)

          _ ->
            "evidence outcome #{id} could not be verified as bound to #{node_id}"
        end
    end
  end

  # F-6: the receipt detail behind the outcome must agree with the
  # node and with the hashes actually being released (when given).
  defp receipt_mismatch(receipt_id, node_id, opts) do
    if Ledger.enabled?() do
      case Ledger.fetch_receipt(receipt_id) do
        {:ok, %{"detail" => detail_json}} ->
          with {:ok, detail} <- Jason.decode(to_string(detail_json)) do
            cond do
              # F-16: receipt detail must name this node — nil is not a binding.
              detail["node_id"] != node_id ->
                "evidence receipt is bound to #{inspect(detail["node_id"])}, not #{node_id}"

              mismatch_hash(detail["data_hash"], expected_for(opts, :expected_data_hash, :data_content)) ->
                "evidence receipt data_hash does not match the content being released"

              mismatch_hash(detail["schema_sha256"], expected_for(opts, :expected_schema_hash, :schema_content)) ->
                "evidence receipt schema_sha256 does not match the content being released"

              true ->
                nil
            end
          else
            _ -> "evidence receipt detail could not be verified for #{node_id}"
          end

        _ ->
          "evidence receipt #{receipt_id} could not be verified for #{node_id}"
      end
    else
      "evidence receipt #{receipt_id} could not be verified for #{node_id}: ledger plane is disabled"
    end
  end

  defp hash_content(content) when is_binary(content) and content != "", do: Certifier.schema_hash(content)
  defp hash_content(_), do: nil

  defp mismatch_hash(cited, expected) when is_binary(expected) do
    # F-61: shared lowercase normalization (Certifier.normalize_hash/1).
    Certifier.normalize_hash(cited) != Certifier.normalize_hash(expected)
  end

  # F-18: a present-but-invalid expected hash is a mismatch, never a skip.
  defp mismatch_hash(_, _), do: true

  defp expected_for(opts, exp_key, content_key) do
    if Certifier.opt_present?(opts, exp_key), do: opts[exp_key], else: hash_content(opts[content_key])
  end

  defp expected_hash_for(opts, key, content_hash) do
    if Certifier.opt_present?(opts, key), do: opts[key], else: content_hash
  end

  defp drop_absent_expected(hash_opts, opts, key) do
    if Certifier.opt_present?(opts, key) or not is_nil(hash_opts[key]),
      do: hash_opts,
      else: Keyword.delete(hash_opts, key)
  end

  @doc """
  Certify a live release candidate and drive its node (design §4):

    * certification **pass** — the certifier seeds its evidence
      receipt + outcome, the outcome-typed guard is checked, and the
      release LANDs through the Driver:
      `{:ok, record, %{"evidence_ref" => ref, "certification" => cert}}`;
    * certification **fail** — the evidence is seeded and the
      release is BLOCKed with the failing checks as the reason:
      `{:blocked, record, %{...}}` — held, origin recorded, ready to
      RESUME and re-certify;
    * a non-release node is refused before anything is written.
  """
  def certify_and_land(node_id, input, opts \\ []) do
    # F-7/F-29: release check first, then the registered-product/owner
    # gate evaluated on the *stripped* opts (never the caller's raw
    # opts); caller seams are stripped, never forwarded.
    safe_opts = strip_caller_seams(opts, node_id)

    cond do
      not release_node?(node_id) ->
        {:refused, "only release nodes are certified and landed in the data mesh (#{node_id})"}

      true ->
        case registered_product_refusal(node_id, safe_opts) do
          why when is_binary(why) -> {:refused, why}
          nil -> certify_and_land_checked(node_id, input, safe_opts)
        end
    end
  end

  # F-12: a candidate naming a different node/product/dataset is
  # malformed input, refused before anything is written — not a
  # quality BLOCK holding the victim's release.
  defp node_input_mismatch(node_id, input) when is_map(input) do
    product = product_of(node_id)

    dataset =
      case release_node_parts(node_id) do
        {_product, d, _version} -> d
        _ -> nil
      end

    cond do
      input["node_id"] not in [nil, node_id] -> "input node_id #{inspect(input["node_id"])} does not match #{node_id}"
      input["product_id"] not in [nil, product] -> "input product_id does not match #{node_id}"
      is_map(input["contract"]) and input["contract"]["product_id"] not in [nil, product] -> "contract product_id does not match #{node_id}"
      input["dataset"] not in [nil, dataset] -> "input dataset does not match #{node_id}"
      is_map(input["contract"]) and input["contract"]["dataset"] not in [nil, dataset] -> "contract dataset does not match #{node_id}"
      true -> nil
    end
  end

  defp node_input_mismatch(_node_id, _input), do: "input must be a map"

  defp certify_and_land_checked(node_id, input, opts) do
    cond do
      not release_node?(node_id) ->
        {:refused, "only release nodes are certified and landed in the data mesh (#{node_id})"}

      mismatch = node_input_mismatch(node_id, input) ->
        {:refused, mismatch}

      true ->
        certify_and_land_go(node_id, input, opts)
    end
  end

  defp certify_and_land_go(node_id, input, opts) do
    if release_node?(node_id) do
      # Receipt id is always server-generated; a caller :receipt_id
      # is ignored so ids cannot be pre-seeded/reused.
      cert = Certifier.certify(input, Keyword.put(opts, :node_id, node_id))
      receipt_id = Certifier.receipt_id()
      ref = Certifier.evidence_ref(receipt_id)

      # F-5: expected hashes are derived independently from the
      # caller-supplied content/expected opts — never copied from
      # the cert being checked (self-referential binding).
      # F-33: never fall back to the cert's own hashes — absent
      # caller/content hashes stay absent and bound_outcome_mismatch
      # refuses via missing_expected_hash.
      # F-58: a present-but-invalid caller expected hash stays raw
      # (:invalid through bound_outcome_mismatch/3, as binding_ok?/3
      # does) — never silently replaced by the content hash. Absent
      # keys with no content hash are omitted, not merged as nil.
      # F-3: derive expected hashes from input content when opts do
      # not supply them (mirrors Certifier.certify_and_land/3);
      # present-but-invalid content stays "" (:invalid), absent stays
      # omitted via drop_absent_expected/3.
      expected_data =
        cond do
          Certifier.opt_present?(opts, :expected_data_hash) -> opts[:expected_data_hash]
          is_map(input) and Map.has_key?(input, "data_content") -> hash_content(input["data_content"]) || ""
          true -> nil
        end

      expected_schema =
        cond do
          Certifier.opt_present?(opts, :expected_schema_hash) -> opts[:expected_schema_hash]
          is_map(input) and Map.has_key?(input, "schema_content") -> hash_content(input["schema_content"]) || ""
          true -> nil
        end

      hash_opts =
        opts
        |> Keyword.put(:expected_data_hash, expected_data)
        |> Keyword.put(:expected_schema_hash, expected_schema)
        |> drop_absent_expected(opts, :expected_data_hash)
        |> drop_absent_expected(opts, :expected_schema_hash)

      case Certifier.seed_evidence(receipt_id, cert, node_id) do
        :ok ->
          if cert["verdict"] == "pass" do
            case bound_outcome_mismatch(node_id, ref, hash_opts) do
              nil ->
                case LandGuard.check(node_id, ref) do
                  :ok ->
                    # Consume only after a successful Driver LAND (as
                    # land/3): Driver's pre-check re-checks the outcome.
                    case Driver.transition(node_id, %{"type" => "LAND", "evidenceRef" => ref}) do
                      {:ok, record} ->
                        case revoke_checked(receipt_id) do
                          :ok -> {:ok, record, %{"evidence_ref" => ref, "certification" => cert}}
                          {:error, _} -> {:landed_cleanup_failed, record, %{"evidence_ref" => ref, "certification" => cert, "cleanup_failed" => true}}
                        end

                      other ->
                        revoke_or(receipt_id, other)
                    end

                  {:refused, _why} = refused ->
                    revoke_or(receipt_id, refused)
                end

              why ->
                revoke_or(receipt_id, {:refused, why})
            end
          else
            case Driver.transition(node_id, %{"type" => "BLOCK", "reason" => Certifier.block_reason(cert)}) do
              {:ok, record} ->
                # F-23/F-57: fail evidence is consumed, never left
                # resolvable; a cleanup failure after a successful
                # BLOCK is surfaced distinctly from the BLOCK outcome.
                case revoke_checked(receipt_id) do
                  :ok -> {:blocked, record, %{"certification" => cert}}
                  {:error, _} -> {:blocked_cleanup_failed, record, %{"certification" => cert, "cleanup_failed" => true}}
                end

              other ->
                # F-57: revoke failure on a Driver refusal surfaces
                # as {:error, :revoke_failed}, never swallowed.
                revoke_or(receipt_id, other)
            end
          end

        {:error, _} = error ->
          revoke_or(receipt_id, error)
      end
    else
      {:refused, "only release nodes are certified and landed in the data mesh (#{node_id})"}
    end
  end
end
