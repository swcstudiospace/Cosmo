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
  def list_sets, do: GenServer.call(__MODULE__, :list_sets)

  @doc "Every recorded version of a set, oldest first (W4 set lifecycle)."
  def set_versions(set_id), do: GenServer.call(__MODULE__, {:set_versions, set_id})

  def put_qa(entry), do: GenServer.call(__MODULE__, {:put_qa, entry})

  @doc """
  Atomically flag an asset into the QA queue (review F-15): if a
  flagged entry for the asset already exists it is refreshed with
  the new scan, otherwise the template entry is inserted — the
  find-or-create and the asset's `flagged` transition happen in
  one GenServer call, so concurrent scans cannot both create an
  entry. Returns the live entry.
  """
  def queue_flagged(template, asset),
    do: GenServer.call(__MODULE__, {:queue_flagged, template, asset})

  @doc """
  Atomically resolve one QA entry (review F-35/F-44): the entry
  check, the decision, the superseding of any duplicate flagged
  entries for the same asset, and the asset's qa_state transition
  happen in one GenServer call — two concurrent resolutions cannot
  interleave into a split state.
  """
  def resolve_qa(qa_id, decision, reviewer, note),
    do: GenServer.call(__MODULE__, {:resolve_qa, qa_id, decision, reviewer, note})

  def get_qa(qa_id), do: GenServer.call(__MODULE__, {:get_qa, qa_id})
  def list_qa(filter \\ %{}), do: GenServer.call(__MODULE__, {:list_qa, filter})

  @doc """
  Replay/rehydration of operational state from the ledger event
  rows (W4; the W3 remainder F-8/F-40): the event tables are the
  truth (§9), so state rebuilt from them replaces the in-memory
  entries for the same ids. Returns `:ledger_disabled` when the
  ledger plane is off — an honest no-op, never a fabricated rebuild.
  """
  def rehydrate do
    case Tables.replay_rows() do
      {:ok, rows} -> GenServer.call(__MODULE__, {:rehydrate, rows})
      other -> other
    end
  end

  @doc """
  Pure replay core of `rehydrate/0`: fold decoded ledger rows into
  a state fragment. Later event payloads win per id (events arrive
  in seq order); asset/render rows rebuild the fields their tables
  carry — a render's PDF bytes and full preflight map are not
  ledger fields, so a rehydrated render carries the verdict only.
  """
  def build_state_from_replay(rows) do
    titles = Map.new(rows["title_payloads"] || [], &{&1["title_id"], &1})
    orders = Map.new(rows["order_payloads"] || [], &{&1["order_id"], &1})
    sets = Map.new(rows["set_payloads"] || [], &{&1["set_id"], &1})
    qa = Map.new(rows["qa_payloads"] || [], &{&1["qa_id"], &1})

    # Version history folds with the live put_set semantics
    # (review F-37): a payload whose version equals the last
    # recorded version replaces it, otherwise it appends.
    set_versions =
      (rows["set_payloads"] || [])
      |> Enum.group_by(& &1["set_id"])
      |> Map.new(fn {set_id, payloads} ->
        versions =
          Enum.reduce(payloads, [], fn payload, acc ->
            if acc != [] and List.last(acc)["version"] == payload["version"] do
              List.replace_at(acc, -1, payload)
            else
              acc ++ [payload]
            end
          end)

        {set_id, versions}
      end)

    assets =
      fold_asset_rows(rows["asset_rows"] || [])

    renders =
      fold_replay_rows(rows["render_rows"] || [], fn
        [
          id,
          title_id,
          edition,
          order_id,
          profile_id,
          version,
          fingerprint,
          pdf_ref,
          verdict,
          _seq
        ] ->
          {id,
           render_from_fields(
             id,
             title_id,
             edition,
             order_id,
             profile_id,
             version,
             fingerprint,
             pdf_ref,
             verdict
           )}

        [id, title_id, edition, order_id, profile_id, version, fingerprint, pdf_ref, verdict] ->
          {id,
           render_from_fields(
             id,
             title_id,
             edition,
             order_id,
             profile_id,
             version,
             fingerprint,
             pdf_ref,
             verdict
           )}

        _malformed ->
          :skip
      end)

    %{
      titles: titles,
      orders: orders,
      sets: sets,
      qa: qa,
      set_versions: set_versions,
      assets: assets,
      renders: renders,
      # Highest ledger event seq folded into this fragment (F-7);
      # merges resume numbering above it.
      seq: rows["max_event_seq"] || 0
    }
  end

  defp render_from_fields(
         id,
         title_id,
         edition,
         order_id,
         profile_id,
         version,
         fingerprint,
         pdf_ref,
         verdict
       ) do
    %{
      "render_id" => id,
      "title_id" => title_id,
      "edition_class" => edition,
      "order_id" => order_id,
      "profile_id" => profile_id,
      "profile_version" => version,
      "variation_fingerprint" => fingerprint,
      "pdf_ref" => pdf_ref,
      "preflight" => %{"ok" => verdict == "pass", "verdict" => verdict},
      "state" => if(verdict == "pass", do: "landed", else: "held")
    }
  end

  # Asset snapshot rows are append-only: the row with the highest
  # seq for an asset wins, whatever order the ledger returns rows
  # in (review F-43/F-50). Rows from before the seq column carry
  # seq 0. Malformed rows are skipped (F-23).
  defp fold_asset_rows(rows) do
    rows
    |> Enum.reduce(%{}, fn row, acc ->
      case asset_from_row(row) do
        {id, map, seq} ->
          case acc do
            %{^id => {_old, prev_seq}} when prev_seq > seq -> acc
            _ -> Map.put(acc, id, {map, seq})
          end

        :skip ->
          acc
      end
    end)
    |> Map.new(fn {id, {map, _seq}} -> {id, map} end)
  end

  # Current rows carry the W4 geometry fields and the seq
  # (F-6/F-12/F-43); older shapes rebuild without them.
  defp asset_from_row([
         id,
         title_id,
         kind,
         origin,
         rights,
         disclosure,
         qa_state,
         file_ref,
         supersedes,
         width_px,
         height_px,
         placed_w_in,
         placed_h_in,
         style_ref,
         seq
       ]) do
    {id,
     %{
       "asset_id" => id,
       "title_id" => title_id,
       "kind" => kind,
       "origin" => origin,
       "rights_basis" => rights,
       "disclosure_flag" => disclosure,
       "qa_state" => qa_state,
       "file_ref" => file_ref,
       "supersedes_id" => supersedes,
       "width_px" => width_px,
       "height_px" => height_px,
       "placed_w_in" => placed_w_in,
       "placed_h_in" => placed_h_in,
       "style_ref" => style_ref
     }, row_seq(seq)}
  end

  defp asset_from_row([
         id,
         title_id,
         kind,
         origin,
         rights,
         disclosure,
         qa_state,
         file_ref,
         supersedes,
         width_px,
         height_px,
         placed_w_in,
         placed_h_in,
         style_ref
       ]) do
    {id,
     %{
       "asset_id" => id,
       "title_id" => title_id,
       "kind" => kind,
       "origin" => origin,
       "rights_basis" => rights,
       "disclosure_flag" => disclosure,
       "qa_state" => qa_state,
       "file_ref" => file_ref,
       "supersedes_id" => supersedes,
       "width_px" => width_px,
       "height_px" => height_px,
       "placed_w_in" => placed_w_in,
       "placed_h_in" => placed_h_in,
       "style_ref" => style_ref
     }, 0}
  end

  defp asset_from_row([
         id,
         title_id,
         kind,
         origin,
         rights,
         disclosure,
         qa_state,
         file_ref,
         supersedes
       ]) do
    {id,
     %{
       "asset_id" => id,
       "title_id" => title_id,
       "kind" => kind,
       "origin" => origin,
       "rights_basis" => rights,
       "disclosure_flag" => disclosure,
       "qa_state" => qa_state,
       "file_ref" => file_ref,
       "supersedes_id" => supersedes
     }, 0}
  end

  defp asset_from_row(_malformed), do: :skip

  defp row_seq(v) when is_integer(v), do: v
  defp row_seq(_), do: 0

  # Replay is defensive (review F-23): a row that matches no known
  # shape is skipped, never a FunctionClauseError that would take
  # the store down at boot.
  defp fold_replay_rows(rows, fun) do
    Enum.reduce(rows, %{}, fn row, acc ->
      case fun.(row) do
        :skip -> acc
        {id, value} -> Map.put(acc, id, value)
      end
    end)
  end

  def put_projection(projection), do: GenServer.call(__MODULE__, {:put_projection, projection})
  def get_projection(title_id), do: GenServer.call(__MODULE__, {:get_projection, title_id})

  def put_order(order), do: GenServer.call(__MODULE__, {:put_order, order})
  def get_order(order_id), do: GenServer.call(__MODULE__, {:get_order, order_id})
  def list_orders, do: GenServer.call(__MODULE__, :list_orders)

  @doc "Persist composed PDF bytes under their content ref (W5 artefact persistence)."
  def put_artefact(ref, bytes), do: GenServer.call(__MODULE__, {:put_artefact, ref, bytes})
  def get_artefact(ref), do: GenServer.call(__MODULE__, {:get_artefact, ref})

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

    # W4 rehydration: rebuild operational state from the ledger
    # event tables on boot (the W3 remainder). Ledger disabled (the
    # unit suite, a host without the plane) is a plain no-op.
    state =
      case Tables.replay_rows() do
        {:ok, rows} ->
          rebuilt = build_state_from_replay(rows)

          %{
            state
            | titles: Map.merge(state.titles, rebuilt.titles),
              assets: Map.merge(state.assets, rebuilt.assets),
              renders: Map.merge(state.renders, rebuilt.renders),
              sets: Map.merge(state.sets, rebuilt.sets),
              set_versions: Map.merge(state.set_versions, rebuilt.set_versions),
              qa: Map.merge(state.qa, rebuilt.qa),
              orders: Map.merge(state.orders, rebuilt.orders),
              seq: max(state.seq, rebuilt.seq),
              last_rehydrate: %{
                "titles" => map_size(rebuilt.titles),
                "assets" => map_size(rebuilt.assets),
                "renders" => map_size(rebuilt.renders),
                "colouring_sets" => map_size(rebuilt.sets),
                "qa_entries" => map_size(rebuilt.qa),
                "orders" => map_size(rebuilt.orders),
                "source" => "ledger_event_tables_at_boot"
              }
          }

        _ ->
          state
      end

    {:noreply, state}
  end

  defp fresh do
    %{
      titles: %{},
      assets: %{},
      renders: %{},
      sets: %{},
      set_versions: %{},
      qa: %{},
      projections: %{},
      orders: %{},
      artefacts: %{},
      artefact_order: [],
      seq: 0,
      mirror_errors: 0,
      last_mirror_error: nil,
      last_rehydrate: nil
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
        "supersedes_id" => asset["supersedes_id"],
        "width_px" => asset["width_px"],
        "height_px" => asset["height_px"],
        "placed_w_in" => asset["placed_w_in"],
        "placed_h_in" => asset["placed_h_in"],
        "style_ref" => asset["style_ref"],
        # Append-only snapshot rows are ordered by this seq at
        # replay, so the latest write for an asset wins (F-43).
        "seq" => state.seq + 1
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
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
        "at" => now(),
        "seq" => state.seq + 1
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
  end

  def handle_call({:get_render, render_id}, _from, state),
    do: {:reply, Map.fetch(state.renders, render_id), state}

  def handle_call(:list_renders, _from, state),
    do: {:reply, state.renders |> Map.values() |> Enum.sort_by(& &1["render_id"]), state}

  def handle_call({:put_set, set}, _from, state) do
    versions = state.set_versions[set["set_id"]] || []

    versions =
      if versions == [] or List.last(versions)["version"] != set["version"] do
        versions ++ [set]
      else
        List.replace_at(versions, -1, set)
      end

    state = %{
      state
      | sets: Map.put(state.sets, set["set_id"], set),
        set_versions: Map.put(state.set_versions, set["set_id"], versions)
    }

    state =
      mirror(state, "books_colouring_sets", %{
        "set_id" => set["set_id"],
        "title_id" => set["title_id"],
        "version" => set["version"],
        "design_count" => length(set["designs"] || []),
        "niche" => set["niche"],
        "state" => set["state"]
      })

    state =
      mirror(state, "books_colouring_set_events", %{
        "event_id" => new_id("sev"),
        "set_id" => set["set_id"],
        "seq" => state.seq + 1,
        "kind" => set["last_event"] || "registered",
        "payload" => set,
        "at" => now(),
        "actor" => "books"
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
  end

  def handle_call({:get_set, set_id}, _from, state),
    do: {:reply, Map.fetch(state.sets, set_id), state}

  def handle_call(:list_sets, _from, state),
    do: {:reply, state.sets |> Map.values() |> Enum.sort_by(& &1["set_id"]), state}

  def handle_call({:set_versions, set_id}, _from, state),
    do: {:reply, state.set_versions[set_id] || [], state}

  def handle_call({:put_qa, entry}, _from, state) do
    state = %{state | qa: Map.put(state.qa, entry["qa_id"], entry)}

    state =
      mirror(state, "books_qa_events", %{
        "event_id" => new_id("qev"),
        "qa_id" => entry["qa_id"],
        "asset_id" => entry["asset_id"],
        "seq" => state.seq + 1,
        "kind" => entry["state"] || "flagged",
        "payload" => entry,
        "at" => now(),
        "actor" => "books"
      })

    {:reply, :ok, %{state | seq: state.seq + 1}}
  end

  def handle_call({:queue_flagged, template, asset}, _from, state) do
    existing =
      state.qa
      |> Map.values()
      |> Enum.find(&(&1["asset_id"] == template["asset_id"] and &1["state"] == "flagged"))

    entry =
      if existing do
        %{existing | "flags" => template["flags"], "scan" => template["scan"]}
      else
        template
      end

    state = %{state | qa: Map.put(state.qa, entry["qa_id"], entry)}

    state =
      mirror(state, "books_qa_events", %{
        "event_id" => new_id("qev"),
        "qa_id" => entry["qa_id"],
        "asset_id" => entry["asset_id"],
        "seq" => state.seq + 1,
        "kind" => entry["state"] || "flagged",
        "payload" => entry,
        "at" => now(),
        "actor" => "books"
      })

    state = %{state | seq: state.seq + 1}
    asset = %{asset | "qa_state" => "flagged"}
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
        "supersedes_id" => asset["supersedes_id"],
        "width_px" => asset["width_px"],
        "height_px" => asset["height_px"],
        "placed_w_in" => asset["placed_w_in"],
        "placed_h_in" => asset["placed_h_in"],
        "style_ref" => asset["style_ref"],
        "seq" => state.seq + 1
      })

    {:reply, entry, %{state | seq: state.seq + 1}}
  end

  def handle_call({:resolve_qa, qa_id, decision, reviewer, note}, _from, state) do
    case Map.fetch(state.qa, qa_id) do
      :error ->
        {:reply, {:error, "unknown QA entry: #{qa_id}"}, state}

      {:ok, entry} ->
        if entry["state"] != "flagged" do
          {:reply, {:error, "QA entry #{qa_id} is already #{entry["state"]}"}, state}
        else
          entry = %{entry | "state" => decision, "reviewer" => reviewer, "note" => note}
          state = %{state | qa: Map.put(state.qa, qa_id, entry)}
          state = mirror_qa_event(state, entry)
          state = %{state | seq: state.seq + 1}

          # Duplicate flagged entries for the same asset take the
          # same decision in the same call (F-8).
          dupes =
            state.qa
            |> Map.values()
            |> Enum.filter(&(&1["asset_id"] == entry["asset_id"] and &1["state"] == "flagged"))

          state =
            Enum.reduce(dupes, state, fn dup, st ->
              dup = %{
                dup
                | "state" => decision,
                  "reviewer" => reviewer,
                  "note" => "superseded by #{qa_id}"
              }

              st = %{st | qa: Map.put(st.qa, dup["qa_id"], dup)}
              st = mirror_qa_event(st, dup)
              %{st | seq: st.seq + 1}
            end)

          state =
            case Map.fetch(state.assets, entry["asset_id"]) do
              :error ->
                state

              {:ok, asset} ->
                asset = %{asset | "qa_state" => decision}
                state = %{state | assets: Map.put(state.assets, asset["asset_id"], asset)}
                state = mirror_asset(state, asset)
                %{state | seq: state.seq + 1}
            end

          {:reply, {:ok, entry}, state}
        end
    end
  end

  def handle_call({:get_qa, qa_id}, _from, state),
    do: {:reply, Map.fetch(state.qa, qa_id), state}

  def handle_call({:list_qa, filter}, _from, state) do
    entries =
      state.qa
      |> Map.values()
      |> Enum.filter(fn e -> Enum.all?(filter, fn {k, v} -> v == nil or e[k] == v end) end)
      |> Enum.sort_by(& &1["qa_id"])

    {:reply, entries, state}
  end

  def handle_call({:rehydrate, rows}, _from, state) do
    rebuilt = build_state_from_replay(rows)

    state = %{
      state
      | titles: Map.merge(state.titles, rebuilt.titles),
        assets: Map.merge(state.assets, rebuilt.assets),
        renders: Map.merge(state.renders, rebuilt.renders),
        sets: Map.merge(state.sets, rebuilt.sets),
        set_versions: Map.merge(state.set_versions, rebuilt.set_versions),
        qa: Map.merge(state.qa, rebuilt.qa),
        orders: Map.merge(state.orders, rebuilt.orders),
        seq: max(state.seq, rebuilt.seq)
    }

    report = %{
      "titles" => map_size(rebuilt.titles),
      "assets" => map_size(rebuilt.assets),
      "renders" => map_size(rebuilt.renders),
      "colouring_sets" => map_size(rebuilt.sets),
      "qa_entries" => map_size(rebuilt.qa),
      "orders" => map_size(rebuilt.orders),
      "source" => "ledger_event_tables"
    }

    {:reply, {:ok, report}, %{state | last_rehydrate: report}}
  end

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

  # The session artefact cache is bounded (review F-5): at
  # most @max_session_artefacts distinct PDFs are held in
  # memory, oldest evicted first. Evicted bytes stay retrievable
  # from the disk write-through when one is configured; without
  # one, a fetch of an evicted ref reports artefact_missing
  # honestly rather than the host growing without bound.
  @max_session_artefacts 128

  def handle_call({:put_artefact, ref, bytes}, _from, state) do
    {artefacts, order} =
      if Map.has_key?(state.artefacts, ref) do
        {Map.put(state.artefacts, ref, bytes), state.artefact_order}
      else
        order = state.artefact_order ++ [ref]
        artefacts = Map.put(state.artefacts, ref, bytes)

        if length(order) > @max_session_artefacts do
          [evict | rest] = order
          {Map.delete(artefacts, evict), rest}
        else
          {artefacts, order}
        end
      end

    {:reply, :ok, %{state | artefacts: artefacts, artefact_order: order}}
  end

  def handle_call({:get_artefact, ref}, _from, state),
    do: {:reply, Map.fetch(state.artefacts, ref), state}

  def handle_call(:status, _from, state) do
    status = %{
      "titles" => map_size(state.titles),
      "assets" => map_size(state.assets),
      "renders" => map_size(state.renders),
      "colouring_sets" => map_size(state.sets),
      "colouring_set_versions" =>
        state.set_versions |> Map.values() |> Enum.map(&length/1) |> Enum.sum(),
      "qa_queue" => map_size(state.qa),
      "qa_open" => state.qa |> Map.values() |> Enum.count(&(&1["state"] == "flagged")),
      "last_rehydrate" => state.last_rehydrate,
      "orders" => map_size(state.orders),
      "artefacts" => map_size(state.artefacts),
      "artefact_bytes" => state.artefacts |> Map.values() |> Enum.map(&byte_size/1) |> Enum.sum(),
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

  defp mirror_qa_event(state, entry) do
    mirror(state, "books_qa_events", %{
      "event_id" => new_id("qev"),
      "qa_id" => entry["qa_id"],
      "asset_id" => entry["asset_id"],
      "seq" => state.seq + 1,
      "kind" => entry["state"] || "flagged",
      "payload" => entry,
      "at" => now(),
      "actor" => "books"
    })
  end

  defp mirror_asset(state, asset) do
    mirror(state, "books_assets", %{
      "asset_id" => asset["asset_id"],
      "title_id" => asset["title_id"],
      "kind" => asset["kind"],
      "origin" => asset["origin"],
      "rights_basis" => asset["rights_basis"],
      "disclosure_flag" => asset["disclosure_flag"],
      "qa_state" => asset["qa_state"],
      "file_ref" => asset["file_ref"],
      "supersedes_id" => asset["supersedes_id"],
      "width_px" => asset["width_px"],
      "height_px" => asset["height_px"],
      "placed_w_in" => asset["placed_w_in"],
      "placed_h_in" => asset["placed_h_in"],
      "style_ref" => asset["style_ref"],
      "seq" => state.seq + 1
    })
  end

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
