defmodule CosmoHost.Books.Store do
  @moduledoc """
  The Books operational store: the toolset's working state (titles,
  assets, renders, colouring sets, orders and their event streams)
  held in a supervised GenServer, with every mutation mirrored into
  the append-only `books_*` Databend tables
  (`CosmoHost.Books.Tables`) whenever the continuum ledger plane is
  enabled. Paper mode renders and plans live here; the mirror is the
  durable record. A mirror failure is kept in state and surfaced by
  `book_status` as `last_mirror_error` — never silently swallowed.
  When the ledger plane is disabled (the unit suite, a host without
  the plane) the store still operates and reports
  `durable: "ledger_disabled"`.
  """

  use GenServer

  alias CosmoHost.Books.Tables
  alias CosmoHost.Continuum.Ledger

  # ------------------------------------------------------------------
  # Client

  def start_link(_arg), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc "Reset all state (test seam and paper-mode fresh starts)."
  def reset, do: GenServer.call(__MODULE__, :reset)

  def put_title(title), do: GenServer.call(__MODULE__, {:put_title, title})
  def get_title(title_id), do: GenServer.call(__MODULE__, {:get_title, title_id})
  def list_titles, do: GenServer.call(__MODULE__, :list_titles)

  def put_asset(asset), do: GenServer.call(__MODULE__, {:put_asset, asset})
  def list_assets(filter), do: GenServer.call(__MODULE__, {:list_assets, filter})

  def put_render(render), do: GenServer.call(__MODULE__, {:put_render, render})
  def get_render(render_id), do: GenServer.call(__MODULE__, {:get_render, render_id})
  def list_renders, do: GenServer.call(__MODULE__, :list_renders)

  def put_set(set), do: GenServer.call(__MODULE__, {:put_set, set})
  def get_set(set_id), do: GenServer.call(__MODULE__, {:get_set, set_id})

  def put_projection(projection), do: GenServer.call(__MODULE__, {:put_projection, projection})
  def get_projection(title_id), do: GenServer.call(__MODULE__, {:get_projection, title_id})

  def put_order(order), do: GenServer.call(__MODULE__, {:put_order, order})
  def get_order(order_id), do: GenServer.call(__MODULE__, {:get_order, order_id})
  def list_orders, do: GenServer.call(__MODULE__, :list_orders)

  def status, do: GenServer.call(__MODULE__, :status)

  @doc "A unique id with the given prefix (content-independent, monotonic)."
  def new_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end

  @doc "SHA-256 content address, the `books_*` file_ref / pdf_ref form."
  def content_ref(bytes) when is_binary(bytes) do
    "sha256:" <> Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(:ok), do: {:ok, fresh(), {:continue, :seed_profiles}}

  @impl true
  def handle_continue(:seed_profiles, state) do
    # The seeded print profiles' durable form is the ledger table;
    # a seeding failure surfaces through the mirror error fields.
    state =
      case Tables.seed_profiles() do
        :ok ->
          state

        :ledger_disabled ->
          state

        {:error, reason} ->
          %{state | mirror_errors: state.mirror_errors + 1, last_mirror_error: inspect(reason)}
      end

    {:noreply, state}
  end

  defp fresh do
    %{
      titles: %{},
      assets: %{},
      renders: %{},
      sets: %{},
      projections: %{},
      orders: %{},
      seq: 0,
      mirror_errors: 0,
      last_mirror_error: nil
    }
  end

  @impl true
  def handle_call(:reset, _from, _state), do: {:reply, :ok, fresh()}

  def handle_call({:put_title, title}, _from, state) do
    state = %{state | titles: Map.put(state.titles, title["title_id"], title)}

    state =
      mirror(state, "books_title_events", %{
        "event_id" => new_id("tev"),
        "title_id" => title["title_id"],
        "seq" => state.seq + 1,
        "kind" => "registered",
        "payload" => title,
        "at" => now(),
        "actor" => "books"
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
  end

  def handle_call({:get_title, title_id}, _from, state),
    do: {:reply, Map.fetch(state.titles, title_id), state}

  def handle_call(:list_titles, _from, state),
    do: {:reply, state.titles |> Map.values() |> Enum.sort_by(& &1["title_id"]), state}

  def handle_call({:put_asset, asset}, _from, state) do
    state = %{state | assets: Map.put(state.assets, asset["asset_id"], asset)}

    state =
      mirror(state, "books_assets", %{
        "asset_id" => asset["asset_id"],
        "title_id" => asset["title_id"],
        "kind" => asset["kind"],
        "origin" => asset["origin"],
        "rights_basis" => asset["rights_basis"],
        "disclosure_flag" => asset["disclosure_flag"],
        "qa_state" => asset["qa_state"],
        "file_ref" => asset["file_ref"],
        "supersedes_id" => asset["supersedes_id"]
      })

    {:reply, :ok, state}
  end

  def handle_call({:list_assets, filter}, _from, state) do
    assets =
      state.assets
      |> Map.values()
      |> Enum.filter(fn a ->
        Enum.all?(filter, fn {k, v} -> v == nil or a[k] == v end)
      end)
      |> Enum.sort_by(& &1["asset_id"])

    {:reply, assets, state}
  end

  def handle_call({:put_render, render}, _from, state) do
    state = %{state | renders: Map.put(state.renders, render["render_id"], render)}

    state =
      mirror(state, "books_renders", %{
        "render_id" => render["render_id"],
        "title_id" => render["title_id"],
        "edition_class" => render["edition_class"],
        "order_id" => render["order_id"],
        "profile_id" => render["profile_id"],
        "profile_version" => render["profile_version"],
        "variation_fingerprint" => render["variation_fingerprint"],
        "pdf_ref" => render["pdf_ref"],
        "preflight_verdict" => if(render["preflight"]["ok"], do: "pass", else: "fail"),
        "at" => now()
      })

    {:reply, :ok, state}
  end

  def handle_call({:get_render, render_id}, _from, state),
    do: {:reply, Map.fetch(state.renders, render_id), state}

  def handle_call(:list_renders, _from, state),
    do: {:reply, state.renders |> Map.values() |> Enum.sort_by(& &1["render_id"]), state}

  def handle_call({:put_set, set}, _from, state) do
    state = %{state | sets: Map.put(state.sets, set["set_id"], set)}

    state =
      mirror(state, "books_colouring_sets", %{
        "set_id" => set["set_id"],
        "title_id" => set["title_id"],
        "version" => set["version"],
        "design_count" => length(set["designs"] || []),
        "niche" => set["niche"],
        "state" => set["state"]
      })

    {:reply, :ok, state}
  end

  def handle_call({:get_set, set_id}, _from, state),
    do: {:reply, Map.fetch(state.sets, set_id), state}

  def handle_call({:put_projection, projection}, _from, state),
    do:
      {:reply, :ok,
       %{state | projections: Map.put(state.projections, projection["title_id"], projection)}}

  def handle_call({:get_projection, title_id}, _from, state),
    do: {:reply, Map.fetch(state.projections, title_id), state}

  def handle_call({:put_order, order}, _from, state) do
    state = %{state | orders: Map.put(state.orders, order["order_id"], order)}

    state =
      mirror(state, "books_order_events", %{
        "event_id" => new_id("oev"),
        "order_id" => order["order_id"],
        "seq" => state.seq + 1,
        "kind" => order["last_event"] || "note",
        "payload" => order,
        "at" => now(),
        "actor" => "books"
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
  end

  def handle_call({:get_order, order_id}, _from, state),
    do: {:reply, Map.fetch(state.orders, order_id), state}

  def handle_call(:list_orders, _from, state),
    do: {:reply, state.orders |> Map.values() |> Enum.sort_by(& &1["order_id"]), state}

  def handle_call(:status, _from, state) do
    status = %{
      "titles" => map_size(state.titles),
      "assets" => map_size(state.assets),
      "renders" => map_size(state.renders),
      "colouring_sets" => map_size(state.sets),
      "orders" => map_size(state.orders),
      "durable" =>
        if(Ledger.enabled?(),
          do: "ledger_mirror_databend_books_tables",
          else: "ledger_disabled"
        ),
      "state_scope" =>
        "in_memory_primary — operational state is session-scoped; the books_* ledger tables are the durable record",
      "mirror_errors" => state.mirror_errors,
      "last_mirror_error" => state.last_mirror_error
    }

    {:reply, status, state}
  end

  # ------------------------------------------------------------------
  # Internals
  #
  # Mirror discipline (DESIGN §9): the append-only event tables are
  # the truth; the snapshot tables (books_titles, books_orders) are
  # derived from them, so this store mirrors events, immutable asset
  # and render rows, and versioned set rows — never snapshot rows.

  defp mirror(state, table, row) do
    case Tables.append(table, row) do
      :ok ->
        state

      :ledger_disabled ->
        state

      {:error, reason} ->
        %{state | mirror_errors: state.mirror_errors + 1, last_mirror_error: inspect(reason)}
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
