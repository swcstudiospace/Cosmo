defmodule CosmoHost.Books.Tables do
  @moduledoc """
  The durable form of the Books ledger (DESIGN §9): the ten
  `books_*` Databend tables in the host's DDL style (the W4
  colouring-set and QA event tables joined the original eight) —
  `CREATE TABLE IF NOT EXISTS` with `VARCHAR` columns (Databend
  enforces no primary keys; key discipline is the writer's, as with
  the continuum ledger). Event tables are append-only; snapshot
  tables are derived. `ensure_tables/0` is idempotent and a no-op
  returning `:ledger_disabled` when the ledger plane is off — the
  operational store (`CosmoHost.Books.Store`) mirrors into these
  tables whenever the plane is enabled.
  """

  alias CosmoHost.Continuum.Ledger

  @ddl [
    """
    CREATE TABLE IF NOT EXISTS books_titles (
        title_id VARCHAR NOT NULL, node_id VARCHAR, format_class VARCHAR,
        age_band VARCHAR, story_source_version BIGINT, catalogue_sku VARCHAR,
        state VARCHAR, updated_at VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_title_events (
        event_id VARCHAR NOT NULL, title_id VARCHAR, seq BIGINT, kind VARCHAR,
        payload VARCHAR, at VARCHAR, actor VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_assets (
        asset_id VARCHAR NOT NULL, title_id VARCHAR, kind VARCHAR, origin VARCHAR,
        rights_basis VARCHAR, disclosure_flag BOOLEAN, qa_state VARCHAR,
        file_ref VARCHAR, supersedes_id VARCHAR,
        width_px BIGINT, height_px BIGINT, placed_w_in DOUBLE, placed_h_in DOUBLE,
        style_ref VARCHAR, seq BIGINT
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_print_profiles (
        profile_version BIGINT, profile_id VARCHAR, channel VARCHAR, trim VARCHAR,
        bleed_in DOUBLE, margin_table VARCHAR, page_min BIGINT, page_max BIGINT,
        colour_model VARCHAR, dpi_floor BIGINT, verified_against VARCHAR,
        retired_at VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_renders (
        render_id VARCHAR NOT NULL, title_id VARCHAR, edition_class VARCHAR,
        order_id VARCHAR, profile_id VARCHAR, profile_version BIGINT,
        variation_fingerprint VARCHAR, pdf_ref VARCHAR, preflight_verdict VARCHAR,
        at VARCHAR, seq BIGINT
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_colouring_sets (
        set_id VARCHAR NOT NULL, title_id VARCHAR, version BIGINT,
        design_count BIGINT, niche VARCHAR, state VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_orders (
        order_id VARCHAR NOT NULL, node_id VARCHAR, title_id VARCHAR, channel VARCHAR,
        personalisation VARCHAR, render_id VARCHAR, fulfil_state VARCHAR,
        partner VARCHAR, partner_ref VARCHAR, updated_at VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_order_events (
        event_id VARCHAR NOT NULL, order_id VARCHAR, seq BIGINT, kind VARCHAR,
        payload VARCHAR, at VARCHAR, actor VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_colouring_set_events (
        event_id VARCHAR NOT NULL, set_id VARCHAR, seq BIGINT, kind VARCHAR,
        payload VARCHAR, at VARCHAR, actor VARCHAR
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS books_qa_events (
        event_id VARCHAR NOT NULL, qa_id VARCHAR, asset_id VARCHAR, seq BIGINT,
        kind VARCHAR, payload VARCHAR, at VARCHAR, actor VARCHAR
    )
    """
  ]

  @tables ~w(books_titles books_title_events books_assets books_print_profiles
             books_renders books_colouring_sets books_orders books_order_events
             books_colouring_set_events books_qa_events)

  def ddl, do: @ddl

  # W4 geometry columns for tables created before they existed
  # (review F-6/F-12): CREATE TABLE IF NOT EXISTS never alters an
  # existing table, so the columns are added idempotently — the
  # same pattern as event_currents' registry.
  @asset_geometry_alters [
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS width_px BIGINT",
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS height_px BIGINT",
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS placed_w_in DOUBLE",
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS placed_h_in DOUBLE",
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS style_ref VARCHAR",
    # Snapshot-row ordering for replay (review F-43): rows written
    # before this column existed carry NULL seq and fold as seq 0.
    "ALTER TABLE books_assets ADD COLUMN IF NOT EXISTS seq BIGINT",
    "ALTER TABLE books_renders ADD COLUMN IF NOT EXISTS seq BIGINT"
  ]

  @doc "Create the books_* tables if the ledger plane is enabled."
  @spec ensure_tables() :: :ok | :ledger_disabled | {:error, term()}
  def ensure_tables do
    if Ledger.enabled?() do
      Enum.reduce_while(@ddl ++ @asset_geometry_alters, :ok, fn sql, :ok ->
        case Ledger.exec(sql) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    else
      :ledger_disabled
    end
  end

  @doc """
  Append one row (a column => value map of binaries/integers) to a
  books_* table when the ledger plane is enabled. Returns `:ok`,
  `:ledger_disabled`, or `{:error, reason}` — the caller decides how
  to surface a mirror failure; it is never silently swallowed by
  this module.
  """
  @spec append(String.t(), map()) :: :ok | :ledger_disabled | {:error, term()}
  def append(table, row) when table in @tables do
    if Ledger.enabled?() do
      case ensure_once() do
        :ok ->
          cols = Map.keys(row)
          values = Enum.map(cols, fn col -> sql_value(Map.fetch!(row, col)) end)

          sql =
            "INSERT INTO #{table} (#{Enum.join(cols, ", ")}) VALUES (#{Enum.join(values, ", ")})"

          Ledger.exec(sql)

        other ->
          other
      end
    else
      :ledger_disabled
    end
  end

  def append(table, _row), do: {:error, "not a books table: #{table}"}

  # DDL is issued once per VM, not per row: CREATE TABLE IF NOT
  # EXISTS is idempotent, and re-issuing eight statements inside
  # every Store call only serialised the store on DDL round trips.
  defp ensure_once do
    if :persistent_term.get({__MODULE__, :ensured}, false) do
      :ok
    else
      case ensure_tables() do
        :ok ->
          :persistent_term.put({__MODULE__, :ensured}, true)
          :ok

        other ->
          other
      end
    end
  end

  @doc """
  Mirror the seeded print profiles (§3) to `books_print_profiles`,
  once per VM. Profiles are static seed data; their durable form is
  this ledger table.
  """
  @spec seed_profiles() :: :ok | :ledger_disabled | {:error, term()}
  def seed_profiles do
    if :persistent_term.get({__MODULE__, :profiles_seeded}, false) do
      :ok
    else
      results =
        Enum.map(CosmoHost.Books.Profiles.list(), fn p ->
          append("books_print_profiles", %{
            "profile_id" => p["profile_id"],
            "profile_version" => p["profile_version"],
            "channel" => p["channel"],
            "trim" => p["trim"],
            "bleed_in" => p["bleed_in"],
            "margin_table" => p["margin_table"],
            "page_min" => p["page_min"],
            "page_max" => p["page_max"],
            "colour_model" => p["colour_model"],
            "dpi_floor" => p["dpi_floor"],
            "verified_against" => p["verified_against"],
            "retired_at" => nil
          })
        end)

      cond do
        Enum.all?(results, &(&1 == :ok)) ->
          :persistent_term.put({__MODULE__, :profiles_seeded}, true)
          :ok

        Enum.all?(results, &(&1 == :ledger_disabled)) ->
          :ledger_disabled

        true ->
          {:error, "profile seeding incomplete: #{inspect(results)}"}
      end
    end
  end

  @doc """
  Read back the event/immutable rows the replay/rehydration path
  (W4, W3 remainder F-8/F-40) rebuilds operational state from:
  title and order event payloads (full records, JSON), colouring
  set event payloads (full set records, JSON), QA event payloads,
  asset rows and render rows. Returns `:ledger_disabled` when the
  ledger plane is off — rehydration is then an honest no-op, never
  a fabricated rebuild.
  """
  @spec replay_rows() :: {:ok, map()} | :ledger_disabled | {:error, term()}
  def replay_rows do
    if Ledger.enabled?() do
      with :ok <- ensure_once(),
           {:ok, title_rows} <-
             Ledger.query("SELECT seq, payload FROM books_title_events ORDER BY seq"),
           {:ok, order_rows} <-
             Ledger.query("SELECT seq, payload FROM books_order_events ORDER BY seq"),
           {:ok, set_rows} <-
             Ledger.query("SELECT seq, payload FROM books_colouring_set_events ORDER BY seq"),
           {:ok, qa_rows} <-
             Ledger.query("SELECT seq, payload FROM books_qa_events ORDER BY seq"),
           {:ok, asset_rows} <-
             Ledger.query(
               "SELECT asset_id, title_id, kind, origin, rights_basis, disclosure_flag, qa_state, file_ref, supersedes_id, width_px, height_px, placed_w_in, placed_h_in, style_ref, seq FROM books_assets ORDER BY seq"
             ),
           {:ok, render_rows} <-
             Ledger.query(
               "SELECT render_id, title_id, edition_class, order_id, profile_id, profile_version, variation_fingerprint, pdf_ref, preflight_verdict, seq FROM books_renders ORDER BY seq"
             ) do
        {title_payloads, title_seq} = decode_payloads(title_rows)
        {order_payloads, order_seq} = decode_payloads(order_rows)
        {set_payloads, set_seq} = decode_payloads(set_rows)
        {qa_payloads, qa_seq} = decode_payloads(qa_rows)

        {:ok,
         %{
           "title_payloads" => title_payloads,
           "order_payloads" => order_payloads,
           "set_payloads" => set_payloads,
           "qa_payloads" => qa_payloads,
           # The highest event seq replayed (review F-7): the store
           # resumes numbering above it, so post-restart events can
           # never reuse a seq already in the ledger.
           "max_event_seq" => Enum.max([title_seq, order_seq, set_seq, qa_seq]),
           "asset_rows" => asset_rows,
           "render_rows" => render_rows
         }}
      end
    else
      :ledger_disabled
    end
  end

  # Rows arrive as [seq, payload]; returns {payloads, max_seq}.
  # Prepend + reverse keeps the fold linear (review F-22).
  defp decode_payloads(rows) do
    {payloads, max_seq} =
      Enum.reduce(rows, {[], 0}, fn
        [seq, payload], {payloads, max_seq} when is_binary(payload) ->
          case Jason.decode(payload) do
            {:ok, decoded} when is_map(decoded) ->
              {[decoded | payloads], max(max_seq, seq_value(seq))}

            _ ->
              {payloads, max_seq}
          end

        _, acc ->
          acc
      end)

    {Enum.reverse(payloads), max_seq}
  end

  defp seq_value(v) when is_integer(v), do: v

  defp seq_value(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp seq_value(_), do: 0

  defp sql_value(v) when is_integer(v), do: Integer.to_string(v)
  defp sql_value(v) when is_float(v), do: Float.to_string(v)
  defp sql_value(v) when is_boolean(v), do: if(v, do: "true", else: "false")
  defp sql_value(v) when is_binary(v), do: "'" <> Ledger.esc(v) <> "'"
  defp sql_value(nil), do: "NULL"

  defp sql_value(v) when is_map(v) or is_list(v),
    do: "'" <> (v |> Jason.encode!() |> Ledger.esc()) <> "'"
end
