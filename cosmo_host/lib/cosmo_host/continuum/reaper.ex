defmodule CosmoHost.Continuum.Reaper do
  @moduledoc """
  The reaper authority for agent/runtime records (continuum
  edge-case fixes W1, EC-9): records that outlive every scope that
  could close them — the census specimen was a subagent record
  "running" for 21.4 days whose owning tree no longer existed, and
  which the seat that could see it was refused the close of.

  Two mechanisms, one rule — **a close is a transition, never a
  delete**:

    * **Terminal TTL.** A record with no activity for
      #{7 * 24 * 3_600} s (7 days) is stale. Activity is the `at` of
      the record's latest history entry — the same record every
      surface reads.
    * **Cross-scope close.** `close_record/3` closes a record
      regardless of who holds it or which scope created it: the
      reaper is the authority, so no holder check applies. The close
      is a STOP transition through the Driver (SPEC §6), so the
      ledger row — naming the reaper, the reason and the evidence
      ref — IS the evidence, and the record with its full history
      remains readable afterwards. Nothing is deleted, ever.

  `sweep/1` closes every stale non-terminal record under the
  enumeration seam and reports each outcome; landed and held records
  are already terminal against the reaper and are skipped (held is
  sticky — W2's writers' rule starts from the same fact).
  """

  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}
  alias CosmoHost.Continuum.Lease

  @ttl_seconds 7 * 24 * 3_600
  @authority "continuum-reaper"

  @doc "The terminal TTL in seconds (7 days without activity)."
  @spec ttl_seconds() :: pos_integer()
  def ttl_seconds, do: @ttl_seconds

  @doc "The authority name recorded on every reaper close."
  @spec authority() :: String.t()
  def authority, do: @authority

  @doc """
  True iff the record is non-terminal (not landed / held) and its
  last activity is at least the TTL before `now`. A record with no
  readable activity timestamp is never judged stale — the reaper
  acts on evidence, not on absence.

  A `dormant` record is never stale to the reaper (1.3.0, EC-7):
  its silence is explained by its declared check-in cadence, and
  the dormancy leg owns it — a cadence may run to 30 days, past
  this TTL, and a dormant node inside its cadence is armed, not
  abandoned. When the cadence lapses the dormancy leg orphans the
  node, and the TTL runs from there as for any orphan.
  """
  @spec stale?(Machine.t(), DateTime.t()) :: boolean()
  def stale?(machine, now \\ DateTime.utc_now()) do
    Machine.state(machine) not in ["landed", "held", "dormant"] and
      case Lease.last_activity_at(machine) do
        nil -> false
        last -> DateTime.diff(now, last, :second) >= @ttl_seconds
      end
  end

  @doc """
  Close one record cross-scope, as the reaper. `reason` states why;
  the STOP row written to the ledger carries the authority, the
  reason and (when given) `opts[:evidence_ref]`. Returns the
  Driver's result; a landed or held record is refused by the
  machine and reported as `{:refused, _}` — terminal records are
  not re-closed.
  """
  @spec close_record(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def close_record(node_id, reason, opts \\ []) do
    detail =
      [@authority, reason, Keyword.get(opts, :evidence_ref)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(": ")

    transition = Keyword.get(opts, :transition, &Driver.transition/3)

    # The parent-close rule binds the reaper too (review F-3 on
    # PR #418): a stale parent's live children are reparented to no
    # parent — recorded REPARENTs — as part of the close, never left
    # pointing at a held node.
    transition.(
      node_id,
      %{"type" => "STOP", "reason" => detail, "reparentTo" => ""},
      opts
    )
  end

  @doc """
  Close every stale record among `opts[:nodes]` (default: every
  node in the ledger; `opts[:prefix]` narrows it). Returns
  `{:closed, node_id, record}` per close and `{:error, node_id,
  reason}` per loud failure; fresh and terminal records are not
  listed.
  """
  @spec sweep(keyword()) :: {:ok, [tuple()]} | {:error, term()}
  def sweep(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    read = Keyword.get(opts, :read, &Node.read/1)

    with {:ok, node_ids} <- sweep_nodes(opts) do
      outcomes =
        Enum.flat_map(node_ids, fn node_id ->
          case sweep_read(node_id, read) do
            {:ok, machine} ->
              if stale?(machine, now) do
                case close_record(node_id, stale_reason(machine, now), opts) do
                  {:ok, record} -> [{:closed, node_id, record}]
                  {:refused, why} -> [{:error, node_id, {:refused, why}}]
                  {:error, reason} -> [{:error, node_id, reason}]
                end
              else
                []
              end

            {:error, reason} ->
              [{:error, node_id, reason}]
          end
        end)

      {:ok, outcomes}
    end
  end

  # With the ledger live, the staleness judgement reads the persisted
  # snapshot — a node process is started only for a record the reaper
  # will actually close. With the ledger disabled (tests), the read
  # seam decides.
  defp sweep_read(node_id, read) do
    if Ledger.enabled?() do
      case Ledger.fetch_snapshot(node_id) do
        {:ok, snapshot} -> {:ok, Machine.from_persisted_snapshot(snapshot)}
        :none -> {:error, :no_snapshot}
        {:error, _} = error -> error
      end
    else
      read.(node_id)
    end
  end

  defp stale_reason(machine, now) do
    idle = DateTime.diff(now, Lease.last_activity_at(machine), :second)

    "terminal TTL exceeded: #{idle}s without activity (TTL #{@ttl_seconds}s), " <>
      "phase #{Machine.state(machine)}"
  end

  # The bounded window rotates by `opts[:offset]` (see
  # Lease.rotate_take; review F-43/F-52 on PR #418).
  defp rotate_take(node_ids, opts) do
    max_nodes = Keyword.get(opts, :max_nodes, 500)

    case node_ids do
      [] ->
        []

      _ ->
        offset = rem(Keyword.get(opts, :offset, 0), length(node_ids))
        rotated = Enum.drop(node_ids, offset) ++ Enum.take(node_ids, offset)
        Enum.take(rotated, max_nodes)
    end
  end

  defp sweep_nodes(opts) do
    nodes =
      case Keyword.get(opts, :nodes) do
        nil ->
          if Ledger.enabled?(),
            do: Ledger.nodes_under_prefix(Keyword.get(opts, :prefix, "")),
            else: {:ok, []}

        seam ->
          seam.(Keyword.get(opts, :prefix, ""))
      end

    case nodes do
      {:ok, node_ids} -> {:ok, rotate_take(node_ids, opts)}
      error -> error
    end
  end
end
