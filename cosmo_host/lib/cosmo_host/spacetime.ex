defmodule CosmoHost.Spacetime do
  @moduledoc """
  The Spacetime Kernel's host twin (Spacetime Kernel SPEC 1.0.0;
  50-upgrades W3, L-07 — until now only its SPEC.md existed as data
  under `priv/spec/spacetime/`, and the CognitiveOS facade spoke of
  this module as its peer twin).

  Spacetime is the peer context layer over the Continuum Kernel: it
  answers *what context does this phase work from?* It adds **no
  state and no event** to the Continuum Kernel (§1): a collapse is
  a record *about* a GATE or LAND transition, keyed to that
  transition's seq, and `Assemble` is read-only with respect to the
  kernel (I1).

  Layout (the layout `CosmoHost.Cognitiveos`'s moduledoc describes
  as mirroring this twin):

    * `CosmoHost.Spacetime.Canonical` — §4 canonical serialisation
      and hashes (one shared implementation, I10);
    * `CosmoHost.Spacetime.Assembly` — the pure assembly function A
      (§5): ordered, budgeted, provenance-total assembly over an
      injected record view;
    * `CosmoHost.Spacetime.Store` — the pure insert-only artefact
      store (§11's tables modelled in memory, the Rattle kernel's
      `ArtefactStore` twin): record assembly, gate/land collapse,
      coupling propagation, the settled predicate, decay reports;
    * `CosmoHost.Spacetime.Tables` — the durable form: the three
      insert-only Databend tables of §11, Ledger-backed.

  The live functions below compose the pure store with the tables:
  the kernel `Driver` has driven the transition (its §6 order
  unchanged) and the collapse is then recorded against the real
  ledger — the assembly artefact written in the same operation if
  absent (§6.2), the `spacetime.collapse` receipt seeded through
  the driver, the collapse row inserted. If the kernel transition
  refuses, no collapse is written (§6.4) — these functions are only
  ever called after a landed GATE or LAND.
  """

  alias CosmoHost.Continuum.{Driver, Ledger}
  alias CosmoHost.Spacetime.{Assembly, Store, Tables}

  # ------------------------------------------------------------------
  # Pure operations (delegated)

  defdelegate assemble(node_id, graph_id, cut, params, view), to: Assembly
  defdelegate new_store(), to: Store, as: :new
  defdelegate record_assembly(store, field), to: Store
  defdelegate fetch_assembly(store, assembly_id), to: Store
  defdelegate collapse_id(node_id, transition_seq, kind), to: Store
  defdelegate collapse_at_gate(store, view, field, gate_transition, receipt_id), to: Store
  defdelegate collapse_at_land(store, view, field, land_transition, receipt_id), to: Store
  defdelegate field_status(store, field, node_state \\ nil), to: Store
  defdelegate dependents(store, ref), to: Store
  defdelegate propagate_change(store, change, landed_nodes), to: Store
  defdelegate settled?(field, reconciler_counts), to: Store
  defdelegate decay_report(field, evaluated_at_cut, current_view), to: Store
  defdelegate ensure_tables(), to: Tables

  # ------------------------------------------------------------------
  # Live recording (plane-backed; the pure guards are Store's)

  @doc "The deterministic receipt id a collapse writes under (§6.2)."
  def collapse_receipt_id(node_id, transition_seq, kind) do
    "stc-" <>
      escape_component(node_id) <>
      "-" <> Integer.to_string(transition_seq) <> "-" <> escape_component(kind) <> "-receipt"
  end

  # Percent-escaping `-` and the structural separators makes the
  # encoding injective: distinct (node, seq, kind) triples never
  # collide (e.g. "g/n" vs "g-n"). The CognitiveOS facade's
  # emergence_receipt_id uses the same scheme.
  defp escape_component(value) do
    value
    |> String.codepoints()
    |> Enum.map_join("", fn
      "%" -> "%25"
      "-" -> "%2D"
      "/" -> "%2F"
      "@" -> "%40"
      ":" -> "%3A"
      char -> char
    end)
  end

  @doc """
  Record an assembly artefact against the live ledger (§6.1):
  `:inserted`, or `:already_recorded` when the same `assembly_id`
  is already held — recording is idempotent and never overwrites.
  """
  @spec record_assembly_live(map()) :: {:ok, :inserted | :already_recorded} | {:error, term()}
  def record_assembly_live(field) do
    with :ok <- Tables.ensure_tables() do
      case Tables.insert_assembly(field) do
        :inserted ->
          {:ok, :inserted}

        :already_recorded ->
          verify_same_field(field)

        {:error, _} = error ->
          error
      end
    end
  end

  # An already-recorded id is the same field only if the presented
  # field's identity content (everything but the id itself and
  # the derived status) equals the stored row's: a caller
  # presenting mutated contents under a recorded id is refused,
  # never silently collapsed onto the stored field.
  defp verify_same_field(field) do
    case Tables.fetch_assembly(field["assembly_id"]) do
      {:ok, stored} ->
        if CosmoHost.Spacetime.Canonical.encode(identity_content(stored)) ==
             CosmoHost.Spacetime.Canonical.encode(identity_content(field)) do
          {:ok, :already_recorded}
        else
          {:error, :field_mismatch}
        end

      :none ->
        {:error, :field_mismatch}

      {:error, _} = error ->
        error
    end
  end

  defp identity_content(field), do: Map.drop(field, ["assembly_id", "status"])

  @doc """
  Gate collapse against the live ledger, after the driver has
  driven the GATE transition: the pure guards run against the
  recorded transition (its question read from the record itself,
  never trusted from the caller), the assembly artefact is written
  in the same operation if absent (§6.2), the `spacetime.collapse`
  receipt is seeded, and the collapse row is inserted.
  """
  @spec collapse_at_gate_live(map(), pos_integer()) ::
          {:ok, map()} | {:refusal, String.t()} | {:error, term()}
  def collapse_at_gate_live(field, seq) do
    with {:ok, _outcome} <- record_assembly_live(field),
         {:ok, view} <- live_view(field["node_id"]),
         {:ok, store} <- hydrate(field) do
      receipt_id = collapse_receipt_id(field["node_id"], seq, "gate")
      transition = %{"seq" => seq, "question" => view_question(view, field["node_id"], seq)}

      case Store.collapse_at_gate(store, view, field, transition, receipt_id) do
        {:ok, _store, record} -> persist_collapse(field, record)
        {:refusal, "duplicate_collapse"} -> complete_or_refuse(field, "gate", seq)
        {:refusal, _} = refusal -> refusal
      end
    end
  end

  @doc """
  Land collapse against the live ledger, after the driver has
  driven the LAND transition. The Spacetime driver-layer rule
  (§6.4): the field must be **current** and **settled** at the LAND
  cut — supplied by the caller as `land_facts`
  (`%{"current" => _, "settled" => _}`, computed from the record:
  current per §3, settled per §8), checked in the pure store; a
  stale or unsettled field is a named refusal, never a mirrored
  collapse. NAMED LIMITATION: this live function does not recompute
  the two facts — the supersession facts "current" turns on are
  view-side (§3) and are not persisted anywhere the function can
  re-derive them from, so the caller must compute them from the
  record (the reconciler's counts for settled; the §3 comparison
  for current) and stands behind them; the pure store enforces
  the guard on the facts it is given, and the guard itself is
  unit-tested against both values. This rule does not amend the
  kernel's LAND evidence guard (§1), which the driver has already
  applied in full.
  """
  @spec collapse_at_land_live(map(), pos_integer(), String.t(), map()) ::
          {:ok, map()} | {:refusal, String.t()} | {:error, term()}
  def collapse_at_land_live(field, seq, evidence_ref, land_facts) do
    with {:ok, _outcome} <- record_assembly_live(field),
         {:ok, view} <- live_view(field["node_id"]),
         {:ok, store} <- hydrate(field) do
      view = Map.put(view, :land_facts, land_facts)
      receipt_id = collapse_receipt_id(field["node_id"], seq, "land")
      transition = %{"seq" => seq, "evidence_ref" => evidence_ref}

      case Store.collapse_at_land(store, view, field, transition, receipt_id) do
        {:ok, _store, record} -> persist_collapse(field, record)
        {:refusal, "duplicate_collapse"} -> complete_or_refuse(field, "land", seq)
        {:refusal, _} = refusal -> refusal
      end
    end
  end

  @doc """
  Coupling propagation against the live ledger (§7): scan every
  recorded assembly for `Dependents(p)`, write one mark per
  non-landed dependent. `landed_nodes` is the caller's set of
  landed node ids (landed nodes are never marked — I6, §7.3).
  Returns the marks written.
  """
  @spec propagate_change_live(map(), MapSet.t() | [String.t()]) ::
          {:ok, [map()]} | {:error, term()}
  def propagate_change_live(change, landed_nodes) do
    with :ok <- Tables.ensure_tables(),
         {:ok, fields} <- Tables.fetch_all_assemblies(),
         {:ok, recorded_marks} <- Tables.fetch_all_marks() do
      # Hydrate the recorded marks too: the pure dedup can only
      # judge the record as it stands if the marks already in the
      # tables are in the store it runs against — otherwise a
      # retried propagation reports old marks as newly written.
      store =
        Enum.reduce(fields, Store.new(), fn field, store ->
          {_outcome, store} = Store.record_assembly(store, field)
          store
        end)

      store = Enum.reduce(recorded_marks, store, &Store.load_mark(&2, &1))

      case Store.propagate_change(store, change, landed_nodes) do
        {:ok, _store, marks} ->
          Enum.reduce_while(marks, {:ok, marks}, fn mark, {:ok, _} ->
            case Tables.insert_mark(mark) do
              :ok -> {:cont, {:ok, marks}}
              :already_recorded -> {:cont, {:ok, marks}}
              {:error, _} = error -> {:halt, error}
            end
          end)

        {:error, _} = error ->
          error
      end
    end
  end

  # The live view for a node's collapses: its recorded transitions,
  # keyed as the pure store consumes them. A GATE row's question is
  # its record note (the Machine carries the question as the GATE
  # record's note); a LAND row's evidence is its evidence_ref column.
  defp live_view(node_id) do
    case Ledger.transitions(node_id) do
      {:ok, rows} ->
        transitions =
          Map.new(rows, fn row ->
            {{node_id, row["seq"]},
             %{
               "event" => row["event"],
               "question" => row["note"],
               "evidence_ref" => row["evidence_ref"]
             }}
          end)

        {:ok, %{transitions: transitions}}

      {:error, _} = error ->
        error
    end
  end

  defp view_question(view, node_id, seq) do
    view |> Map.get(:transitions, %{}) |> Map.get({node_id, seq}, %{}) |> Map.get("question")
  end

  # A pure store holding the field's assembly when the tables hold
  # it, so the pure guards judge the live record, not a blank
  # slate. The duplicate-collapse guard's final word live is the
  # tables' own check (persist_collapse/2 runs it before any write);
  # the pure store's duplicate guard covers the in-memory
  # composition.
  # Hydration loads the node's recorded assembly AND its recorded
  # collapses: the pure guards (duplicate detection above all)
  # must judge the record as it stands, not a store whose
  # collapses map is empty by construction.
  defp hydrate(field) do
    with :ok <- Tables.ensure_tables(),
         {:ok, collapses} <- Tables.collapses_for_node(field["node_id"]) do
      case Tables.fetch_assembly(field["assembly_id"]) do
        {:ok, recorded} ->
          {_outcome, store} = Store.record_assembly(Store.new(), recorded)
          {:ok, Enum.reduce(collapses, store, &Store.load_collapse(&2, &1))}

        :none ->
          {:ok, Enum.reduce(collapses, Store.new(), &Store.load_collapse(&2, &1))}

        {:error, _} = error ->
          error
      end
    end
  end

  # A duplicate_collapse refusal can mean two things: the pair
  # was fully written (a genuine duplicate), or an earlier
  # attempt inserted the row and failed before seeding its
  # receipt — an interrupted write. The second is COMPLETED here,
  # not refused: the receipt id is deterministic and its detail
  # rebuilds exactly from the stored row plus the field's cut
  # (the same inputs the original seed used). Only when the
  # receipt already resolves is the duplicate genuine.
  defp complete_or_refuse(field, kind, seq) do
    collapse_id = Store.collapse_id(field["node_id"], seq, kind)

    case Tables.fetch_collapse(collapse_id) do
      {:ok, row} ->
        cond do
          # The stored row is not this field's collapse: not ours
          # to complete — the duplicate stands as a refusal.
          row["assembly_id"] != field["assembly_id"] ->
            {:refusal, "duplicate_collapse"}

          true ->
            case Ledger.lookup_evidence(row["collapse_receipt_id"]) do
              {:ok, _resolved} ->
                {:refusal, "duplicate_collapse"}

              {:error, _} = error ->
                error

              :unresolvable ->
                detail_record = %{
                  "assembly_id" => row["assembly_id"],
                  "cut" => field["cut"],
                  "evidence_ref" => row["evidence_ref"],
                  "transition_seq" => row["transition_seq"]
                }

                case Driver.seed_receipt(
                       row["collapse_receipt_id"],
                       "spacetime.collapse",
                       kind,
                       Store.receipt_detail(detail_record)
                     ) do
                  {:ok, _receipt} ->
                    # Return the same record shape the success
                    # path returns (the pure record), not the
                    # bare storage row: the cut and field hash
                    # ride along from the presented field.
                    {:ok,
                     Map.merge(row, %{
                       "cut" => field["cut"],
                       "field_hash" => row["assembly_id"]
                     })}

                  {:error, _} = error ->
                    error
                end
            end
        end

      :none ->
        {:refusal, "duplicate_collapse"}

      {:error, _} = error ->
        error
    end
  end

  # The assembly is recorded first when absent (§6.2: the field
  # exists or is written in the same operation as the collapse).
  # The collapse row is then inserted BEFORE the receipt is
  # seeded: the §11 row is the collapse's durable record, and the
  # seeded receipt's id is deterministic, so a seeding failure
  # after the insert leaves a row citing an id that a retry
  # completes (see complete_or_refuse/3) — while seeding first
  # could leave an orphan receipt citing a collapse that was
  # never recorded.
  defp persist_collapse(field, record) do
    with {:ok, _outcome} <- record_assembly_live(field),
         :ok <- Tables.check_collapse_absent(record["collapse_id"]),
         :ok <- Tables.insert_collapse(record),
         {:ok, _receipt} <-
           Driver.seed_receipt(
             record["collapse_receipt_id"],
             "spacetime.collapse",
             record["kind"],
             Store.receipt_detail(record)
           ) do
      {:ok, record}
    else
      {:error, "duplicate_collapse"} -> {:refusal, "duplicate_collapse"}
      {:error, _} = error -> error
    end
  end
end
