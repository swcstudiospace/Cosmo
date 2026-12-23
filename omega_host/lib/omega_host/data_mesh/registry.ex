defmodule OmegaHost.DataMesh.Registry do
  @moduledoc """
  The Data Mesh Continuum's registry store (W1 design §3): the two
  additive ledger tables the mesh adds to the kernel's four.

  The kernel schema rule is obeyed (SPEC §9, the Learning Store's
  pattern): **additive only** — new tables, never altered columns on
  `continuum_graphs` / `continuum_transitions` / `continuum_receipts`
  / `continuum_snapshots`. Every DDL statement is
  `CREATE TABLE IF NOT EXISTS`, so `ensure_tables/0` is idempotent.

    * `continuum_data_products` — one row per data product:
      `product_id, owner, domain, description, graph_id,
      registered_at`. The `graph_id` is the product's continuum
      graph, `data-mesh/<product>`.
    * `continuum_data_contracts` — one row per quality-contract
      version: `contract_id, product_id, dataset, version,
      contract_ref, declared_at`. The contract *body* stays an
      artefact; `contract_ref` is its registry entry — the artefact
      path plus the `sha256:` of its content, composed by
      `contract_row/1`.

  Both tables are **insert-only**: this module exposes no update and
  no delete. A corrected registration is a new row (a new product id
  or a new contract version), never an edit — the registry is
  append-only like the ledger it sits beside (conformance K2).
  Timestamps are host-supplied ISO-8601 strings, the ledger's
  standing convention.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS continuum_data_products (
        product_id    VARCHAR NOT NULL PRIMARY KEY,
        owner         VARCHAR,
        domain        VARCHAR,
        description   VARCHAR,
        graph_id      VARCHAR,
        registered_at VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS continuum_data_contracts (
        contract_id VARCHAR NOT NULL,
        product_id  VARCHAR NOT NULL,
        dataset     VARCHAR NOT NULL,
        version     VARCHAR NOT NULL,
        contract_ref VARCHAR,
        declared_at VARCHAR,
        PRIMARY KEY (contract_id, product_id, dataset, version)
    )
    """
  ]

  def ddl, do: @ddl

  @doc "The registry's table names, in DDL order."
  def tables, do: ["continuum_data_products", "continuum_data_contracts"]

  @doc "Apply the migration (idempotent — every statement is IF NOT EXISTS)."
  def ensure_tables do
    Enum.reduce_while(@ddl, :ok, fn stmt, :ok ->
      case Ledger.exec(stmt) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Pure row builders (the shape the inserts write; testable with the
  # plane disabled, per the census §7.3 constraint)

  @doc """
  Build a `continuum_data_products` row from registration attrs.
  `graph_id` is always derived from the product id:
  `data-mesh/<product_id>` — a caller-supplied override that
  disagrees is refused, and a product id containing `/` (or empty)
  is refused, exactly as the node constructors refuse it.
  """
  def product_row(attrs) do
    product_id = valid_segment!(attrs["product_id"], "product")
    graph_id = "data-mesh/" <> product_id

    if attrs["graph_id"] not in [nil, graph_id] do
      raise ArgumentError,
            "invalid graph_id #{inspect(attrs["graph_id"])}: must be #{inspect(graph_id)} (derived from product_id)"
    end

    owner =
      case attrs["owner"] do
        o when is_binary(o) and o != "" -> o
        _ -> raise ArgumentError, "owner is required to register a data product"
      end

    %{
      "product_id" => product_id,
      "owner" => valid_text!(owner, "owner"),
      "domain" => valid_text!(attrs["domain"] || "", "domain"),
      "description" => valid_text!(attrs["description"] || "", "description"),
      "graph_id" => graph_id,
      "registered_at" => valid_text!(attrs["registered_at"] || Continuum.iso_now(), "registered_at")
    }
  end

  # A path segment must be one non-empty segment (mirrors
  # DataMesh.valid_segment!/2): `/` would forge graph identity, and
  # whitespace/quotes/SQL metachars/`..` are refused outright rather
  # than relying on lit() escaping alone (F-9/F-10).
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

  # F-10: free-text fields (owner/domain/description/paths/timestamps)
  # must never carry SQL metachars or controls into lit() interpolation.
  defp valid_text!(value, label) when is_binary(value) do
    if Regex.match?(~r/['";\\\x00-\x1F\x7F]/, value) do
      raise ArgumentError, "invalid #{label} #{inspect(value)}: must not contain quotes, semicolons, backslashes or controls"
    end

    value
  end

  defp valid_text!(value, label), do: raise(ArgumentError, "invalid #{label} #{inspect(value)}: must be a string")

  defp valid_version!(version) when is_integer(version) and version >= 1, do: Integer.to_string(version)

  defp valid_version!(version) when is_binary(version) do
    case Regex.run(~r/\A[1-9][0-9]*\z/, version) do
      [_] -> version
      _ -> raise ArgumentError, "invalid contract version #{inspect(version)}: must be a positive integer"
    end
  end

  defp valid_version!(version) do
    raise ArgumentError, "invalid contract version #{inspect(version)}: must be a positive integer"
  end

  @doc """
  Build a `continuum_data_contracts` row from declaration attrs.
  `contract_ref` is composed from the artefact path and the sha256
  of the contract artefact's content: `"<path> sha256:<hex>"` — the
  body itself stays an artefact, never a ledger row.
  """
  def contract_row(attrs) do
    if vacuous_contract?(attrs) do
      raise ArgumentError, "vacuous contract check cannot be registered: a check that can never fail certifies nothing"
    end

    # Never store a caller-supplied ref taken on trust: the ref is
    # composed only from a path plus a sha256 digest (computed from
    # content by register_contract/2). No digest, no row. The digest
    # must be exactly 64 hex chars — a short/hand-made string such as
    # "abc123" is refused, never composed into a contract_ref (F-4).
    digest =
      case attrs["contract_sha256"] do
        digest when is_binary(digest) and digest != "" ->
          hex = digest |> String.replace_prefix("sha256:", "") |> String.downcase()

          if Regex.match?(~r/\A[0-9a-f]{64}\z/, hex) do
            hex
          else
            raise ArgumentError,
                  "invalid contract_sha256 #{inspect(digest)}: must be a 64-hex sha256 digest"
          end

        _ ->
          raise ArgumentError, "contract_sha256 is required: a contract_ref is never taken on trust"
      end

    # F-2: when content is supplied, its hash must bind to the digest
    # — screening strong shadow content while the ref carries a weak
    # contract's digest never registers (rebuild_contract/1 forwards
    # contract_content here, so direct inserts are bound too).
    # F-11: direct checks are screened then discarded (only the
    # digest persists), so checks without bound content are an
    # unverifiable shadow: strong shadow checks + a weak contract's
    # digest must never register. Content must bind every check.
    if is_list(attrs["checks"]) and attrs["checks"] != [] and
         not (is_binary(attrs["contract_content"]) and attrs["contract_content"] != "") do
      raise ArgumentError,
            "contract checks require contract_content bound to contract_sha256: screened checks cannot be registered unbound"
    end

    # F-23: content bound to the digest is required, not optional —
    # a ref is composed only from path + sha256 of bound content,
    # never for an arbitrary digest with no checks/content.
    case attrs["contract_content"] do
      content when is_binary(content) and content != "" ->
        computed = "sha256:" <> Base.encode16(:crypto.hash(:sha256, content), case: :lower)

        if computed != "sha256:" <> digest do
          raise ArgumentError,
                "contract_content sha256 #{inspect(computed)} does not match contract_sha256 digest #{inspect(digest)}"
        end

      _ ->
        raise ArgumentError,
              "contract_content bound to contract_sha256 is required: a contract_ref is composed only from bound content"
    end

    # F-10: free-text paths are validated, never lit()-escaped alone.
    path =
      case attrs["contract_path"] do
        path when is_binary(path) and path != "" ->
          if Regex.match?(~r/\s/, path) or String.contains?(path, "sha256:") do
            raise ArgumentError,
                  "invalid contract_path #{inspect(path)}: must not contain whitespace or a digest"
          end

          valid_text!(path, "contract_path")

        _ ->
          raise ArgumentError, "contract_path is required to compose contract_ref"
      end

    # F-49: declared_at is validated like every other free-text field;
    # a non-string (JSON object/array/number) raises ArgumentError here
    # instead of crashing lit/1 with Protocol.UndefinedError at insert.
    declared_at =
      case attrs["declared_at"] do
        nil -> Continuum.iso_now()
        value -> valid_text!(value, "declared_at")
      end

    # F-51: retain the bound content (and any direct checks) on the
    # returned row so a row produced here is insertable as-is via
    # insert_contract/2 — rebuild_contract/1 forwards them and can
    # re-bind them to the digest instead of raising "bound content
    # required". Persistence is unaffected: do_insert_contract/2
    # writes only the registry columns.
    %{
      "contract_id" => valid_segment!(attrs["contract_id"], "contract"),
      "product_id" => valid_segment!(attrs["product_id"], "product"),
      "dataset" => valid_segment!(attrs["dataset"], "dataset"),
      "version" => valid_version!(attrs["version"]),
      "contract_ref" => "#{path} sha256:#{digest}",
      "declared_at" => declared_at,
      "contract_content" => attrs["contract_content"],
      "checks" => attrs["checks"]
    }
  end

  # Registration screening: a contract carrying a vacuous/permissive
  # check (per Certifier.vacuous_check?/1) can never be registered,
  # whether checks arrive directly or inside the contract artefact.
  defp vacuous_contract?(attrs) when is_map(attrs) do
    Enum.any?(contract_checks_from(attrs), &OmegaHost.DataMesh.Certifier.vacuous_check?/1)
  end

  # F-2: screen the union of content and direct checks — the same
  # set DataMesh.permissive_registration_refusal/2 screens — so no
  # source can shadow the other at registration (strong content
  # hiding weak direct checks, or vice versa).
  defp contract_checks_from(attrs) when is_map(attrs) do
    direct = if is_list(attrs["checks"]), do: attrs["checks"], else: []

    from_content =
      case attrs["contract_content"] do
        c when is_binary(c) and c != "" ->
          case Jason.decode(c) do
            {:ok, %{"checks" => checks}} when is_list(checks) -> checks
            _ -> []
          end

        _ ->
          []
      end

    from_content ++ direct
  end

  defp contract_checks_from(_attrs), do: []

  defp vacuous_contract?(_attrs), do: false

  # ------------------------------------------------------------------
  # Writes — insert only. There is deliberately no update/delete in
  # this module: the registry is append-only (K2).

  @doc """
  Insert one product registration row (append-only; a duplicate product_id is rejected).
  The row is rebuilt through `product_row/1` first, so a hand-built row
  with a forged `graph_id` (or an invalid product id) is refused here
  exactly as `product_row/1` refuses it — inserts never bypass the
  row builders (F-4).
  """
  # F-4: on the live plane, direct inserts require the registrar
  # token (app env :data_mesh_registrar_token via
  # opts[:registrar_token] or row["registrar_token"]); the
  # plane-disabled pure path is unaffected.
  defp registrar_token_ok?(supplied) when is_binary(supplied) do
    token = Application.get_env(:omega_host, :data_mesh_registrar_token)
    is_binary(token) and token != "" and secure_compare(supplied, token)
  end

  defp registrar_token_ok?(_), do: false

  defp secure_compare(a, b) when is_binary(a) and is_binary(b) do
    :crypto.hash_equal(:crypto.hash(:sha256, a), :crypto.hash(:sha256, b))
  rescue
    _ -> false
  end

  defp secure_compare(_, _), do: false

  # F-22: the owner string is not a credential (it is stored and
  # returned by fetch_product/1), so owner-only authorization never
  # suffices; only the registrar token (via opts, constant-time
  # compared) authorizes inserts on the live plane. A token carried
  # inside the row map is never accepted.
  # F-59: fail closed on missing registrar token regardless of
  # plane state; the seam lives only behind the explicit test opt-in.
  # F-69: the seam is unavailable outside an explicit :test build —
  # a stray app-env flag on a disabled live plane never authorizes.
  defp test_seams_allowed? do
    not Ledger.enabled?() and Application.get_env(:omega_host, :data_mesh_allow_test_seams, false) == true and
      Mix.env() == :test
  rescue
    _ -> false
  end

  defp insert_authorized?(_row, opts, _kind) do
    cond do
      registrar_token_ok?(Keyword.get(opts, :registrar_token)) -> :ok
      test_seams_allowed?() -> :ok
      true -> {:error, "registrar authorization required"}
    end
  end

  def insert_product(row, opts \\ []) do
    case insert_authorized?(row, opts, :product) do
      :ok ->
        case rebuild_product(row) do
          {:ok, row} -> do_insert_product(row)
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp rebuild_product(row) when is_map(row) do
    {:ok, product_row(row)}
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  defp rebuild_product(_row), do: {:error, "product row must be a map"}

  defp do_insert_product(row) do
    case fetch_product(row["product_id"]) do
      {:ok, _existing} ->
        {:error, "duplicate product_id: #{row["product_id"]}"}

      :none ->
        # F-39: a concurrent insert may win the race between fetch
        # and exec — map the PK violation to the duplicate message.
        case Ledger.exec(
               "INSERT INTO continuum_data_products (product_id, owner, domain, description, graph_id, registered_at) " <>
                 "VALUES (#{lit(row["product_id"])}, #{lit(row["owner"])}, #{lit(row["domain"])}, " <>
                 "#{lit(row["description"])}, #{lit(row["graph_id"])}, #{lit(row["registered_at"])})"
             ) do
          :ok -> :ok
          {:error, _} = error ->
            case fetch_product(row["product_id"]) do
              {:ok, _existing} -> {:error, "duplicate product_id: #{row["product_id"]}"}
              _ -> error
            end
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Insert one contract-version registry row (append-only; a duplicate contract version is rejected).
  The row is rebuilt through `contract_row/1` (parsing its composed
  `contract_ref` back into path + digest) first, so a hand-built row
  with a non-64-hex digest or a forged identity is refused here
  exactly as `contract_row/1` refuses it — direct inserts cannot
  persist a fake-digest row bypassing `register_contract/2` (F-4).
  """
  # F-3: registering a *permissive* contract weakens the quality
  # bar, so the registrar token alone never suffices — a second
  # credential (app env :data_mesh_contract_approval_token via
  # opts[:contract_approval_token]/[:approval_token]) is required,
  # on every plane (mirrors the always-on vacuous screening).
  defp approval_authorized?(opts) do
    token = Application.get_env(:omega_host, :data_mesh_contract_approval_token)
    supplied = opts[:contract_approval_token] || opts[:approval_token]
    is_binary(token) and token != "" and is_binary(supplied) and secure_compare(supplied, token)
  end

  defp permissive_contract_refusal(attrs, opts) when is_map(attrs) do
    checks = contract_checks_from(attrs)

    # F-3/F-6: a ref-only row carries no checks/content to screen, so
    # its permissiveness is unverifiable on every plane (including
    # disabled/test-seam planes) — it needs the second credential
    # just like a screened permissive contract (otherwise a
    # registrar-only caller inserts a digest-matching weak body
    # unseen). DataMesh.register_contract/2 forwards the screened
    # checks/content, so routine registrations are unaffected.
    unverifiable_ref_only = checks == []

    # F-29: a row with neither checks nor bound content can never
    # rebuild (contract_row/1 requires bound content), with or
    # without approval — refuse here with that reason instead of
    # passing the approval gate into a rebuild failure.
    has_bound_content =
      is_binary(attrs["contract_content"]) and attrs["contract_content"] != ""

    # F-42: identity-only contracts can never certify, so approval
    # must not register them either (dead path removed at both layers).
    if OmegaHost.DataMesh.Certifier.identity_only_contract?(checks) do
      {:error, "identity-only contracts enforce no quality and cannot be registered: add a quality check"}
    else if unverifiable_ref_only and not has_bound_content do
      {:error,
       "contract_content bound to contract_sha256 is required to register a contract: " <>
         "a ref-only row cannot be screened or rebuilt"}
    else
      if (unverifiable_ref_only or OmegaHost.DataMesh.Certifier.permissive_contract?(checks)) and
           not approval_authorized?(opts) do
      {:error,
       "contract approval authorization required to register a permissive contract: " <>
         "a second credential (opts[:contract_approval_token]) is required in addition to the registrar token"}
      else
        :ok
      end
    end
    end
  end

  defp permissive_contract_refusal(_attrs, _opts), do: :ok

  def insert_contract(row, opts \\ []) do
    case insert_authorized?(row, opts, :contract) do
      :ok ->
        case permissive_contract_refusal(row, opts) do
          :ok ->
            case rebuild_contract(row) do
              {:ok, rebuilt} -> do_insert_contract(rebuilt)
              {:error, _} = error -> error
            end

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  defp rebuild_contract(%{"contract_ref" => ref} = row) when is_binary(ref) do
    case Regex.run(~r/\A(.+) sha256:([0-9a-fA-F]{64})\z/, ref) do
      [_, path, hex] when not is_nil(path) ->
        if String.contains?(path, " sha256:") or Regex.match?(~r/\s/, path) do
          {:error, "invalid contract_ref #{inspect(ref)}: path must not contain whitespace or a digest"}
        else
          rebuilt =
          contract_row(%{
            "contract_id" => row["contract_id"],
            "product_id" => row["product_id"],
            "dataset" => row["dataset"],
            "version" => row["version"],
            "contract_path" => path,
            "contract_sha256" => hex,
            "declared_at" => row["declared_at"],
            "checks" => row["checks"],
            "contract_content" => row["contract_content"]
          })

        if rebuilt["contract_ref"] == ref and
             rebuilt["contract_id"] == row["contract_id"] and
             rebuilt["product_id"] == row["product_id"] and
             rebuilt["dataset"] == row["dataset"] and
             rebuilt["version"] == to_string(row["version"]) do
          {:ok, rebuilt}
        else
          {:error, "contract row does not match its composed contract_ref"}
        end
        end

      _ ->
        {:error, "invalid contract_ref #{inspect(ref)}: must be \"<path> sha256:<64-hex>\""}
    end
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  defp rebuild_contract(_row), do: {:error, "contract row must carry a valid contract_ref"}

  # F-6: a contract may only be registered for an existing product
  # (on the live plane); contracts for unregistered products never persist.
  defp product_registered?(product_id) do
    if Ledger.enabled?() do
      case fetch_product(product_id) do
        {:ok, _row} -> :ok
        _ -> {:error, "product #{inspect(product_id)} is not registered"}
      end
    else
      :ok
    end
  end

  defp do_insert_contract(row) do
    with :ok <- product_registered?(row["product_id"]) do
      do_insert_contract_checked(row)
    end
  end

  defp do_insert_contract_checked(row) do
    case fetch_contract_version(row["contract_id"], row["product_id"], row["dataset"], row["version"]) do
      {:ok, _existing} ->
        {:error,
         "duplicate contract version: #{row["contract_id"]} #{row["product_id"]}/#{row["dataset"]}@#{row["version"]}"}

      :none ->
        case Ledger.exec(
               "INSERT INTO continuum_data_contracts (contract_id, product_id, dataset, version, contract_ref, declared_at) " <>
                 "VALUES (#{lit(row["contract_id"])}, #{lit(row["product_id"])}, #{lit(row["dataset"])}, " <>
                 "#{lit(row["version"])}, #{lit(row["contract_ref"])}, #{lit(row["declared_at"])})"
             ) do
          :ok -> :ok
          {:error, _} = error ->
            case fetch_contract_version(row["contract_id"], row["product_id"], row["dataset"], row["version"]) do
              {:ok, _existing} ->
                {:error,
                 "duplicate contract version: #{row["contract_id"]} #{row["product_id"]}/#{row["dataset"]}@#{row["version"]}"}

              _ ->
                error
            end
        end

      {:error, _} = error ->
        error
    end
  end

  # F-38: fetch args are validated as segments/versions BEFORE any
  # lit() interpolation — escaping alone is never the only guard.
  defp fetch_segment(value, label) do
    {:ok, valid_segment!(value, label)}
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  defp fetch_version(value) do
    {:ok, valid_version!(value)}
  rescue
    e in ArgumentError -> {:error, e.message}
  end

  @doc "Fetch the exact contract-version row by its full primary key."
  def fetch_contract_version(contract_id, product_id, dataset, version) do
    with {:ok, contract_id} <- fetch_segment(contract_id, "contract"),
         {:ok, product_id} <- fetch_segment(product_id, "product"),
         {:ok, dataset} <- fetch_segment(dataset, "dataset"),
         {:ok, version} <- fetch_version(version) do
      where =
        "contract_id = #{lit(contract_id)} AND product_id = #{lit(product_id)} " <>
          "AND dataset = #{lit(dataset)} AND version = #{lit(version)}"

      case Ledger.query(
             "SELECT contract_id, product_id, dataset, version, contract_ref, declared_at " <>
               "FROM continuum_data_contracts WHERE #{where}"
           ) do
        {:ok, [row | _]} -> {:ok, contract_from_row(row)}
        {:ok, []} -> :none
        {:error, _} = error -> error
      end
    end
  end

  # ------------------------------------------------------------------
  # Reads

  @doc "Fetch one product registration: `{:ok, row} | :none | {:error, _}`."
  def fetch_product(product_id) do
    with {:ok, product_id} <- fetch_segment(product_id, "product") do
      case Ledger.query(
             "SELECT product_id, owner, domain, description, graph_id, registered_at " <>
               "FROM continuum_data_products WHERE product_id = #{lit(product_id)}"
           ) do
        {:ok, [row | _]} -> {:ok, product_from_row(row)}
        {:ok, []} -> :none
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  Fetch a contract row by contract_id alone: `{:ok, row} | :none | {:error, _}`.

  The contracts table's primary key is composite
  `(contract_id, product_id, dataset, version)`, so one contract_id
  may legitimately exist under several products/datasets. Selecting
  by contract_id alone would return an arbitrary product's row; this
  lookup therefore fails closed with `{:error, "ambiguous ..."}`
  when more than one row matches, and callers must use the exact
  `fetch_contract_version/4` (F-5).
  """
  def fetch_contract(contract_id) do
    with {:ok, contract_id} <- fetch_segment(contract_id, "contract") do
      case Ledger.query(
             "SELECT contract_id, product_id, dataset, version, contract_ref, declared_at " <>
               "FROM continuum_data_contracts WHERE contract_id = #{lit(contract_id)} " <>
               "ORDER BY product_id, dataset, version"
           ) do
        {:ok, [row]} -> {:ok, contract_from_row(row)}
        {:ok, [_ | _]} -> {:error, "ambiguous contract_id #{inspect(contract_id)}: use fetch_contract_version/4"}
        {:ok, []} -> :none
        {:error, _} = error -> error
      end
    end
  end

  @doc "Every registered product row (the mesh catalogue read)."
  def list_products(limit \\ 500)

  def list_products(limit) when is_integer(limit) and limit >= 0 do
    case Ledger.query(
           "SELECT product_id, owner, domain, description, graph_id, registered_at " <>
             "FROM continuum_data_products LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &product_from_row/1)}
      {:error, _} = error -> error
    end
  end

  def list_products(_limit), do: {:error, "limit must be a non-negative integer"}

  defp product_from_row([product_id, owner, domain, description, graph_id, registered_at]) do
    %{
      "product_id" => product_id,
      "owner" => owner,
      "domain" => domain,
      "description" => description,
      "graph_id" => graph_id,
      "registered_at" => registered_at
    }
  end

  defp contract_from_row([contract_id, product_id, dataset, version, contract_ref, declared_at]) do
    %{
      "contract_id" => contract_id,
      "product_id" => product_id,
      "dataset" => dataset,
      "version" => version,
      "contract_ref" => contract_ref,
      "declared_at" => declared_at
    }
  end

  # ------------------------------------------------------------------

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{Ledger.esc(to_string(value))}'"
end
