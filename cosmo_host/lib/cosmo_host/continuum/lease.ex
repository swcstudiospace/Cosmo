defmodule CosmoHost.Continuum.Lease do
  @moduledoc """
  The heartbeat lease on `active` (continuum edge-case fixes W1,
  EC-1 / EC-8) — the surface over the lease the phase machine 1.2.0
  records in a node's context.

  ACTIVATE issues the lease: it names the **holder** and a window —
  the SLA declared per node at ACTIVATE for long operations, default
  #{7_200} s (2 h). The holder renews by heartbeat within the SLA.
  When the window lapses, `EXPIRE` fires: active → `orphaned`. The
  node does not phantom-run: its phase on the ledger, the snapshot
  and every surface that reads them says `orphaned`, never `active`.

  Succession is recorded, never silent:

    * `heartbeat/3` — only the named holder may renew; a heartbeat
      from anyone else is refused with the holder named.
    * `claim/3` — a live claim by a second holder on an active or
      gated node is refused with the current holder named (the
      visible escalation); on a held node it is refused (a held node
      is taken only through its recorded transitions); on an
      orphaned node the answer is `{:adopt, _}` — ADOPT is the way in.
    * `transfer/4` — the only way a continuation takes a live node:
      a recorded TRANSFER (old holder, new holder, reason) that
      re-issues the lease to the new holder.
    * `adopt/3` — an orphaned node under a new holder, recorded,
      with a fresh lease.

  Parentage: a node's context may name its `parent` (declared at
  ACTIVATE, changed by REPARENT). `live_children/2` reads the
  children from the ledger snapshots of the node's graph; the
  Driver's parent-close rule refuses a LAND over live children
  unless they are reparented first.

  The pure decisions (`holder/1`, `expires_at/1`, `expired?/2`,
  `last_activity_at/1`) take a machine value, so they are testable
  without a node process; the verbs drive the node through the
  Driver under the SPEC §6 discipline. `opts[:read]` /
  `opts[:transition]` / `opts[:children]` / `opts[:nodes]` are the
  injectable seams (the States / Driver mirror-seam pattern).
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}

  @terminal_phases ["landed", "held"]

  # ------------------------------------------------------------------
  # Pure reads over a machine value

  @doc "The node's named holder, or nil (proposed / orphaned / pre-lease records)."
  @spec holder(Machine.t()) :: String.t() | nil
  def holder(machine), do: Machine.context(machine)["holder"]

  @doc "The recorded parent node id, or nil."
  @spec parent(Machine.t()) :: String.t() | nil
  def parent(machine), do: Machine.context(machine)["parent"]

  @doc "The lease SLA in seconds recorded for the node (default when undeclared)."
  @spec sla_seconds(Machine.t()) :: pos_integer()
  def sla_seconds(machine) do
    case Machine.context(machine)["leaseSlaSeconds"] do
      seconds when is_integer(seconds) and seconds > 0 -> seconds
      _ -> Machine.default_lease_sla_seconds()
    end
  end

  @doc "The lease expiry instant as a DateTime, or nil when no lease window is recorded."
  @spec expires_at(Machine.t()) :: DateTime.t() | nil
  def expires_at(machine) do
    case Machine.context(machine)["leaseExpiresAt"] do
      at when is_binary(at) -> parse(at)
      _ -> nil
    end
  end

  @doc """
  True iff the node is `active` and its lease window has lapsed at
  `now`. A lease with no recorded expiry never reads as lapsed.
  """
  @spec expired?(Machine.t(), DateTime.t()) :: boolean()
  def expired?(machine, now \\ DateTime.utc_now()) do
    Machine.state(machine) == "active" and
      case expires_at(machine) do
        nil -> false
        expires -> DateTime.compare(now, expires) != :lt
      end
  end

  @doc "The node's last recorded activity: the `at` of its latest history record."
  @spec last_activity_at(Machine.t()) :: DateTime.t() | nil
  def last_activity_at(machine) do
    case Machine.history(machine) |> List.last() do
      %{"at" => at} when is_binary(at) -> parse(at)
      _ -> nil
    end
  end

  @doc "The lease status of a machine, as surfaces should render it."
  @spec status(Machine.t(), DateTime.t()) :: map()
  def status(machine, now \\ DateTime.utc_now()) do
    context = Machine.context(machine)

    %{
      "state" => Machine.state(machine),
      "holder" => context["holder"],
      "last_holder" => context["lastHolder"],
      "parent" => context["parent"],
      "lease_sla_seconds" => sla_seconds(machine),
      "lease_expires_at" => context["leaseExpiresAt"],
      "last_heartbeat_at" => context["lastHeartbeatAt"],
      "expired" => expired?(machine, now)
    }
  end

  defp parse(at) do
    case DateTime.from_iso8601(at) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  # ------------------------------------------------------------------
  # Verbs (through the Driver)

  defp read(node_id, opts) do
    case Keyword.get(opts, :read, &Node.read/1).(node_id) do
      {:ok, machine} -> {:ok, machine}
      other -> other
    end
  end

  defp drive(node_id, event, opts) do
    Keyword.get(opts, :transition, &Driver.transition/3).(node_id, event, opts)
  end

  @doc """
  Renew the lease: only the named holder may heartbeat. A heartbeat
  from anyone else is refused with the holder named; a heartbeat on
  a non-active node is refused by the machine.
  """
  @spec heartbeat(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def heartbeat(node_id, holder, opts \\ []) do
    with {:ok, machine} <- read(node_id, opts) do
      cond do
        Machine.state(machine) != "active" ->
          {:refused, "heartbeat on a #{Machine.state(machine)} node (#{node_id})"}

        holder(machine) != holder ->
          {:refused,
           "heartbeat from #{inspect(holder)} refused: #{node_id} is held by " <>
             "#{inspect(holder(machine))}"}

        true ->
          drive(node_id, %{"type" => "HEARTBEAT", "holder" => holder}, opts)
      end
    end
  end

  @doc """
  Fire EXPIRE when the lease has lapsed at `opts[:now]` (default:
  now). Returns `{:ok, record}` when the node orphaned,
  `{:not_expired, status}` when its lease is live (or it is not
  active), and the Driver's refusal/error otherwise.
  """
  @spec expire(String.t(), keyword()) ::
          {:ok, map()} | {:not_expired, map()} | {:refused, String.t()} | {:error, term()}
  def expire(node_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, machine} <- read(node_id, opts) do
      if expired?(machine, now) do
        drive(
          node_id,
          %{
            "type" => "EXPIRE",
            "reason" =>
              "lease expired: holder #{inspect(holder(machine))} silent past " <>
                "#{sla_seconds(machine)}s SLA"
          },
          opts
        )
      else
        {:not_expired, status(machine, now)}
      end
    end
  end

  @doc "Adopt an orphaned node under a new holder, with a fresh lease."
  @spec adopt(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def adopt(node_id, new_holder, opts \\ []) do
    event =
      %{"type" => "ADOPT", "holder" => new_holder}
      |> put_sla(opts)

    drive(node_id, event, opts)
  end

  @doc """
  The recorded succession: TRANSFER the node from its current holder
  to `new_holder`, with the reason. Refused when the node is not
  live-held (active / gated), when the new holder is the current
  holder, or when the machine refuses.
  """
  @spec transfer(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def transfer(node_id, new_holder, reason, opts \\ []) do
    with {:ok, machine} <- read(node_id, opts) do
      cond do
        Machine.state(machine) not in ["active", "gated"] ->
          {:refused,
           "transfer of a #{Machine.state(machine)} node (#{node_id}): a continuation " <>
             "takes a live node by TRANSFER, an orphaned node by ADOPT"}

        holder(machine) == new_holder ->
          {:refused, "transfer to the current holder #{inspect(new_holder)} changes nothing"}

        true ->
          event =
            %{
              "type" => "TRANSFER",
              "holder" => holder(machine),
              "newHolder" => new_holder,
              "reason" => reason
            }
            |> put_sla(opts)

          drive(node_id, event, opts)
      end
    end
  end

  @doc """
  A live claim on a node, judged visibly — never silent duplication:

    * `{:ok, :held_by_claimant}` — the claimant already holds it;
    * `{:refused, {:duplicate_claim, status}}` — another holder holds
      it (active / gated); the status names the holder;
    * `{:refused, {:held_node, status}}` — the node is held; claims
      do not take held nodes;
    * `{:adopt, status}` — the node is orphaned; ADOPT is the way in;
    * `{:ok, :unclaimed}` — proposed; ACTIVATE claims it;
    * `{:refused, {:terminal, status}}` — landed;
    * `{:refused, {:dormant, status}}` — dormant (1.3.0): the node
      is armed and idle by design; a claim does not take it — it
      wakes on its recorded wake condition, or is held/stopped
      deliberately, never silently claimed.
  """
  @spec claim(String.t(), String.t(), keyword()) ::
          {:ok, atom()} | {:adopt, map()} | {:refused, {atom(), map()}} | {:error, term()}
  def claim(node_id, claimant, opts \\ []) do
    with {:ok, machine} <- read(node_id, opts) do
      status = status(machine)

      case Machine.state(machine) do
        state when state in ["active", "gated"] ->
          if holder(machine) == claimant,
            do: {:ok, :held_by_claimant},
            else: {:refused, {:duplicate_claim, status}}

        "held" ->
          {:refused, {:held_node, status}}

        "orphaned" ->
          {:adopt, status}

        "dormant" ->
          {:refused, {:dormant, status}}

        "proposed" ->
          {:ok, :unclaimed}

        _terminal ->
          {:refused, {:terminal, status}}
      end
    end
  end

  defp put_sla(event, opts) do
    case Keyword.get(opts, :lease_sla_seconds) do
      seconds when is_integer(seconds) and seconds > 0 ->
        Map.put(event, "leaseSlaSeconds", seconds)

      _ ->
        event
    end
  end

  # ------------------------------------------------------------------
  # Parentage

  @doc """
  The live children of `parent_id`: nodes in the same graph whose
  recorded parent is `parent_id` and whose phase is not landed or
  held. Read from the ledger snapshots (the projection every surface
  reads); `opts[:children]` replaces the read with a seam returning
  `{:ok, [node_id]}`.
  """
  @spec live_children(String.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def live_children(parent_id, opts \\ []) do
    case Keyword.get(opts, :children) do
      nil -> ledger_children(parent_id)
      seam -> seam.(parent_id)
    end
  end

  defp ledger_children(parent_id) do
    if Ledger.enabled?() do
      graph = Continuum.graph_of(parent_id)

      with {:ok, node_ids} <- Ledger.nodes_under_prefix(graph <> "/") do
        node_ids
        |> Enum.reject(&(&1 == parent_id))
        |> Enum.reduce_while({:ok, []}, fn node_id, {:ok, acc} ->
          case live_child(node_id, parent_id) do
            {:ok, true} -> {:cont, {:ok, [node_id | acc]}}
            {:ok, false} -> {:cont, {:ok, acc}}
            {:error, _} = error -> {:halt, error}
          end
        end)
        |> case do
          {:ok, children} -> {:ok, Enum.reverse(children)}
          error -> error
        end
      end
    else
      {:ok, []}
    end
  end

  # Fail-closed (review F-8 on PR #418): a node enumerated in the
  # graph whose snapshot cannot be read might be a live child this
  # guard cannot see — that is an error, never a silent "not a
  # child", or the parent-close rule fails open exactly where the
  # record is already damaged.
  defp live_child(node_id, parent_id) do
    case Ledger.fetch_snapshot(node_id) do
      {:ok, snapshot} ->
        machine = Machine.from_persisted_snapshot(snapshot)
        {:ok, parent(machine) == parent_id and Machine.state(machine) not in @terminal_phases}

      :none ->
        {:error, {:child_snapshot_missing, node_id}}

      {:error, reason} ->
        {:error, {:child_snapshot_unreadable, node_id, reason}}
    end
  end

  @doc """
  All recorded children of `parent_id` — landed ones included —
  each as `%{"node_id" => _, "state" => _, "evidence_ref" => _}`
  (the ref the child landed on, or nil). The closure invariant's
  read (edge-case fixes W2, EC-3): where `live_children/2` answers
  "what still blocks a close", this answers "what has closed, and
  on what evidence". Read from the ledger snapshots, fail-closed
  exactly as `live_children/2`: a child whose snapshot cannot be
  read is an error, never a silent omission. `opts[:children_all]`
  replaces the read with a seam returning the same shape.
  """
  @spec children(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def children(parent_id, opts \\ []) do
    case Keyword.get(opts, :children_all) do
      nil -> ledger_all_children(parent_id)
      seam -> seam.(parent_id)
    end
  end

  defp ledger_all_children(parent_id) do
    if Ledger.enabled?() do
      graph = Continuum.graph_of(parent_id)

      with {:ok, node_ids} <- Ledger.nodes_under_prefix(graph <> "/") do
        node_ids
        |> Enum.reject(&(&1 == parent_id))
        |> Enum.reduce_while({:ok, []}, fn node_id, {:ok, acc} ->
          case child_record(node_id, parent_id) do
            {:ok, nil} -> {:cont, {:ok, acc}}
            {:ok, record} -> {:cont, {:ok, [record | acc]}}
            {:error, _} = error -> {:halt, error}
          end
        end)
        |> case do
          {:ok, children} -> {:ok, Enum.reverse(children)}
          error -> error
        end
      end
    else
      {:ok, []}
    end
  end

  defp child_record(node_id, parent_id) do
    case child_entry(node_id) do
      {:ok, {^parent_id, record}} -> {:ok, record}
      {:ok, _other} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  # One node's child entry: `{parent_id, record}`, or nil when the
  # node records no parent. Fail-closed on an unreadable snapshot,
  # exactly as the per-parent reads above.
  defp child_entry(node_id) do
    case Ledger.fetch_snapshot(node_id) do
      {:ok, snapshot} ->
        machine = Machine.from_persisted_snapshot(snapshot)

        case parent(machine) do
          nil ->
            {:ok, nil}

          parent_id ->
            {:ok,
             {parent_id,
              %{
                "node_id" => node_id,
                "state" => Machine.state(machine),
                "evidence_ref" => Machine.context(machine)["evidenceRef"]
              }}}
        end

      :none ->
        {:error, {:child_snapshot_missing, node_id}}

      {:error, reason} ->
        {:error, {:child_snapshot_unreadable, node_id, reason}}
    end
  end

  @doc """
  Every recorded child under `prefix`, grouped by parent:
  `%{parent_id => [child record]}` in the `children/2` shape, from
  ONE pass over the prefix's snapshots. The closure leg's read
  (edge-case fixes W2): asking `children/2` once per candidate
  parent re-scans the whole graph per parent — O(parents × graph)
  snapshot reads per sweep (review F-5 on PR #423) — while this
  map costs one read per node. Fail-closed identically: any
  unreadable snapshot under the prefix is an error, never a
  partial map a parent could be closed on. `opts[:children_map]`
  replaces the read with a seam.
  """
  @spec children_map(String.t(), keyword()) ::
          {:ok, %{String.t() => [map()]}} | {:error, term()}
  def children_map(prefix, opts \\ []) do
    case Keyword.get(opts, :children_map) do
      nil -> ledger_children_map(prefix)
      seam -> seam.(prefix)
    end
  end

  defp ledger_children_map(prefix) do
    if Ledger.enabled?() do
      with {:ok, node_ids} <- Ledger.nodes_under_prefix(prefix) do
        node_ids
        |> Enum.reduce_while({:ok, %{}}, fn node_id, {:ok, acc} ->
          case child_entry(node_id) do
            {:ok, nil} ->
              {:cont, {:ok, acc}}

            {:ok, {parent_id, record}} ->
              {:cont, {:ok, Map.update(acc, parent_id, [record], &[record | &1])}}

            {:error, _} = error ->
              {:halt, error}
          end
        end)
        |> case do
          {:ok, grouped} ->
            {:ok, Map.new(grouped, fn {parent_id, kids} -> {parent_id, Enum.reverse(kids)} end)}

          error ->
            error
        end
      end
    else
      {:ok, %{}}
    end
  end

  # True iff `candidate` appears in the recorded ancestry of
  # `node_id` (walking snapshot parents, bounded at 32 hops). Used
  # to refuse a REPARENT that would close a parent cycle. With the
  # ledger disabled there is no ancestry to walk: false.
  @spec ancestor?(String.t(), String.t(), non_neg_integer()) :: boolean()
  def ancestor?(node_id, candidate, depth \\ 32)
  def ancestor?(_node_id, _candidate, 0), do: false

  def ancestor?(node_id, candidate, depth) do
    if Ledger.enabled?() do
      case Ledger.fetch_snapshot(node_id) do
        {:ok, snapshot} ->
          case parent(Machine.from_persisted_snapshot(snapshot)) do
            nil -> false
            ^candidate -> true
            next -> ancestor?(next, candidate, depth - 1)
          end

        _ ->
          false
      end
    else
      false
    end
  end

  @doc """
  The ancestry walk with its evidence: `{:error, reason}` when the
  chain cannot be read (or runs past the 32-hop bound), so a caller
  that must not guess can fail closed (review F-47 on PR #418).
  """
  @spec ancestor_check(String.t(), String.t(), non_neg_integer()) ::
          {:ok, boolean()} | {:error, term()}
  def ancestor_check(node_id, candidate, depth \\ 32)
  def ancestor_check(_node_id, _candidate, 0), do: {:error, :ancestry_too_deep}

  def ancestor_check(node_id, candidate, depth) do
    case Ledger.fetch_snapshot(node_id) do
      {:ok, snapshot} ->
        case parent(Machine.from_persisted_snapshot(snapshot)) do
          nil -> {:ok, false}
          ^candidate -> {:ok, true}
          next -> ancestor_check(next, candidate, depth - 1)
        end

      :none ->
        {:error, {:snapshot_missing, node_id}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Reparent one child: a recorded REPARENT to `new_parent` (nil or
  \"\" clears the parent). The step the parent-close rule requires
  before a node with live children can close.
  """
  @spec reparent(String.t(), String.t() | nil, String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def reparent(node_id, new_parent, reason \\ "", opts \\ []) do
    drive(
      node_id,
      %{"type" => "REPARENT", "newParent" => new_parent || "", "reason" => reason},
      opts
    )
  end

  # ------------------------------------------------------------------
  # The sweep (driven by CosmoHost.Continuum.Sweeper)

  @doc """
  Expire every lapsed lease among `opts[:nodes]` (default: every
  node in the ledger). Returns the list of per-node outcomes:
  `{:expired, node_id, record}` for each node that orphaned and
  `{:error, node_id, reason}` for a drive that failed loudly.
  Nodes whose leases are live are not listed.
  """
  @spec sweep(keyword()) :: {:ok, [tuple()]} | {:error, term()}
  def sweep(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, node_ids} <- sweep_nodes(opts) do
      outcomes =
        Enum.flat_map(node_ids, fn node_id ->
          # Prefilter on the persisted snapshot (the projection every
          # surface reads): a node process is started only for a node
          # whose lease has actually lapsed, never for the whole
          # ledger. When the ledger is disabled the read seam decides.
          # An enumerated record whose snapshot cannot be read is
          # reported as an error outcome, never silently skipped
          # (review F-45 on PR #418).
          case snapshot_expired?(node_id, now, opts) do
            true ->
              case expire(node_id, opts) do
                {:ok, record} -> [{:expired, node_id, record}]
                {:not_expired, _status} -> []
                {:refused, why} -> [{:error, node_id, {:refused, why}}]
                {:error, reason} -> [{:error, node_id, reason}]
              end

            {:error, reason} ->
              [{:error, node_id, {:snapshot_unreadable, reason}}]

            false ->
              []
          end
        end)

      {:ok, outcomes}
    end
  end

  defp snapshot_expired?(node_id, now, opts) do
    if Ledger.enabled?() do
      case Ledger.fetch_snapshot(node_id) do
        {:ok, snapshot} -> expired?(Machine.from_persisted_snapshot(snapshot), now)
        :none -> false
        {:error, reason} -> {:error, reason}
      end
    else
      case read(node_id, opts) do
        {:ok, machine} -> expired?(machine, now)
        _ -> false
      end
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

    # A tick is bounded (review F-30 on PR #418): at most
    # `opts[:max_nodes]` (default 500) enumerated nodes per sweep.
    # The window rotates by `opts[:offset]` so nodes past the bound
    # are reached on later ticks instead of starved (review F-43/
    # F-52 on PR #418).
    case nodes do
      {:ok, node_ids} -> {:ok, rotate_take(node_ids, opts)}
      error -> error
    end
  end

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
end
