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

    %{
      "product_id" => product_id,
      "owner" => attrs["owner"] || "",
      "domain" => attrs["domain"] || "",
      "description" => attrs["description"] || "",
      "graph_id" => graph_id,
      "registered_at" => attrs["registered_at"] || Continuum.iso_now()
    }
  end

  # A path segment must be one non-empty segment (mirrors
  # DataMesh.valid_segment!/2): `/` would forge graph identity.
  defp valid_segment!(segment, label) when is_binary(segment) and segment != "" do
    if String.contains?(segment, "/") do
      raise ArgumentError, "invalid #{label} segment #{inspect(segment)}: must not contain \"/\""
    end

    segment
  end

  defp valid_segment!(segment, label) do
    raise ArgumentError, "invalid #{label} segment #{inspect(segment)}: must be a non-empty string"
  end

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
    # Never store a caller-supplied ref taken on trust: the ref is
    # composed only from a path plus a sha256 digest (computed from
    # content by register_contract/2). No digest, no row.
    digest =
      case attrs["contract_sha256"] do
        digest when is_binary(digest) and digest != "" -> String.replace_prefix(digest, "sha256:", "")
        _ -> raise ArgumentError, "contract_sha256 is required: a contract_ref is never taken on trust"
      end

    path =
      case attrs["contract_path"] do
        path when is_binary(path) and path != "" -> path
        _ -> raise ArgumentError, "contract_path is required to compose contract_ref"
      end

    %{
      "contract_id" => attrs["contract_id"],
      "product_id" => attrs["product_id"],
      "dataset" => attrs["dataset"],
      "version" => valid_version!(attrs["version"]),
      "contract_ref" => "#{path} sha256:#{digest}",
      "declared_at" => attrs["declared_at"] || Continuum.iso_now()
    }
  end

  # ------------------------------------------------------------------
  # Writes — insert only. There is deliberately no update/delete in
  # this module: the registry is append-only (K2).

  @doc "Insert one product registration row (append-only; a duplicate product_id is rejected)."
  def insert_product(row) do
    case fetch_product(row["product_id"]) do
      {:ok, _existing} ->
        {:error, "duplicate product_id: #{row["product_id"]}"}

      :none ->
        Ledger.exec(
          "INSERT INTO continuum_data_products (product_id, owner, domain, description, graph_id, registered_at) " <>
            "VALUES (#{lit(row["product_id"])}, #{lit(row["owner"])}, #{lit(row["domain"])}, " <>
            "#{lit(row["description"])}, #{lit(row["graph_id"])}, #{lit(row["registered_at"])})"
        )

      {:error, _} = error ->
        error
    end
  end

  @doc "Insert one contract-version registry row (append-only; a duplicate contract version is rejected)."
  def insert_contract(row) do
    case fetch_contract_version(row["contract_id"], row["product_id"], row["dataset"], row["version"]) do
      {:ok, _existing} ->
        {:error,
         "duplicate contract version: #{row["contract_id"]} #{row["product_id"]}/#{row["dataset"]}@#{row["version"]}"}

      :none ->
        Ledger.exec(
          "INSERT INTO continuum_data_contracts (contract_id, product_id, dataset, version, contract_ref, declared_at) " <>
            "VALUES (#{lit(row["contract_id"])}, #{lit(row["product_id"])}, #{lit(row["dataset"])}, " <>
            "#{lit(row["version"])}, #{lit(row["contract_ref"])}, #{lit(row["declared_at"])})"
        )

      {:error, _} = error ->
        error
    end
  end

  @doc "Fetch the exact contract-version row by its full primary key."
  def fetch_contract_version(contract_id, product_id, dataset, version) do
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

  # ------------------------------------------------------------------
  # Reads

  @doc "Fetch one product registration: `{:ok, row} | :none | {:error, _}`."
  def fetch_product(product_id) do
    case Ledger.query(
           "SELECT product_id, owner, domain, description, graph_id, registered_at " <>
             "FROM continuum_data_products WHERE product_id = #{lit(product_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, product_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
    end
  end

  @doc "Fetch one contract-version registry row: `{:ok, row} | :none | {:error, _}`."
  def fetch_contract(contract_id) do
    case Ledger.query(
           "SELECT contract_id, product_id, dataset, version, contract_ref, declared_at " <>
             "FROM continuum_data_contracts WHERE contract_id = #{lit(contract_id)}"
         ) do
      {:ok, [row | _]} -> {:ok, contract_from_row(row)}
      {:ok, []} -> :none
      {:error, _} = error -> error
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
