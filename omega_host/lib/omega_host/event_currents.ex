defmodule OmegaHost.EventCurrents do
  @moduledoc """
  The Event Currents Continuum (W1 design, built in W4): a domain
  layer on the existing continuum kernel. It adds **no state and no
  event** — the travellers (stream definitions, subscriptions,
  consumer progress, relays) move through the kernel's five states on
  its nine events, driven through `OmegaHost.Continuum.Driver` under
  the SPEC §6 discipline, exactly like every other continuum in this
  host.

  ## Shape

  One graph per stream: graph id `event-currents/<stream>`, node ids
  `<graph>/<node>` in the design's shapes —

    * `stream`       — `event-currents/<stream>/stream`
    * `subscription` — `event-currents/<stream>/sub-<consumer>`
    * `epoch`        — `event-currents/<stream>/epoch-<consumer>-<n>`
    * `relay`        — `event-currents/<stream>/relay-<name>`

  Node type is carried in the node id and in the registry row
  (`OmegaHost.EventCurrents.Registry`), and in the machine context's
  existing `title` (see `node_spec/1`) — the kernel context shape is
  unchanged, and no kernel module is modified.

  One host convention shapes the wiring: `Continuum.graph_of/1`
  takes a node id's **first segment** as its ledger graph key, so
  every currents node carries the ledger graph key `event-currents`,
  and the currents' outcome-typed evidence policy is declared on
  that key as well as on each stream graph — that is what makes the
  *default* `OmegaHost.Learning.LandGuard` lookup (the one the
  harness's own LAND path uses) enforce the policy for every
  currents node. The stream graph remains the currents' conformance
  scope: the `event-currents/` prefix.

  ## Rules the layer enforces

    * **Only `epoch` nodes LAND** in this build (`land/2`,
      `verify_and_land_epoch/3` refuse stream, subscription and
      relay nodes before any guard runs). A current is long-lived
      and never "finishes": what lands is a bounded epoch, with an
      independently verified checkpoint. (The design §2 retirement
      LAND for a drained stream / fulfilled subscription is not
      exercised by this build's LAND path — see the W4 summary's
      honest limits.)
    * **Consumer progress is evidence, not state.** Checkpoints live
      in receipts and in `continuum_current_checkpoints` registry
      rows; the machine never gains a progress field or a sixth
      state to hold it.
    * **A stalled or blocked current is a hold, not a failure.**
      Lag, outage and quarantine are `HOLD`/`BLOCK` with reasons
      (the reason carries the last proven checkpoint a RESUME reads);
      there is no failed state to dead-end in.
    * **LAND evidence is outcome-typed** (design §4, proposed K11):
      currents graphs are born `evidence_policy: "outcome-typed"`,
      so an epoch lands only on a checkpoint-verifier outcome with
      `verdict = pass` and `scorer_kind ∈ {verifier, gate}` — never
      on a consumer's self-report.
    * **The continuum record is not the payload traffic.** Lifecycle
      transitions are written to the existing `CONTINUUM_MACHINES`
      stream (subjects `continuum.machine.<node_id>`) through the
      Driver, exactly like every continuum; the payload streams this
      continuum *describes* live on their own JetStream streams and
      are never written by this layer (design §3's (a)/(b) split).
    * **[PROPOSED] checkpoint monotonicity** — a currents domain
      check, not kernel law: within one subscription, proven
      `consumer_seq` values strictly increase and each epoch's
      window start equals its predecessor's proven end. Implemented
      in `OmegaHost.EventCurrents.Checkpoint.monotonicity_check/3`,
      labelled proposed there and in the W4 record.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Driver, Ledger, Machine}
  alias OmegaHost.EventCurrents.{Checkpoint, Registry}
  alias OmegaHost.Learning.{LandGuard, Store}

  @host_graph "event-currents"
  @evidence_policy "outcome-typed"
  @node_types ~w(stream subscription epoch relay)

  # ------------------------------------------------------------------
  # Identity: graph + node constructors (design §1.1)

  # Segments are single id components: a `/` (or whitespace/empty)
  # in a stream/consumer/name would alias another node type, so
  # constructors fail closed instead of concatenating it.
  defp segment!(value, label) do
    if Registry.valid_segment?(value) do
      value
    else
      raise ArgumentError, "invalid #{label} segment for event-currents id: #{inspect(value)}"
    end
  end

  @doc "The stream's graph id: `event-currents/<stream>`."
  def graph_id(stream), do: @host_graph <> "/" <> segment!(stream, "stream")

  @doc "The host ledger graph key every currents node carries (`Continuum.graph_of/1`)."
  def host_graph, do: @host_graph

  @doc "The evidence policy currents graphs are born with (design §4)."
  def evidence_policy, do: @evidence_policy

  @doc "The four currents node types."
  def node_types, do: @node_types

  def stream_node(stream), do: graph_id(stream) <> "/stream"
  def subscription_node(stream, consumer), do: graph_id(stream) <> "/sub-" <> consumer_segment!(consumer)

  def epoch_node(stream, consumer, n) when is_integer(n) and n >= 0,
    do: graph_id(stream) <> "/epoch-" <> consumer_segment!(consumer) <> "-" <> Integer.to_string(n)

  # F-23: consumers ending in -<digits> would make the epoch split ambiguous.
  defp consumer_segment!(value) do
    if Registry.valid_consumer_segment?(value) do
      value
    else
      raise ArgumentError, "invalid consumer segment for event-currents id: #{inspect(value)}"
    end
  end

  def epoch_node(_stream, _consumer, n),
    do: raise(ArgumentError, "epoch number must be a non-negative integer: #{inspect(n)}")

  def relay_node(stream, name), do: graph_id(stream) <> "/relay-" <> segment!(name, "name")

  @doc "The stream a currents node id belongs to (its graph's second segment), or nil."
  def stream_of(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      [@host_graph, stream, _node] -> if Registry.valid_segment?(stream), do: stream, else: nil
      _ -> nil
    end
  end

  def stream_of(_node_id), do: nil

  @doc "The currents node type a node id names (`stream|subscription|epoch|relay`), or nil (currents prefix required)."
  def node_type(node_id) when is_binary(node_id) do
    case String.split(node_id, "/") do
      [@host_graph, stream, leaf] when stream != "" ->
        if Registry.valid_segment?(stream), do: leaf_type(leaf), else: nil

      _ ->
        nil
    end
  end

  def node_type(_node_id), do: nil

  # F-25: guarded Regex.run/case — never match? then unguarded hd().
  defp leaf_type(leaf) do
    cond do
      leaf == "stream" ->
        "stream"

      true ->
        leaf_type_guarded(leaf)
    end
  end

  defp leaf_type_guarded(leaf) do
    case Regex.run(~r/^sub-(.+)$/, leaf, capture: :all_but_first) do
      [suffix] ->
        if Registry.valid_segment?(suffix), do: "subscription", else: nil

      _ ->
        case Regex.run(~r/^epoch-(.+)-(\d+)\z/, leaf, capture: :all_but_first) do
          [consumer, _n] ->
            if Registry.valid_consumer_segment?(consumer), do: "epoch", else: nil

          _ ->
            case Regex.run(~r/^relay-(.+)$/, leaf, capture: :all_but_first) do
              [suffix] -> if Registry.valid_segment?(suffix), do: "relay", else: nil
              _ -> nil
            end
        end
    end
  end

  @doc "True when the node id names an `epoch` node — the only kind that LANDs in this build."
  def epoch_node?(node_id), do: node_type(node_id) == "epoch"

  @doc """
  The next epoch of a subscription: the `v<n+1>` epoch node. A landed
  epoch is final, so continued delivery is always a new epoch node —
  never a reopening of the landed one.
  """
  def next_epoch(stream, consumer, n), do: epoch_node(stream, consumer, n + 1)

  @doc """
  A driver-scenario node spec for a currents node: the id, a title
  that carries the node type in the machine context's existing
  `title` field (`"<type>: <leaf>"`), and the owner. Node creation
  is `Machine.new/3` via the driver — a node exists in `proposed`
  from creation (design §2), and a definition receipt
  (`tool: "event-currents.define"`) is seeded at registration.
  """
  def node_spec(node_id, owner) do
    leaf = node_id |> String.split("/") |> List.last()
    %{"id" => node_id, "title" => "#{node_type(node_id)}: #{leaf}", "owner" => owner}
  end

  # ------------------------------------------------------------------
  # Registration (registry + graph + policy)

  @doc """
  Define a stream in the currents: the registry row, the continuum
  graph, and the graph's outcome-typed evidence policy (declared on
  the stream graph and on the host graph key — see the moduledoc).
  When the definition carries `schema_content`, its sha256 is
  computed here — never taken on trust — and composed into the
  row's `schema_ref`. Returns
  `{:ok, row}` or `{:error, reason}`.

  The persistence step is injectable (`:persist_fun`, receiving the
  registry row) so the pure shape is testable with the plane
  disabled; the default writes through the ledger.
  """
  def define_stream(attrs, opts \\ [])

  def define_stream(attrs, opts) when is_map(attrs) do
    cond do
      not Registry.valid_segment?(attrs["stream_id"]) ->
        {:error, :invalid_stream_id}

      not is_nil(attrs["schema_content"]) and not is_binary(attrs["schema_content"]) ->
        {:error, :invalid_schema_content}

      not is_nil(attrs["subject_pattern"]) and not is_binary(attrs["subject_pattern"]) ->
        {:error, :invalid_subject_pattern}

      not is_nil(attrs["schema_path"]) and not is_binary(attrs["schema_path"]) ->
        {:error, :invalid_schema_path}

      not is_nil(attrs["retention"]) and not is_binary(attrs["retention"]) ->
        {:error, :invalid_retention}

      not is_nil(attrs["owner"]) and not is_binary(attrs["owner"]) ->
        {:error, :invalid_owner}

      # F-57: ownerless definitions are deletable by anyone — require an owner.
      not (is_binary(attrs["owner"]) and attrs["owner"] != "") ->
        {:error, :stream_owner_required}

      not is_nil(attrs["defined_at"]) and not is_binary(attrs["defined_at"]) ->
        {:error, :invalid_defined_at}

      is_binary(attrs["schema_content"]) and
          not (is_binary(attrs["schema_path"]) and attrs["schema_path"] != "") ->
        {:error, :invalid_schema_path}

      is_binary(attrs["subject_pattern"]) and attrs["subject_pattern"] != "" and
          not Registry.valid_subject_pattern?(attrs["subject_pattern"]) ->
        {:error, :invalid_subject_pattern}

      # F-3: pattern must be scoped to this stream — a squatted
      # definition cannot claim another stream's/victim's subjects.
      is_binary(attrs["subject_pattern"]) and attrs["subject_pattern"] != "" and
          hd(String.split(attrs["subject_pattern"], ".")) != attrs["stream_id"] ->
        {:error, :subject_pattern_stream_mismatch}

      Ledger.enabled?() and is_list(opts) and Keyword.has_key?(opts, :persist_fun) ->
        {:error, :persist_fun_not_allowed_live}

      true ->
        do_define_stream(attrs, opts)
    end
  end

  def define_stream(_attrs, _opts), do: {:error, :invalid_stream_id}

  defp do_define_stream(attrs, opts) do
    # F-46: non-list opts must not crash Keyword.get/2.
    opts = if is_list(opts), do: opts, else: []
    attrs =
      if is_binary(attrs["schema_content"]) do
        digest =
          :crypto.hash(:sha256, attrs["schema_content"])
          |> Base.encode16(case: :lower)

        attrs
        |> Map.put("schema_sha256", digest)
        |> Map.delete("schema_ref")
      else
        # F-3: no content — a caller-supplied digest is unverified;
        # drop the whole reference-only binding.
        attrs
        |> Map.delete("schema_ref")
        |> Map.delete("schema_sha256")
        |> Map.delete("schema_path")
      end

    row = Registry.stream_row(attrs)
    persist = Keyword.get(opts, :persist_fun, fn row -> default_define_stream(row, opts) end)

    case persist.(row) do
      :ok -> {:ok, row}
      {:error, _} = error -> error
    end
  end

  defp stream_absent(stream_id) do
    case Registry.fetch_stream(stream_id) do
      {:ok, _existing} -> {:error, :stream_already_defined}
      :none -> :ok
      {:error, _} = error -> error
    end
  end

  defp default_define_stream(row, opts \\ []) do
    # Insert the registry row first: a failure (incl. already-defined)
    # leaves no graph/policy/receipt side effects behind, and nothing
    # is compensated — a duplicate define must preserve the
    # pre-existing stream definition and its receipt (F-1).
    with :ok <- Registry.ensure_tables(),
         :ok <- owner_authenticated?(row, opts),
         :ok <- stream_absent(row["stream_id"]),
         :ok <- graph_owner_ok?(row),
         :ok <- Registry.insert_stream(row, opts) do
      define_stream_side_effects(row)
    else
      {:error, _} = error -> error
    end
  end

  # F-78: live definition requires authentication separate from the
  # self-asserted owner string: opts[:owner_token] must hash to the
  # host-configured sha256 for that owner, and when the host config
  # names an authorised owner for this stream_id it must match.
  # F-2: owner trust roots frozen at compile time (host config); a
  # runtime Application.put_env by a co-resident caller cannot mint
  # ownership.
  # F-6: single auth source in Registry (its compile_env roots only);
  # this facade delegates so the two can never diverge.
  defp owner_authenticated?(row, opts), do: Registry.owner_authenticated?(row, opts)

  # F-6: a pre-existing graph under a different owner must fail before
  # the stream row is inserted — compensation cannot delete it, so
  # inserting first would strand a wrong-owner graph for retries.
  defp graph_owner_ok?(row) do
    case Ledger.graphs() do
      {:ok, rows} ->
        case Enum.find(rows, &(&1["graph_id"] == row["graph_id"])) do
          nil -> :ok
          graph -> if owner_authorized?(graph["owner"], row["owner"] || ""), do: :ok, else: {:error, :stream_graph_owner_mismatch}
        end

      _ ->
        if graph_exists?(row["graph_id"]), do: {:error, :stream_graph_owner_mismatch}, else: :ok
    end
  end

  defp define_stream_side_effects(row) do
    # F-3: never snapshot/delete the shared host policy — a concurrent
    # define may create it between snapshot and compensation; deleting
    # it would downgrade LandGuard for every currents node. The host
    # policy is idempotent shared declarations and stands.
    pre_existing = %{
      graph: graph_exists?(row["graph_id"]),
      stream_policy: policy_exists?(row["graph_id"])
    }

    with :ok <- Ledger.register_graph(row["graph_id"], "Event current " <> row["stream_id"], owner_hash(row["owner"] || "")),
         :ok <- Store.declare_policy(row["graph_id"], @evidence_policy, "omega-host-event-currents"),
         :ok <- Store.declare_policy(@host_graph, @evidence_policy, "omega-host-event-currents"),
         {:ok, _seeded} <-
           Driver.seed_receipt(
             "currents-define-" <> row["stream_id"],
             "event-currents.define",
             "pass",
             Jason.encode!(%{
               "subject_pattern" => row["subject_pattern"],
               "schema_ref" => row["schema_ref"],
               "retention" => row["retention"]
             }),
             row["graph_id"]
           ) do
      :ok
    else
      other ->
        case compensate_define(row, pre_existing) do
          :ok -> other
          {:error, _} = compensation_error -> compensation_error
        end
    end
  end

  # Only reached after this call inserted the stream row: delete it,
  # the define receipt, and any graph/policy rows this call created
  # (rows that pre-existed — incl. the shared host policy — stand).
  defp compensate_define(row, pre_existing) do
    # Check every delete; surface compensation failure instead of
    # silently leaving partial state. Graph/policy rows are only
    # deleted when this call created them (pre_existing snapshot);
    # the shared host policy is never deleted when pre-existing.
    # F-7: halt at the first failure with the stream row LAST (as
    # do_undefine_stream/3) — never continue deleting after a
    # failure, so a retry can re-authorize and re-attempt the
    # idempotent deletes from the surviving rows.
    deletes =
      [
        "DELETE FROM continuum_receipts WHERE receipt_id = " <>
          "'#{Ledger.esc("currents-define-" <> row["stream_id"])}' AND correlation_id = " <>
          "'#{Ledger.esc(row["graph_id"])}' AND tool = 'event-currents.define'"
      ] ++
        (if pre_existing.graph,
           do: [],
           else: [
             "DELETE FROM continuum_graphs WHERE graph_id = '#{Ledger.esc(row["graph_id"])}' AND owner = '#{Ledger.esc(owner_hash(row["owner"] || ""))}'"
           ]) ++
        (if pre_existing.stream_policy,
           do: [],
           # F-33: only delete a policy exactly as this call declared it.
           else: ["DELETE FROM continuum_graph_policies WHERE graph_id = '#{Ledger.esc(row["graph_id"])}' AND evidence_policy = '#{Ledger.esc(@evidence_policy)}' AND declared_by = 'omega-host-event-currents'"]) ++
        [
          "DELETE FROM continuum_current_streams WHERE stream_id = '#{Ledger.esc(row["stream_id"])}' " <>
            "AND graph_id = '#{Ledger.esc(row["graph_id"])}'"
        ]
        # F-3: shared host policy intentionally never deleted here.

    failures =
      Enum.reduce_while(deletes, [], fn sql, acc ->
        case Ledger.exec(sql) do
          :ok -> {:cont, acc}
          _ -> {:halt, acc ++ [sql]}
        end
      end)

    if failures == [], do: :ok, else: {:error, {:compensation_failed, length(failures)}}
  end

  defp graph_exists?(graph_id) do
    case Ledger.query("SELECT graph_id FROM continuum_graphs WHERE graph_id = '#{Ledger.esc(graph_id)}'") do
      {:ok, [_row | _]} -> true
      {:ok, []} -> false
      _ -> true
    end
  end

  defp policy_exists?(graph_id), do: Store.policy(graph_id) != nil

  @doc """
  Open an epoch for a subscription: simply the epoch node's id —
  node creation itself (via the driver / `Machine.new/3`) is the
  opening, per design §2 (creation lands the node in `proposed`;
  `ACTIVATE` begins delivery).
  """
  def open_epoch(stream, consumer, n), do: epoch_node(stream, consumer, n)

  # ------------------------------------------------------------------
  # Lifecycle — pure machine driving (the conformance core)

  @doc """
  Drive a fresh currents node machine through `events` (pure).
  Returns `{:ok, machine, records}` or `{:refused, event, machine}`
  at the first refusal — the machine is returned unchanged by that
  event, as the kernel guarantees.
  """
  def drive_machine(node_id, title, owner, events, opts \\ []) do
    machine = Machine.new(node_id, title, owner)

    Enum.reduce_while(events, {:ok, machine, []}, fn event, {:ok, m, records} ->
      event = Map.put_new(event, "at", Continuum.iso_now())
      # F-1: LAND never forwards raw to Machine.send — it routes
      # through Checkpoint.land/3, so epoch-only, outcome-binding and
      # checkpoint-binding checks cannot be bypassed via this facade.
      result =
        if event["type"] == "LAND" do
          # Live, caller-injected lookup funs are never forwarded to
          # the LAND guard; plane-disabled they are the test seam.
          land_opts =
            if Ledger.enabled?() do
              Keyword.drop(opts, [:resolve_fun, :policy_fun, :outcome_fun, :checkpoint_fun, :receipt_fun])
            else
              opts
            end

          Checkpoint.land(m, event["evidenceRef"] || event["evidence_ref"], Keyword.put_new(land_opts, :at, event["at"]))
        else
          case Machine.send(m, event) do
            {:ok, next, record} -> {:ok, next, record}
            :refused -> :refused
          end
        end

      case result do
        {:ok, next, record} -> {:cont, {:ok, next, records ++ [record]}}
        _refused -> {:halt, {:refused, event, m}}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Lifecycle — live driver wiring (SPEC §6 via the existing Driver)

  @doc """
  Drive one kernel event on a live currents node through the Driver.
  `LAND` never forwards directly: it routes through `land/2`, so the
  epoch-only, checkpoint-verifier and outcome-typed checks cannot
  be bypassed through this facade.
  """
  def transition(node_id, event) do
    normalized = Map.new(event || %{}, fn {k, v} -> {to_string(k), v} end)

    if normalized["type"] == "LAND" do
      land(node_id, normalized["evidenceRef"] || normalized["evidence_ref"])
    else
      Driver.transition(node_id, event)
    end
  end

  @doc "BLOCK a live currents node with a reason (a hold, never terminal)."
  def block(node_id, reason), do: transition(node_id, %{"type" => "BLOCK", "reason" => reason})

  @doc """
  LAND a live currents **epoch** node under the three evidence
  layers (machine guard in the Driver's pre-check order, ledger
  resolution in the Driver, and the outcome-typed guard here,
  evaluated before the node is touched — the harness `land`
  composition). Any other node type is refused outright: only epoch
  nodes LAND in this build.
  """
  def land(node_id, evidence_ref) do
    cond do
      not epoch_node?(node_id) ->
        {:refused,
         "only epoch nodes LAND in event currents (#{node_id} is a #{node_type(node_id) || "unknown"} node)"}

      not is_binary(evidence_ref) or evidence_ref == "" ->
        {:refused, "empty evidence ref"}

      true ->
        case LandGuard.check(node_id, evidence_ref) do
          :ok ->
            case checkpoint_evidence_bound?(node_id, evidence_ref) do
              :ok ->
                # F-5: revalidate after the transition too — a racing
                # rollback deleting evidence between check and LAND
                # is surfaced loudly instead of silently landing
                # proof-less (rollback's LAND-guarded DELETEs remain
                # the in-SQL backstop).
                case Driver.transition(node_id, %{"type" => "LAND", "evidenceRef" => evidence_ref}) do
                  {:ok, record} ->
                    # F-36: revalidate BEFORE revoking the cap.
                    case checkpoint_evidence_bound?(node_id, evidence_ref) do
                      :ok ->
                        Checkpoint.revoke_seed_capability_after_landing(node_id, evidence_ref)
                        {:ok, record}

                      other ->
                        Checkpoint.revoke_seed_capability_after_landing(node_id, evidence_ref)
                        # F-5: the epoch HAS landed, so refuse/rollback
                        # shapes would invite retrying it as unlanded —
                        # but the loss must be visible to the caller,
                        # not hidden behind a plain {:ok, record}.
                        require Logger

                        warning =
                          "checkpoint evidence lost/unbound during LAND for #{node_id}: #{inspect(redact_capability(other))}; " <>
                            "node is landed — restore the evidence, do not retry as unlanded"

                        Logger.warning(warning)
                        # F-81: stay in the documented {:refused,_} contract
                        # (the warning text carries the landed record and
                        # "do not retry as unlanded" guidance).
                        {:refused, {:landed_evidence_lost, record, warning}}
                    end

                  # F-80: an unreadable-evidence Driver error is a refusal.
                  {:error, {:evidence_unreadable, _nl}} ->
                    {:refused, "evidence unreadable for #{node_id} (cannot prove LAND)"}

                  other ->
                    other
                end

              {:refused, _why} = refused -> refused
            end

          {:refused, _why} = refused ->
            refused
        end
    end
  end

  # The cited evidence must be this node's proven checkpoint: the
  # registry row for node_id names this receipt, the outcome row
  # is a verifier/gate pass bound to this node citing that
  # checkpoint, and the receipt detail proves the same sequences.
  # An old pass for another epoch therefore cannot LAND this one.
  defp checkpoint_evidence_bound?(node_id, evidence_ref) do
    with id when is_binary(id) <- LandGuard.outcome_id_from_ref(evidence_ref),
         {:ok, row} <- Registry.fetch_checkpoint(node_id),
         :ok <- bound_row?(row, node_id, id),
         {:ok, outcome} <- Store.fetch_outcome(id),
         :ok <- bound_outcome?(outcome, node_id, row),
         {:ok, receipt} <- Ledger.fetch_receipt(id),
         :ok <- bound_receipt?(receipt, node_id, row),
         :ok <- reverified_checkpoint(node_id, row, receipt) do
      :ok
    else
      {:refused, _why} = refused -> refused
      other -> {:refused, "checkpoint evidence is not bound to #{node_id}: #{inspect(other)}"}
    end
  end

  # F-2: mutual row/outcome/receipt binding is not enough — re-run
  # the verifier from the receipt detail against the proven
  # predecessor (excluding this epoch's own row) and require an
  # exact reproduction, so a forged/regressed pass cannot LAND.
  defp reverified_checkpoint(node_id, row, receipt) do
    with {:ok, subject_pattern} <- registered_subject_pattern(node_id),
         {:ok, detail} <- Jason.decode(receipt["detail"] || ""),
         {:ok, previous} <- proven_predecessor(row, node_id),
         :ok <-
           Checkpoint.reverify_evidence(
             %{
               "tool" => receipt["tool"],
               "outcome" => receipt["outcome"],
               "verdict" => receipt["outcome"],
               "checks" => detail["checks"],
               "failing" => for(c <- detail["checks"] || [], c["result"] == "fail", do: c["name"]),
               "gap" => detail["gap"],
               "detail" => detail,
               # F-84: fetched rows carry no window_start; rebuild the
               # candidate through checkpoint_row/1 (as verify/1 does)
               # so reverify_evidence/4's exact comparison can match.
               "checkpoint" => Registry.checkpoint_row(Map.put_new(row, "window_start", detail["window_start"])),
               "at" => detail["verified_at"]
             },
             row["receipt_id"],
             previous,
             subject_pattern: subject_pattern
           ),
         # F-2: fresh trusted-observer re-read at LAND time — a
         # seeded-but-unlanded row cannot LAND later on stale detail.
         :ok <- fresh_position_ok(node_id, detail) do
      :ok
    else
      _ -> {:refused, "checkpoint evidence does not re-verify for #{node_id}"}
    end
  end

  defp fresh_position_ok(node_id, detail) do
    if Ledger.enabled?() do
      # F-2: the trusted observer is resolved inside Checkpoint; it is
      # never exposed to (or supplied by) callers of this LAND path.
      Checkpoint.verify_independent_position(%{"detail" => detail}, node_id)
    else
      :ok
    end
  end

  defp proven_predecessor(row, node_id) do
    case Registry.predecessor_for(row["subscription"], row["consumer_seq"], node_id) do
      {:ok, previous} ->
        # Live, the predecessor must be proven AND landed — a seeded
        # but unlanded row never anchors a landing successor.
        if Ledger.enabled?() and not Registry.proven_predecessor?(previous) do
          {:error, :predecessor_unproven}
        else
          {:ok, previous}
        end

      :none -> {:ok, nil}
      {:error, _} -> {:error, :predecessor_unreadable}
    end
  end

  defp registered_subject_pattern(node_id) do
    case stream_of(node_id) && Registry.fetch_stream(stream_of(node_id)) do
      {:ok, stream_row} -> {:ok, stream_row["subject_pattern"]}
      _ -> if Ledger.enabled?(), do: {:error, :stream_not_defined}, else: {:ok, nil}
    end
  end

  defp bound_row?(row, node_id, receipt_id) do
    if row["epoch_node_id"] == node_id and row["receipt_id"] == receipt_id and
         is_integer(row["stream_seq"]) and row["stream_seq"] >= 0 and
         is_integer(row["consumer_seq"]) and row["consumer_seq"] >= 0 do
      :ok
    else
      {:refused, "no proven checkpoint row for #{node_id} under receipt #{receipt_id}"}
    end
  end

  defp bound_outcome?(outcome, node_id, row) do
    expected = "checkpoint:#{row["epoch_node_id"]}@consumer_seq=#{row["consumer_seq"]}"

    if outcome["outcome_id"] && outcome["node_id"] == node_id and outcome["episode_id"] == node_id and
         outcome["verdict"] == "pass" and outcome["scorer_kind"] in ["verifier", "gate"] and
         expected in (outcome["evidence_refs"] || []) do
      :ok
    else
      {:refused, "outcome evidence is not a checkpoint-verifier pass bound to #{node_id}"}
    end
  end

  defp bound_receipt?(receipt, node_id, row) do
    with {:ok, detail} <- Jason.decode(receipt["detail"] || ""),
         true <- receipt["tool"] == Checkpoint.tool(),
         true <- receipt["outcome"] == "pass" and receipt["correlation_id"] == node_id,
         true <- detail["epoch_node_id"] == node_id,
         true <- detail["subscription"] in [row["subscription"], Registry.bare_subscription(row["subscription"])],
         true <- is_integer(detail["observed_stream_seq"]) and detail["observed_stream_seq"] == row["stream_seq"],
         true <- is_integer(detail["observed_consumer_seq"]) and detail["observed_consumer_seq"] == row["consumer_seq"],
         # F-67: window must be complete in the detail itself.
         true <- is_integer(detail["window_start"]) and detail["window_end"] == detail["observed_consumer_seq"],
         true <- is_list(detail["checks"]) and Enum.all?(detail["checks"], &(&1["result"] == "pass")) do
      :ok
    else
      _ -> {:refused, "checkpoint receipt detail is not bound to #{node_id}"}
    end
  end

  @doc """
  Verify an epoch's checkpoint with the independent checkpoint
  verifier and drive its node (design §4):

    * verification **pass** — the verifier seeds its evidence
      receipt + outcome + the proven checkpoint registry row, the
      outcome-typed guard is checked, and the epoch LANDs through
      the Driver:
      `{:ok, record, %{"evidence_ref" => ref, "verification" => v}}`;
    * verification **fail** — the evidence is seeded and the epoch
      is BLOCKed with the failing checks as the reason:
      `{:blocked, record, %{...}}` — held, origin recorded, ready to
      RESUME from the last proven checkpoint and re-verify;
    * a non-epoch node is refused before anything is written.

  The verifier's independent position read happens inside this host
  function, never from the beneficiary: `input` carries only the
  consumer's `"claimed"` position (any caller-supplied `"observed"`
  is discarded), and the observed position comes from the injected
  `:observe_fun` (arity 1: `input -> observed`, or arity 2:
  `node_id, input -> observed`; a bare map or `{:ok, map}`), which in
  production reads the flow plane's stream/consumer info. Without
  an `:observe_fun` the call is refused before anything is written.
  """
  def verify_and_land_epoch(node_id, input, opts \\ []) do
    cond do
      not is_map(input) ->
        {:refused, "checkpoint input must be a map, got: #{inspect(input)}"}

      epoch_node?(node_id) ->
        case independent_observed(node_id, input, opts) do
          {:refused, _why} = refused ->
            refused

          {:ok, observed} ->
            land_verified_epoch(node_id, Map.put(input, "observed", observed), opts)
        end

      true ->
        {:refused, "only epoch nodes are verified and landed in event currents (#{node_id})"}
    end
  end

  defp independent_observed(node_id, input, opts) do
    # Live, the caller-supplied fun is ignored entirely: only the
    # internally configured observer is invoked (inside Checkpoint),
    # so presenting a copyable trusted fun authenticates nothing.
    if Ledger.enabled?() do
      stripped =
        case Checkpoint.epoch_parts(node_id) do
          {stream, consumer} ->
            %{"epoch_node_id" => node_id, "stream_subject" => stream,
              "subscription" => "event-currents/#{stream}/sub-#{consumer}"}
          _ ->
            %{"epoch_node_id" => node_id, "stream_subject" => nil, "subscription" => nil}
        end

      case Checkpoint.read_configured_position(node_id, stripped) do
        {:ok, observed} -> {:ok, observed}
        {:error, reason} -> {:refused, "independent verifier position read failed: #{inspect(reason)}"}
      end
    else
      independent_observed_disabled(node_id, opts)
    end
  end

  defp independent_observed_disabled(node_id, opts) do
    fun =
      Keyword.get(opts, :observe_fun) || Keyword.get(opts, :observed_fun) ||
        Keyword.get(opts, :observer_fun) || Keyword.get(opts, :position_fun)

    if is_nil(fun) or not is_function(fun) do
      {:refused,
       "independent verifier position read required: supply the host-configured trusted :observe_fun; " <>
         "a caller-supplied \"observed\" position is never trusted"}
    else
      # F-7: observer identity is derived from node_id, never from
      # caller-supplied input fields an echoing observer could spoof.
      stripped =
        case Checkpoint.epoch_parts(node_id) do
          {stream, consumer} ->
            %{"epoch_node_id" => node_id, "stream_subject" => stream,
              "subscription" => "event-currents/#{stream}/sub-#{consumer}"}
          _ ->
            %{"epoch_node_id" => node_id, "stream_subject" => nil, "subscription" => nil}
        end

      result =
        try do
          case Function.info(fun, :arity) do
            {:arity, 2} -> fun.(node_id, stripped)
            # F-7: arity-0 observers receive no node binding — refused.
            {:arity, 0} -> {:error, {:unsupported_observer_arity, 0}}
            {:arity, 1} -> fun.(stripped)
            {:arity, arity} -> {:error, {:unsupported_observer_arity, arity}}
          end
        rescue
          e -> {:error, {:observer_raised, e.__struct__, Exception.message(e)}}
        catch
          kind, term -> {:error, {:observer_caught, kind, term}}
        end

      case result do
        {:ok, %{} = observed} -> {:ok, stringify_keys(observed)}
        %{} = observed -> {:ok, stringify_keys(observed)}
        {:error, reason} -> {:refused, "independent verifier position read failed: #{inspect(reason)}"}
        other -> {:refused, "independent verifier position read returned no position: #{inspect(other)}"}
      end
    end
  end

  defp stringify_keys(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp land_verified_epoch(node_id, input, opts) do
    if epoch_node?(node_id) do
      case bind_live_input(node_id, input) do
        {:refused, _why} = refused ->
          refused

        {:ok, bound} ->
          case real_previous(bound) do
            {:refused, _why} = refused ->
              refused

            {:ok, input} ->
              # F-8: live receipt ids are always freshly generated.
              receipt_id = if Ledger.enabled?(), do: Checkpoint.receipt_id(), else: Keyword.get(opts, :receipt_id, Checkpoint.receipt_id())
              verification = Checkpoint.verify(Map.put(input, "receipt_id", receipt_id))
              ref = Checkpoint.evidence_ref(receipt_id)

              observe_fun =
                Keyword.get(opts, :observe_fun) || Keyword.get(opts, :observed_fun) ||
                  Keyword.get(opts, :observer_fun) || Keyword.get(opts, :position_fun)

              # F-57: live, caller observer funs are never forwarded (seed uses
              # only the configured observer); disabled keeps the test seam.
              seed_opts = if not Ledger.enabled?() and is_function(observe_fun), do: [observe_fun: observe_fun], else: []

              with {:ok, seed_capability} <- Checkpoint.seed_evidence(receipt_id, verification, node_id, seed_opts) do
                if verification["verdict"] == "pass" do
                  result =
                    # F-63/F-5: route through land/2 so post-LAND
                    # evidence revalidation applies here too.
                    land(node_id, ref)

                  case result do
                    {:ok, record} ->
                      # F-52: land/2 already revoked the seed cap after
                      # landing (revoke_seed_capability_after_landing/2),
                      # so consuming it again here would spuriously
                      # surface {:error, :seed_capability_missing} on
                      # every successful live pass. Landed — never roll
                      # back; nothing further to consume.
                      {:ok, record, %{"evidence_ref" => ref, "verification" => verification}}

                    # F-81: {:refused,_} contract — never a new {:error,_} tag.
                    {:refused, {:landed_evidence_lost, record, lost}} ->
                      {:refused, "evidence lost after LAND for #{node_id} (ref=#{ref}): #{lost}; record=#{inspect(record)}; node is landed — restore evidence, do not retry as unlanded"}

                    other ->
                      surface_rollback(receipt_id, node_id, other, seed_capability)
                  end
                else
                  case Driver.transition(node_id, %{"type" => "BLOCK", "reason" => Checkpoint.block_reason(verification)}) do
                    {:ok, record} ->
                      # F-89: a BLOCK retains its fail evidence, so the
                      # seed capability must not survive to delete it.
                      case Checkpoint.consume_seed_capability(receipt_id, node_id, seed_capability) do
                        :ok -> {:blocked, record, %{"evidence_ref" => ref, "verification" => verification}}
                        consume_error -> {:blocked, record, %{"evidence_ref" => ref, "verification" => verification, "seed_capability_error" => inspect(consume_error)}}
                      end

                    other ->
                      surface_rollback(receipt_id, node_id, other, seed_capability)
                  end
                end
              else
                {:error, reason} -> {:refused, "evidence seeding failed: #{inspect(redact_capability(reason))}"}
                {:refused, why} -> {:refused, why}
                other -> {:refused, "evidence seeding failed: #{inspect(other)}"}
              end
          end
      end
    else
      {:refused, "only epoch nodes are verified and landed in event currents (#{node_id})"}
    end
  end

  # Surface compensation failure instead of proceeding as if a
  # pass that did not land had been cleanly discarded (F-14).
  # F-3: verify_and_land_epoch's contract is {:ok,_}/{:blocked,_}/
  # {:refused,_} — normalize every failure (including rollback
  # failures) to {:refused, why} naming the original refusal.
  # F-38/F-39: never inspect a seed capability into a refusal string.
  # F-104: recurse every container shape (any-arity tuples, maps,
  # lists) and bare 64-hex capability strings — a seed cap must
  # never survive into an inspected refusal/log string.
  defp redact_capability({:compensation_failed, reason, compensation, _cap}),
    do: {:compensation_failed, redact_capability(reason), redact_capability(compensation), :redacted}

  defp redact_capability(term) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&redact_capability/1) |> List.to_tuple()

  defp redact_capability(map) when is_map(map) do
    Map.new(map, fn {k, v} ->
      key = k |> to_string() |> String.downcase()
      if String.contains?(key, "cap"), do: {k, :redacted}, else: {k, redact_capability(v)}
    end)
  end

  defp redact_capability(list) when is_list(list), do: Enum.map(list, &redact_capability/1)

  defp redact_capability(value) when is_binary(value) do
    if Regex.match?(~r/^[0-9a-f]{64}$/, value), do: :redacted, else: value
  end

  defp redact_capability(other), do: other

  defp surface_rollback(receipt_id, node_id, other, seed_capability) do
    original =
      case other do
        {:refused, why} -> why
        {:error, reason} -> inspect(redact_capability(reason))
        _ -> inspect(redact_capability(other))
      end

    case Checkpoint.rollback_evidence(receipt_id, node_id, seed_capability) do
      :ok -> {:refused, original}
      rollback_result -> {:refused, "rollback of seeded evidence failed (#{inspect(redact_capability(rollback_result))}); original refusal: #{original}"}
    end
  end

  # Bind the caller's input to the target node before verifying:
  # epoch/subscription/stream_subject must name this node (missing
  # values are derived from it), never a different epoch.
  defp bind_live_input(node_id, input) do
    {stream, consumer} = Checkpoint.epoch_parts(node_id)
    subscription = "event-currents/#{stream}/sub-#{consumer}"
    subject = input["stream_subject"]

    stream_row =
      if Ledger.enabled?() do
        case Registry.fetch_stream(stream) do
          {:ok, row} -> row
          _ -> nil
        end
      end

    # F-99: never fabricate a subject — evidence must bind to the
    # subject the caller (and observer) actually claimed/observed.
    derived_subject = subject

    pattern_ok =
      is_nil(stream_row) or is_nil(stream_row["subject_pattern"]) or stream_row["subject_pattern"] == "" or
        (Registry.valid_subject_pattern?(stream_row["subject_pattern"]) and
           Checkpoint.subject_matches_pattern?(derived_subject, stream_row["subject_pattern"]))

    cond do
      Ledger.enabled?() and is_nil(stream_row) ->
        {:refused, "stream #{stream} is not defined for node #{node_id}"}

      input["epoch_node_id"] not in [nil, node_id] ->
        {:refused, "checkpoint epoch_node_id #{inspect(input["epoch_node_id"])} is not bound to node #{node_id}"}

      input["subscription"] not in [nil, subscription, "sub-" <> consumer] ->
        {:refused, "checkpoint subscription #{inspect(input["subscription"])} is not bound to node #{node_id}"}

      is_nil(subject) ->
        {:refused, "checkpoint stream_subject is required for node #{node_id} (never fabricated)"}

      not (is_binary(subject) and (subject == stream or String.starts_with?(subject, stream <> ".")) and
             Enum.all?(String.split(subject, "."), &(&1 != ""))) ->
        {:refused, "checkpoint stream_subject #{inspect(subject)} is not bound to stream #{stream} of node #{node_id}"}

      not pattern_ok ->
        {:refused, "checkpoint stream_subject #{inspect(subject)} does not match subject_pattern #{inspect(stream_row["subject_pattern"])} of stream #{stream}"}

      true ->
        {:ok,
         input
         |> Map.put("epoch_node_id", node_id)
         |> Map.put("subscription", subscription)
         |> Map.put("stream_subject", derived_subject)
         |> Map.put("subject_pattern", stream_row && stream_row["subject_pattern"])
         # F-35: normalise seq-map keys once at this bind boundary.
         |> Map.update("claimed", %{}, fn
           %{} = m -> stringify_keys(m)
           _ -> %{}
         end)
         |> Map.update("observed", %{}, fn
           %{} = m -> stringify_keys(m)
           _ -> %{}
         end)}
    end
  end

  # The predecessor is the registry's last proven checkpoint for
  # this subscription, never the caller's word: a caller-supplied
  # "previous" that disagrees (or invents one) is refused, and
  # previous=nil in input cannot skip monotonicity live.
  defp real_previous(input) do
    case Registry.latest_checkpoint_for(input["subscription"]) do
      {:ok, row} ->
        # F-64: corrupt predecessor row is refused, never downgraded to genesis.
        # F-2: a row-only (unproven) predecessor is not trusted live.
        if not (is_integer(row["consumer_seq"]) and is_integer(row["stream_seq"])) or
             (Ledger.enabled?() and not Registry.proven_predecessor?(row)) do
          {:refused, "proven predecessor checkpoint for #{input["subscription"]} has an unreadable consumer_seq"}
        else
        previous = row
        caller = input["previous"]

        if is_nil(caller) or
             (is_map(caller) and caller["consumer_seq"] == previous["consumer_seq"] and
                caller["epoch_node_id"] in [nil, previous["epoch_node_id"]]) do
          {:ok, Map.put(input, "previous", previous)}
        else
          {:refused, "caller-supplied previous checkpoint does not match the proven predecessor for #{input["subscription"]}"}
        end
        end

      :none ->
        if is_nil(input["previous"]) do
          {:ok, Map.put(input, "previous", nil)}
        else
          {:refused, "caller-supplied previous checkpoint does not match the proven predecessor for #{input["subscription"]}"}
        end

      {:error, _} ->
        if Ledger.enabled?() do
          {:refused, "cannot read the proven predecessor checkpoint for #{input["subscription"]}"}
        else
          # F-46: never trust caller previous when unreadable.
          {:ok, Map.put(input, "previous", nil)}
        end
    end
  end

  @doc """
  Remove a stream definition this caller owns: the registered graph
  owner must match `owner`, so a squatted or mistaken definition can
  be corrected by its owner (F-16). Deletes are checked and failures
  surfaced; the shared host policy is never deleted.
  """
  def undefine_stream(stream_id, owner \\ nil, opts \\ []) do
    {owner, opts} = normalize_undefine_args(owner, opts)

    cond do
      not Registry.valid_segment?(stream_id) ->
        {:error, :invalid_stream_id}

      not (is_nil(owner) or is_binary(owner)) ->
        {:error, :stream_owner_required}

      not Ledger.enabled?() ->
        {:error, :ledger_disabled}

      true ->
        do_undefine_stream(stream_id, owner || "", opts)
    end
  end

  # F-86: undefine accepts the same separate credential as define —
  # a bare token binary or opts[:owner_token] (also accepted inside
  # an owner-keyword second argument for older call shapes).
  defp normalize_undefine_args(owner, opts) when is_list(owner) do
    if Keyword.keyword?(owner) do
      merged = if is_list(opts), do: Keyword.merge(owner, opts), else: owner
      {Keyword.get(merged, :owner), merged}
    else
      {owner, opts}
    end
  end

  defp normalize_undefine_args(owner, opts) when is_binary(opts), do: {owner, [owner_token: opts]}
  defp normalize_undefine_args(owner, opts), do: {owner, if(is_list(opts), do: opts, else: [])}

  # F-35: the graph row stores sha256(owner), never the readable
  # owner string, so reading graphs() does not disclose the secret.
  defp owner_hash(""), do: ""
  defp owner_hash(owner) when is_binary(owner), do: Base.encode16(:crypto.hash(:sha256, owner), case: :lower)
  defp owner_hash(_owner), do: ""

  # Authorized when: supplied owner hashes to the stored hash; or
  # the stream is ownerless (stored "") and the caller explicitly
  # supplies no owner (the remediation path for default-defined
  # streams); or a legacy plain-text stored owner is matched
  # exactly (disabled once the stored value is a sha256 hex digest,
  # so the hash itself cannot be replayed as the owner).
  defp owner_authorized?(stored, supplied) do
    # F-94: normalize stored once (plaintext legacy -> sha256, exactly
    # as owner_on_read/1 does), then require sha256(supplied) to
    # match it. Supplying the exposed stored hash itself hashes to
    # sha256(hash) != stored and never authorizes; plaintext equality
    # alone never authorizes; ownerless ("")/missing stored never
    # authorizes (fail closed — token check in do_undefine too).
    cond do
      not is_binary(stored) or stored == "" -> false
      not is_binary(supplied) or supplied == "" -> false
      true -> Registry.secure_equal?(owner_hash(stored), owner_hash(supplied))
    end
  end

  # F-86: the owner string alone never authorizes deletion — the
  # caller must also present the owner credential (opts[:owner_token]
  # hashing to the configured sha256 for that owner), exactly as
  # define_stream/1 requires on the live plane.
  defp owner_token_ok?(owner, stream_id, opts) do
    opts = if is_binary(opts), do: [owner_token: opts], else: opts
    owner_authenticated?(%{"owner" => owner, "stream_id" => stream_id}, opts) == :ok
  end

  defp do_undefine_stream(stream_id, owner, opts \\ []) do
    gid = graph_id(stream_id)

    graph_owner =
      case Ledger.graphs() do
        {:ok, rows} -> rows |> Enum.find(&(&1["graph_id"] == gid)) |> case do row -> row && row["owner"]; _ -> nil end
        _ -> nil
      end

    # Dependent rows first, stream row LAST: a mid-sequence failure
    # leaves the stream row (and its owner) in place so a retry can
    # re-authorize and re-attempt the failed deletes; the graph row
    # goes before the stream row, whose plain owner then authorizes
    # a retry even when the graph row is already gone.
    deletes =
      [
        "DELETE FROM continuum_current_seed_caps WHERE substr(node_id, 1, #{String.length("event-currents/" <> stream_id <> "/")}) = '#{Ledger.esc("event-currents/" <> stream_id <> "/")}'",
        "DELETE FROM continuum_receipts WHERE receipt_id = '#{Ledger.esc("currents-define-" <> stream_id)}' AND correlation_id = '#{Ledger.esc(gid)}' AND tool = 'event-currents.define'",
        "DELETE FROM continuum_graph_policies WHERE graph_id = '#{Ledger.esc(gid)}'",
        "DELETE FROM continuum_graphs WHERE graph_id = '#{Ledger.esc(gid)}'",
        "DELETE FROM continuum_current_streams WHERE stream_id = '#{Ledger.esc(stream_id)}' AND graph_id = '#{Ledger.esc(gid)}'"
      ]

    # F-6/F-14: never delete under proven progress; exact substr
    # prefix (no LIKE) so `_`/`%` in a segment cannot spoof a prefix.
    prefix = "event-currents/" <> stream_id <> "/"

    # F-25: any checkpoint, snapshot or transition under the stream
    # blocks undefine — otherwise a re-define resurrects old machines.
    in_use? =
      Enum.any?(
        [
          "SELECT COUNT(*) FROM continuum_current_checkpoints WHERE substr(epoch_node_id, 1, #{String.length(prefix)}) = '#{Ledger.esc(prefix)}'",
          "SELECT COUNT(*) FROM continuum_snapshots WHERE substr(node_id, 1, #{String.length(prefix)}) = '#{Ledger.esc(prefix)}'",
          "SELECT COUNT(*) FROM continuum_transitions WHERE substr(node_id, 1, #{String.length(prefix)}) = '#{Ledger.esc(prefix)}'"
        ],
        fn sql ->
          case Ledger.query(sql) do
            {:ok, [[count]]} when is_integer(count) -> count > 0
            {:ok, [[count]]} -> to_string(count) not in ["0", ""]
            _ -> true
          end
        end
      )

    # F-28: capture the fetch once; an error is unreadable, not absent.
    fetch_result = Registry.fetch_stream(stream_id)

    stream_row =
      case fetch_result do
        {:ok, row} -> row
        _ -> nil
      end

    # Retryable from partially deleted state: authorize against the
    # graph owner OR the stream row's owner (either may be the one
    # still present after a failed attempt).
    stored_ok? =
      owner_authorized?(graph_owner, owner) or
        owner_authorized?(stream_row && stream_row["owner"], owner)

    cond do
      match?({:error, _}, fetch_result) -> {:error, :stream_unreadable}
      is_nil(stream_row) and is_nil(graph_owner) -> {:error, :stream_not_defined}
      in_use? -> {:error, :stream_in_use}
      not stored_ok? -> {:error, :stream_owner_mismatch}
      # F-94: no ownerless bypass — deletion always requires the
      # separate owner_token credential (ownerless legacy rows fail
      # closed here and in owner_authorized?/2 above).
      not owner_token_ok?(owner, stream_id, opts) ->
        {:error, :stream_owner_unauthenticated}
      true ->
        # F-4: no multi-statement transaction exists over the ledger's
        # per-request HTTP surface, so halt on the FIRST failure rather
        # than continuing to delete more rows: the stream row (last)
        # and all not-yet-attempted rows stand, so a retry can
        # re-authorise (graph or stream owner) and re-attempt the
        # idempotent deletes. Never continue past a failure.
        failures =
          Enum.reduce_while(deletes, [], fn sql, acc ->
            case Ledger.exec(sql) do
              :ok -> {:cont, acc}
              _ -> {:halt, acc ++ [sql]}
            end
          end)

        if failures == [], do: :ok, else: {:error, {:undefine_failed, length(failures)}}
    end
  end

  @doc """
  Retire a stream. In this build retirement is recorded as evidence,
  not as a LAND of the stream node: only epoch nodes LAND here (see
  the moduledoc), so this function refuses — the design §2
  retirement LAND (drain proof: no in-flight epochs, final stream
  sequence) is a deferral recorded in the W4 summary, not silently
  widened past the task's only-epochs-land scope.
  """
  def retire_stream(node_id, _evidence_ref \\ nil) do
    {:refused,
     "stream retirement LAND is deferred in this build: only epoch nodes LAND (#{node_id}); " <>
       "record drain evidence as an epoch checkpoint instead"}
  end
end
