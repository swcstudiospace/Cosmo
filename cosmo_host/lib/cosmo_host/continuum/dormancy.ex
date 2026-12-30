defmodule CosmoHost.Continuum.Dormancy do
  @moduledoc """
  The dormancy surface (continuum edge-case fixes W3, EC-7) — over
  the `dormant` phase the phase machine 1.3.0 records in a node's
  context.

  Dormancy is a claim with evidence. The census that motivated this
  wave could not tell BW3's armed load-window waiter (15 h silent,
  by design) from a dead seat: dormancy-by-design and death had the
  same signature — absence of activity. A node may now enter
  `dormant` only with a **named wake condition** and a **check-in
  cadence**: either the node checks in itself, rarely (a daily
  check-in for a daily waiter), or a monitored hook/cron whose
  existence is the heartbeat is named as the `checkinMonitor` and
  checks in on the node's behalf. The machine refuses a DORMANT
  that names neither — dormancy without its evidence is refused at
  the same layer as a LAND without evidence.

  The verbs:

    * `enter/3` — DORMANT with the wake condition, the cadence
      (default #{86_400} s = 24 h, declared per node, clamped to
      1 s..30 days like the lease SLA) and the monitor, when one is
      named. From `proposed` or `active`; entering from `active`
      suspends the lease (the holder is not working), and the
      recorded holder is who WAKE re-issues the lease to.
    * `checkin/2` — CHECKIN: the cadence window renews from the
      check-in's own instant. Whoever the monitor is, the check-in
      is a recorded transition, so the claim "this node is armed,
      not dead" is a ledger fact, not an inference.
    * `wake/3` — WAKE: the wake condition fired. The caller is the
      monitor that judged the condition (a hook, a cron, an
      executor watching a receipt) — conditions are external facts
      the host does not presume to judge; what the host owns is
      that the firing is recorded, with its reason, and that the
      node returns to the phase it slept from: `active` under a
      fresh lease, or `proposed`.
    * `expire/2` — EXPIRE when the cadence has lapsed: dormant →
      `orphaned`, by the same event as a lapsed lease. Dormancy
      without its heartbeat is death, and the record says so
      instead of leaving the next census to guess.

  `sweep/1` is the sweeper's dormancy leg: every dormant node whose
  cadence has lapsed is expired, loudly, per node. A dormant node
  inside its cadence is not listed — armed idleness is not an event.

  The pure decisions (`wake_condition/1`, `checkin_seconds/1`,
  `next_checkin_at/1`, `due?/2`, `status/2`) take a machine value;
  the verbs drive the node through the Driver under the SPEC §6
  discipline. `opts[:read]` / `opts[:transition]` / `opts[:nodes]`
  are the injectable seams (the Lease pattern).
  """

  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}

  # ------------------------------------------------------------------
  # Pure reads over a machine value

  @doc "The recorded wake condition, or nil (not dormant)."
  @spec wake_condition(Machine.t()) :: String.t() | nil
  def wake_condition(machine), do: Machine.context(machine)["wakeCondition"]

  @doc "The recorded check-in monitor (a hook/cron name), or nil."
  @spec checkin_monitor(Machine.t()) :: String.t() | nil
  def checkin_monitor(machine), do: Machine.context(machine)["checkinMonitor"]

  @doc "The check-in cadence in seconds recorded for the node (default when undeclared)."
  @spec checkin_seconds(Machine.t()) :: pos_integer()
  def checkin_seconds(machine) do
    case Machine.context(machine)["checkinSeconds"] do
      seconds when is_integer(seconds) and seconds > 0 -> seconds
      _ -> Machine.default_checkin_seconds()
    end
  end

  @doc "The next check-in deadline as a DateTime, or nil when no cadence window is recorded."
  @spec next_checkin_at(Machine.t()) :: DateTime.t() | nil
  def next_checkin_at(machine) do
    case Machine.context(machine)["nextCheckinAt"] do
      at when is_binary(at) -> parse(at)
      _ -> nil
    end
  end

  @doc """
  True iff the node is `dormant` and its check-in cadence has
  lapsed at `now`. A dormant node with no recorded deadline never
  reads as lapsed (the Reaper's evidence rule: act on evidence,
  not on absence).
  """
  @spec due?(Machine.t(), DateTime.t()) :: boolean()
  def due?(machine, now \\ DateTime.utc_now()) do
    Machine.state(machine) == "dormant" and
      case next_checkin_at(machine) do
        nil -> false
        next -> DateTime.compare(now, next) != :lt
      end
  end

  @doc "The dormancy status of a machine, as surfaces should render it."
  @spec status(Machine.t(), DateTime.t()) :: map()
  def status(machine, now \\ DateTime.utc_now()) do
    context = Machine.context(machine)

    %{
      "state" => Machine.state(machine),
      "wake_condition" => context["wakeCondition"],
      "checkin_seconds" => checkin_seconds(machine),
      "checkin_monitor" => context["checkinMonitor"],
      "dormant_since" => context["dormantSince"],
      "last_checkin_at" => context["lastCheckinAt"],
      "next_checkin_at" => context["nextCheckinAt"],
      "dormant_origin" => context["dormantOrigin"],
      "holder" => context["holder"],
      "due" => due?(machine, now)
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
  Enter dormancy: DORMANT with the named wake condition. Refused
  (by the machine, and named here first) when the wake condition is
  empty or the declared cadence is unusable — dormancy is entered
  with its evidence or not at all. `opts[:checkin_seconds]`
  declares the cadence; `opts[:checkin_monitor]` names the
  hook/cron whose existence is the heartbeat.
  """
  @spec enter(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def enter(node_id, wake_condition, opts \\ []) do
    cond do
      not (is_binary(wake_condition) and wake_condition != "") ->
        {:refused,
         "dormancy requires a named wake condition: a node may enter dormant " <>
           "only with the condition that will wake it recorded (EC-7)"}

      Keyword.has_key?(opts, :checkin_seconds) and
          not valid_cadence?(Keyword.get(opts, :checkin_seconds)) ->
        {:refused,
         "check-in cadence #{inspect(Keyword.get(opts, :checkin_seconds))} is not a usable " <>
           "duration (1 s..30 days); dormancy without a cadence is the ambiguity EC-7 removes"}

      true ->
        event =
          %{"type" => "DORMANT", "wakeCondition" => wake_condition}
          |> put_opt("checkinSeconds", Keyword.get(opts, :checkin_seconds))
          |> put_opt("checkinMonitor", Keyword.get(opts, :checkin_monitor))

        drive(node_id, event, opts)
    end
  end

  defp valid_cadence?(seconds),
    do: is_integer(seconds) and seconds in 1..(30 * 24 * 3_600)

  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)

  @doc """
  Check in: renew the cadence window from now. The check-in of a
  node whose monitor was re-armed under a new name names the new
  monitor (`opts[:checkin_monitor]`) and the record follows it.
  """
  @spec checkin(String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def checkin(node_id, opts \\ []) do
    event =
      %{"type" => "CHECKIN"}
      |> put_opt("checkinMonitor", Keyword.get(opts, :checkin_monitor))

    drive(node_id, event, opts)
  end

  @doc """
  Wake the node: the wake condition fired, and `reason` says what
  fired it. The node returns to the phase it slept from — `active`
  with a fresh lease under its recorded holder, or `proposed`.
  """
  @spec wake(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()} | {:error, term()}
  def wake(node_id, reason \\ "", opts \\ []) do
    drive(node_id, %{"type" => "WAKE", "note" => reason}, opts)
  end

  @doc """
  Fire EXPIRE when the cadence has lapsed at `opts[:now]` (default:
  now). Returns `{:ok, record}` when the node orphaned,
  `{:not_due, status}` when its cadence is live (or it is not
  dormant), and the Driver's refusal/error otherwise.

  The supplied `now` is this surface's judgement; the Driver
  re-judges due at the host clock when it drives the EXPIRE, and
  the Driver's verdict stands — under a simulated or skewed `now`
  the drive can therefore refuse where the surface judged due
  (review F-5 on PR #431). The same two-clock shape as
  `Lease.expire/2`; the sweeper passes no `now`, so the two clocks
  agree there.
  """
  @spec expire(String.t(), keyword()) ::
          {:ok, map()} | {:not_due, map()} | {:refused, String.t()} | {:error, term()}
  def expire(node_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, machine} <- read(node_id, opts) do
      if due?(machine, now) do
        drive(
          node_id,
          %{
            "type" => "EXPIRE",
            "reason" =>
              "dormancy check-in lapsed: no check-in within #{checkin_seconds(machine)}s " <>
                "cadence (wake condition: #{inspect(wake_condition(machine))}) — " <>
                "dormancy without its heartbeat is death (EC-7)"
          },
          opts
        )
      else
        {:not_due, status(machine, now)}
      end
    end
  end

  # ------------------------------------------------------------------
  # The sweep (driven by CosmoHost.Continuum.Sweeper)

  @doc """
  Expire every lapsed dormancy among `opts[:nodes]` (default: every
  node in the ledger under `opts[:prefix]`). Returns
  `{:expired, node_id, record}` for each node that orphaned and
  `{:error, node_id, reason}` for a drive that failed loudly.
  Dormant nodes inside their cadence are not listed.
  """
  @spec sweep(keyword()) :: {:ok, [tuple()]} | {:error, term()}
  def sweep(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, node_ids} <- sweep_nodes(opts) do
      outcomes =
        Enum.flat_map(node_ids, fn node_id ->
          case snapshot_due?(node_id, now, opts) do
            true ->
              case expire(node_id, opts) do
                {:ok, record} -> [{:expired, node_id, record}]
                {:not_due, _status} -> []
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

  # The Lease sweep's prefilter, dormancy edition: judge the
  # persisted snapshot (the projection every surface reads) and
  # start a node process only for a node whose cadence has actually
  # lapsed. An enumerated record whose snapshot cannot be read is
  # reported, never silently skipped.
  defp snapshot_due?(node_id, now, opts) do
    if Ledger.enabled?() do
      case Ledger.fetch_snapshot(node_id) do
        {:ok, snapshot} -> due?(Machine.from_persisted_snapshot(snapshot), now)
        :none -> false
        {:error, reason} -> {:error, reason}
      end
    else
      case read(node_id, opts) do
        {:ok, machine} -> due?(machine, now)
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

    case nodes do
      {:ok, node_ids} -> {:ok, rotate_take(node_ids, opts)}
      error -> error
    end
  end

  # The bounded rotating window (the Lease/Reaper pattern).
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
