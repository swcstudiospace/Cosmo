defmodule CosmoHost.Continuum.Machine do
  @moduledoc """
  The Continuum Kernel phase machine — phase machine version **1.3.0**
  (kernel SPEC 1.0.0 §2/§3/§4, extended by the continuum edge-case
  fixes W1 and W3) as a plain Elixir value.

  Which transitions are legal, and where each one leads, is decided by the
  kernel twin (`CosmoHost.Native.phase_step/4`), the single source of truth.
  This module owns the record around that decision: identical history-record
  shapes and context updates to the estate kernel's XState machine
  (`@continuum/kernel`, `phase-state.machine.ts`), so the record this host
  writes is indistinguishable from the reference implementation's. The context
  is kept string-keyed so a node's persisted snapshot has exactly the XState
  persisted-snapshot shape the kernel ledger carries (conformance K8/K10 read
  that shape).

  Semantics that are load-bearing (SPEC §4):

    * seven states, `landed` the only terminal state — no event exits it;
    * eighteen events; `REPROPOSE` (held → proposed) is the only backward edge;
    * holds record their origin state; `RESUME` returns to the recorded
      origin only — a node held out of a gate returns to its gate, with
      the gate question preserved (a `GATE_REJECT` hold has no question:
      the gate was answered, and the machine clears it, as the kernel
      machine does);
    * `BLOCK` is a hold with kind blocked — a held state, never terminal;
    * `LAND` is evidence-guarded in the machine itself (layer 1 of
      SPEC §4.1): an empty `evidenceRef` never lands. The driver adds
      layer 2 — the ref must resolve in the ledger — before the event
      is ever sent.

  Machine 1.2.0 (edge-case fixes W1 — EC-1, EC-8, EC-9):

    * `orphaned` is a phase: the executor is gone and nobody chose to
      hold the node. `active` carries a **heartbeat lease** in its
      context — `holder`, `leaseSlaSeconds` (default
      #{7200} s = 2 h, declared per node at ACTIVATE for long
      operations), `leaseIssuedAt`, `leaseExpiresAt`,
      `lastHeartbeatAt`. `HEARTBEAT` renews it (holder-only at the
      `CosmoHost.Continuum.Lease` surface); `EXPIRE` fires at lapse:
      active → orphaned, the last holder recorded as `lastHolder`.
    * From orphaned: `ADOPT` (a new holder, recorded, fresh lease) →
      active, or `STOP` → held with reason. `HOLD`/`BLOCK` from
      orphaned also hold, with origin `orphaned`; `RESUME` from such a
      hold returns to orphaned.
    * `TRANSFER` (active / gated, self-step) is the only way a
      continuation takes a node: it records the old holder, the new
      holder and the reason, and re-issues the lease to the new
      holder. It is refused without a `newHolder`, as `ADOPT` is
      refused without a `holder`.
    * `STOP` closes any live phase into held with the origin recorded
      — from orphaned it is the node's own stop; from the other live
      phases it is the reaper's close verb
      (`CosmoHost.Continuum.Reaper`).
    * `REPARENT` (proposed / active / gated / orphaned, self-step)
      changes the node's recorded `parent` — the reparenting step the
      driver's parent-close rule requires before a node with live
      children can LAND. A held node's parentage is changed only
      after it leaves held (RESUME / REPROPOSE).
    * Lease payloads that differ from the defaults ride the history
      record's `note` as a JSON object (the LAND evidence pattern), so
      ledger replay reconstructs holder, SLA and parent exactly.

  Machine 1.3.0 (edge-case fixes W3 — EC-7, EC-4):

    * `dormant` is a phase: intentionally idle and **armed** — not
      running, not stopped, not waiting on a human. `DORMANT` enters
      it from `proposed` or `active` only with a named **wake
      condition** and a **check-in cadence** (seconds, declared on the
      event, clamped like the lease SLA): the machine refuses a
      DORMANT that names neither, exactly as it refuses a LAND
      without evidence. The record carries `wakeCondition`,
      `checkinSeconds`, `dormantSince`, `lastCheckinAt`,
      `nextCheckinAt`, the optional `checkinMonitor` (the hook/cron
      whose existence is the heartbeat) and `dormantOrigin` — the
      phase the node slept from. Entering dormancy suspends the
      active lease (the node is not working); the holder stays
      recorded.
    * `CHECKIN` (dormant, self-step) renews the cadence window;
      `WAKE` returns the node to its `dormantOrigin` — to `active`
      with a fresh lease under the recorded holder, or to `proposed`.
      A dormant node whose cadence lapses is orphaned by the same
      `EXPIRE` as a lapsed lease: dormancy without its heartbeat is
      death, and the record says so. `HOLD` / `BLOCK` / `STOP` from
      dormant hold with origin `dormant`; `RESUME` from such a hold
      returns to dormant with its wake condition and cadence intact
      (the record carries the dormancy origin as its own field —
      `dormantOrigin` — because a node has two origins to remember:
      where a hold came from, and where it slept from; the twin's
      `WAKE` step is judged on the dormancy origin, as `RESUME` is
      judged on the hold origin).
    * A `GATE` record now carries the whole gate: `gateQuestion`,
      `gateOwner` (default: the node's owner), `gateExpiresAt` (when
      declared — an expiry is an ISO instant, never a duration) and
      `gateSubject` (the node the gate is about, when it is about
      one). The expiry and subject mechanics live in
      `CosmoHost.Continuum.Gates`; the machine only records them, in
      the GATE row's note as JSON when they are present (the plain
      question string otherwise, as before 1.3.0).
  """

  alias CosmoHost.Native

  @version "1.3.0"
  @states ["proposed", "active", "gated", "held", "landed", "orphaned", "dormant"]
  @events [
    "ACTIVATE",
    "GATE",
    "GATE_APPROVE",
    "GATE_REJECT",
    "HOLD",
    "BLOCK",
    "RESUME",
    "REPROPOSE",
    "LAND",
    "HEARTBEAT",
    "EXPIRE",
    "ADOPT",
    "STOP",
    "TRANSFER",
    "REPARENT",
    "DORMANT",
    "WAKE",
    "CHECKIN"
  ]

  @default_lease_sla_seconds 7_200
  @default_checkin_seconds 86_400
  @max_lease_sla_seconds 30 * 24 * 3_600

  @type t :: %{required(String.t()) => term()}

  @doc "The phase machine version."
  @spec version() :: String.t()
  def version, do: @version

  @doc "The seven states."
  @spec states() :: [String.t()]
  def states, do: @states

  @doc "The eighteen events."
  @spec events() :: [String.t()]
  def events, do: @events

  @doc "The default heartbeat-lease SLA in seconds (2 h), declared per node at ACTIVATE."
  @spec default_lease_sla_seconds() :: pos_integer()
  def default_lease_sla_seconds, do: @default_lease_sla_seconds

  @doc "The default dormancy check-in cadence in seconds (24 h), declared per node at DORMANT."
  @spec default_checkin_seconds() :: pos_integer()
  def default_checkin_seconds, do: @default_checkin_seconds

  @doc "A fresh machine for a node, in `proposed` with an empty history."
  @spec new(String.t(), String.t(), String.t()) :: t()
  def new(node_id, title, owner) do
    %{
      "state" => "proposed",
      "context" => %{
        "nodeId" => node_id,
        "title" => title,
        "owner" => owner,
        "history" => []
      }
    }
  end

  @doc "The current state."
  @spec state(t()) :: String.t()
  def state(%{"state" => state}), do: state

  @doc "The string-keyed context."
  @spec context(t()) :: map()
  def context(%{"context" => context}), do: context

  @doc "The history records, oldest first."
  @spec history(t()) :: [map()]
  def history(%{"context" => %{"history" => history}}), do: history

  @doc """
  Send an event (a string-keyed map with `"type"` plus the event's
  payload fields). Returns `{:ok, machine, record}` when the machine
  took the transition — the history grows by exactly `record` — or
  `:refused` when it did not (illegal transition for the current state,
  the LAND evidence guard, or a missing holder on ADOPT / TRANSFER).
  A refusal changes nothing and is never mirrored (SPEC §3).
  """
  @spec send(t(), map()) :: {:ok, t(), map()} | :refused
  def send(%{"state" => from, "context" => context}, %{"type" => type} = event)
      when type in @events and is_binary(from) do
    # The origin a step is judged on is the recorded origin relevant
    # to that step: RESUME is judged on the hold origin; steps out
    # of dormancy are judged on the dormancy origin (1.3.0) — WAKE,
    # which returns on it, and CHECKIN / REPARENT, which the twins
    # judge carrying it through (review F-1 on PR #431: judging
    # those two on the hold origin made this machine's step result
    # diverge from the twins'). A node remembers both, separately.
    judged_origin =
      if from == "dormant" and type in ["WAKE", "CHECKIN", "REPARENT"],
        do: context["dormantOrigin"] || "none",
        else: context["holdOrigin"] || "none"

    if payload_guard?(context, type, event) do
      case Native.phase_step(from, type, judged_origin, evidence?(event)) do
        {:ok, {true, to, origin}} -> transition(context, from, to, type, origin, event)
        _refused -> :refused
      end
    else
      :refused
    end
  end

  def send(_machine, _event), do: :refused

  # Holder-bearing events name their holder in the machine itself:
  # an ADOPT or TRANSFER that names nobody is not a succession, it is
  # a label — refused, like a LAND without evidence. A REPARENT that
  # names the node itself as its own parent is likewise refused.
  defp payload_guard?(_context, "ADOPT", event), do: non_empty?(event["holder"])
  defp payload_guard?(_context, "TRANSFER", event), do: non_empty?(event["newHolder"])

  defp payload_guard?(context, "REPARENT", event),
    do: Map.has_key?(event, "newParent") and event["newParent"] != context["nodeId"]

  # Dormancy is a claim with evidence (1.3.0, EC-7): a DORMANT that
  # names no wake condition, or a cadence that is not a usable
  # duration, is not dormancy — it is the old ambiguity with a new
  # label, and the machine refuses it here, before any twin is
  # consulted, exactly as it refuses an unheld ADOPT.
  defp payload_guard?(_context, "DORMANT", event) do
    non_empty?(event["wakeCondition"]) and
      (checkin_seconds(event) != nil or not Map.has_key?(event, "checkinSeconds"))
  end

  defp payload_guard?(_context, _type, _event), do: true

  # The cadence a DORMANT declares: an integer in the lease SLA's
  # range (1 s..30 days), or nil when the event declares none (the
  # default applies) — and nil-with-a-key-present when what was
  # declared is unusable, which the guard above refuses.
  defp checkin_seconds(event) do
    case event["checkinSeconds"] do
      seconds when is_integer(seconds) and seconds in 1..@max_lease_sla_seconds -> seconds
      _ -> nil
    end
  end

  defp non_empty?(value), do: is_binary(value) and value != ""

  @doc """
  The XState persisted-snapshot shape for this machine — the exact
  JSON the kernel ledger's `continuum_snapshots.snapshot` column
  carries, so the estate's restore/replay tooling reads this host's
  snapshots unmodified.
  """
  @spec persisted_snapshot(t()) :: map()
  def persisted_snapshot(machine) do
    %{
      "status" => if(machine["state"] == "landed", do: "done", else: "active"),
      "value" => machine["state"],
      "historyValue" => %{},
      "context" => machine["context"],
      "children" => %{}
    }
  end

  @doc "Rebuild a machine from a persisted snapshot (SPEC §6 restore)."
  @spec from_persisted_snapshot(map()) :: t()
  def from_persisted_snapshot(%{"value" => state, "context" => context}) do
    %{"state" => state, "context" => context}
  end

  defp evidence?(%{"evidenceRef" => ref}), do: is_binary(ref) and ref != ""
  defp evidence?(_event), do: false

  # Append exactly one history record and apply the context update.
  # Record key presence mirrors the kernel machine's actions: `note`
  # appears only where the XState record carries one, `origin` only on
  # transitions into `held`.
  defp transition(context, from, to, type, origin, event) do
    record =
      %{"from" => from, "to" => to, "event" => type, "at" => event["at"] || ""}
      |> put_opt("origin", if(to == "held", do: origin))
      |> put_opt("note", note(context, type, event))

    context = update_context(context, type, origin, event)
    context = Map.put(context, "history", context["history"] ++ [record])

    {:ok, %{"state" => to, "context" => context}, record}
  end

  # A GATE with no expiry and no subject keeps the pre-1.3.0 note —
  # the bare question — so old and new records read alike. A gate
  # that carries its death conditions (1.3.0, EC-4) rides them in the
  # note as JSON, the lease-payload pattern, so replay reconstructs
  # the whole gate record from the row alone.
  defp note(_context, "GATE", event) do
    payload =
      %{}
      |> put_if_present("gateOwner", event)
      |> put_if_present("gateExpiresAt", event)
      |> put_if_present("gateSubject", event)

    if payload == %{} do
      event["question"]
    else
      Jason.encode!(Map.put(payload, "question", event["question"]))
    end
  end

  defp note(_context, "LAND", event), do: event["evidenceRef"]

  # The dormancy claim rides its DORMANT row the same way: wake
  # condition, cadence (only when it differs from the default) and
  # the monitor, when one is named — replay reconstructs the claim
  # exactly.
  defp note(_context, "DORMANT", event) do
    payload =
      %{"wakeCondition" => event["wakeCondition"]}
      |> put_unless(
        "checkinSeconds",
        checkin_seconds(event) || @default_checkin_seconds,
        @default_checkin_seconds
      )
      |> put_if_present("checkinMonitor", event)

    Jason.encode!(payload)
  end

  defp note(_context, "WAKE", event), do: event["note"] || event["reason"]

  defp note(_context, "CHECKIN", event) do
    lease_note(%{} |> put_if_present("checkinMonitor", event))
  end

  defp note(_context, type, event) when type in ["HOLD", "BLOCK", "GATE_REJECT", "STOP"],
    do: event["reason"]

  defp note(_context, "EXPIRE", event), do: event["reason"] || "lease expired"

  defp note(_context, type, event) when type in ["GATE_APPROVE", "REPROPOSE", "RESUME"],
    do: event["note"]

  defp note(context, "ACTIVATE", event), do: lease_note(activate_payload(context, event))
  defp note(context, "HEARTBEAT", event), do: lease_note(heartbeat_payload(context, event))

  defp note(_context, "ADOPT", event) do
    lease_note(%{
      "holder" => event["holder"],
      "leaseSlaSeconds" => lease_sla(event, nil)
    })
  end

  defp note(context, "TRANSFER", event) do
    lease_note(%{
      "holder" => event["newHolder"],
      "oldHolder" => context["holder"] || context["owner"],
      "reason" => event["reason"] || "",
      "leaseSlaSeconds" => lease_sla(event, context)
    })
  end

  defp note(_context, "REPARENT", event) do
    lease_note(%{"newParent" => event["newParent"], "reason" => event["reason"] || ""})
  end

  defp note(_context, _type, _event), do: nil

  # The lease payload an ACTIVATE row must carry for replay to
  # reconstruct the lease exactly: only the fields that differ from
  # what replay derives on its own (holder = owner, the default SLA,
  # no parent). An all-default ACTIVATE carries no note, exactly as
  # before 1.2.0.
  defp activate_payload(context, event) do
    holder = if non_empty?(event["holder"]), do: event["holder"], else: context["owner"]

    %{}
    |> put_unless("holder", holder, context["owner"])
    |> put_unless("leaseSlaSeconds", lease_sla(event, nil), @default_lease_sla_seconds)
    |> put_if_present("parent", event)
  end

  defp heartbeat_payload(context, _event) do
    %{}
    |> put_unless(
      "leaseSlaSeconds",
      context["leaseSlaSeconds"] || @default_lease_sla_seconds,
      @default_lease_sla_seconds
    )
  end

  defp put_unless(map, _key, value, value), do: map
  defp put_unless(map, key, value, _default), do: Map.put(map, key, value)

  defp put_if_present(map, key, event) do
    if Map.has_key?(event, key), do: Map.put(map, key, event[key]), else: map
  end

  defp lease_note(payload) when payload == %{}, do: nil
  defp lease_note(payload), do: Jason.encode!(payload)

  # The SLA an event declares, else the context's, else the default.
  # A declared SLA outside 1 s..30 days is not a lease, it is a way to
  # never expire: it falls back to the default (review F-42 on
  # PR #418). The bound itself is declared with the module's other
  # attributes at the head of this file (the dormancy cadence reads
  # it too, and an attribute must be set before it is read).
  defp lease_sla(event, context) do
    cond do
      is_integer(event["leaseSlaSeconds"]) and
          event["leaseSlaSeconds"] in 1..@max_lease_sla_seconds ->
        event["leaseSlaSeconds"]

      is_map(context) and is_integer(context["leaseSlaSeconds"]) and
          context["leaseSlaSeconds"] in 1..@max_lease_sla_seconds ->
        context["leaseSlaSeconds"]

      true ->
        @default_lease_sla_seconds
    end
  end

  # Issue (or re-issue) the lease in the context: the holder, the SLA
  # and the window [at, at + SLA]. An unparseable `at` issues a lease
  # with no expiry — the Lease surface reads a missing expiry as
  # not-expired, never as lapsed.
  defp issue_lease(context, holder, sla, at) do
    context
    |> Map.merge(%{
      "holder" => holder,
      "leaseSlaSeconds" => sla,
      "leaseIssuedAt" => at,
      "lastHeartbeatAt" => at
    })
    |> put_expiry(at, sla)
  end

  defp renew_lease(context, at) do
    sla = lease_sla(%{}, context)

    context
    |> Map.put("lastHeartbeatAt", at)
    |> put_expiry(at, sla)
  end

  defp put_expiry(context, at, sla) do
    case expiry(at, sla) do
      nil -> Map.delete(context, "leaseExpiresAt")
      expires -> Map.put(context, "leaseExpiresAt", expires)
    end
  end

  defp expiry(at, sla) when is_binary(at) and is_integer(sla) do
    case DateTime.from_iso8601(at) do
      {:ok, datetime, _offset} ->
        datetime
        |> DateTime.add(sla, :second)
        |> DateTime.truncate(:millisecond)
        |> DateTime.to_iso8601()

      _ ->
        nil
    end
  end

  defp expiry(_at, _sla), do: nil

  defp drop_lease(context),
    do: Map.drop(context, ["leaseIssuedAt", "leaseExpiresAt", "lastHeartbeatAt"])

  # Gating suspends the lease window (the holder is waiting, not
  # working); the holder and SLA stay recorded so GATE_APPROVE
  # re-issues the lease to the same holder (review F-28 on PR #418).
  # 1.3.0: the gate record is the whole gate (EC-4) — question,
  # owner (default: the node's owner), expiry and subject, each
  # recorded when the GATE names it and cleared when it does not,
  # so a re-gate never inherits a dead gate's death conditions.
  defp update_context(context, "GATE", _origin, event) do
    context
    |> drop_lease()
    |> Map.put("gateQuestion", event["question"])
    |> Map.put("gateOwner", event["gateOwner"] || context["owner"])
    |> put_or_delete("gateExpiresAt", event["gateExpiresAt"])
    |> put_or_delete("gateSubject", event["gateSubject"])
  end

  # Landing closes the lease: a landed node has no holder and no
  # window (the holder of record lives in the transition history).
  defp update_context(context, "LAND", _origin, event),
    do:
      context
      |> drop_lease()
      |> Map.drop(["holder", "leaseSlaSeconds"])
      |> Map.put("evidenceRef", event["evidenceRef"])

  # Returning to active re-issues the lease to the recorded holder.
  defp update_context(context, "GATE_APPROVE", _origin, event) do
    context
    |> drop_gate()
    |> issue_lease(
      context["holder"] || context["owner"],
      lease_sla(%{}, context),
      event["at"] || ""
    )
  end

  # The gate was answered, so its question goes with it.
  defp update_context(context, "GATE_REJECT", origin, event),
    do: context |> hold(origin, event) |> drop_gate()

  # A hold from a gate keeps the question: RESUME returns to the gate
  # (kernel machine 1.1.0, recordHoldFromGated). A hold suspends the
  # lease: RESUME into active re-issues it.
  defp update_context(context, type, origin, event) when type in ["HOLD", "BLOCK"],
    do: context |> drop_lease() |> hold(origin, event)

  # STOP is a hold with its origin recorded, from any live phase.
  defp update_context(context, "STOP", origin, event),
    do: context |> drop_lease() |> hold(origin, event)

  defp update_context(context, "RESUME", _origin, event) do
    target = resume_target(context)
    context = Map.drop(context, ["holdReason", "holdOrigin"])

    if target == "active" do
      # The lease re-issues to the recorded holder, never to a holder
      # the RESUME event names: succession is TRANSFER's recorded
      # step, and a RESUME that could rename the holder would be an
      # unrecorded one (review F-10 on PR #418).
      issue_lease(
        context,
        context["holder"] || context["owner"],
        lease_sla(%{}, context),
        event["at"] || ""
      )
    else
      context
    end
  end

  defp update_context(context, "REPROPOSE", _origin, _event),
    do:
      context
      |> drop_lease()
      |> drop_gate()
      |> drop_dormancy()
      |> Map.drop([
        "holdReason",
        "holdOrigin",
        "holder",
        "leaseSlaSeconds",
        "lastHolder",
        "orphanedAt",
        "transferredFrom",
        "transferReason"
      ])

  defp update_context(context, "ACTIVATE", _origin, event) do
    holder = if non_empty?(event["holder"]), do: event["holder"], else: context["owner"]

    context =
      issue_lease(
        context,
        holder,
        lease_sla(event, nil),
        event["at"] || ""
      )

    if Map.has_key?(event, "parent") and is_binary(event["parent"]) do
      if event["parent"] == "",
        do: Map.delete(context, "parent"),
        else: Map.put(context, "parent", event["parent"])
    else
      context
    end
  end

  defp update_context(context, "HEARTBEAT", _origin, event),
    do: renew_lease(context, event["at"] || "")

  defp update_context(context, "EXPIRE", _origin, event) do
    context
    |> drop_lease()
    |> Map.drop(["leaseSlaSeconds"])
    |> Map.merge(%{
      "lastHolder" => context["holder"] || context["owner"],
      "orphanedAt" => event["at"] || ""
    })
    |> Map.delete("holder")
    |> drop_dormancy_if_dormant()
  end

  # Entering dormancy (1.3.0): the claim is recorded whole — wake
  # condition, cadence, the window [at, at + cadence] the check-ins
  # must land in, the monitor when one is named, and the origin the
  # WAKE will return to (the step's own origin). The active lease is
  # suspended exactly as GATE suspends it: the holder is not working,
  # and WAKE into active re-issues the lease.
  defp update_context(context, "DORMANT", origin, event) do
    cadence = checkin_seconds(event) || @default_checkin_seconds
    at = event["at"] || ""

    context
    |> drop_lease()
    |> Map.merge(%{
      "wakeCondition" => event["wakeCondition"],
      "checkinSeconds" => cadence,
      "dormantSince" => at,
      "lastCheckinAt" => at,
      "dormantOrigin" => origin
    })
    |> put_or_delete("checkinMonitor", event["checkinMonitor"])
    |> put_expiry_at("nextCheckinAt", at, cadence)
  end

  # A check-in renews the cadence window from the check-in's own
  # instant; a monitor named on the check-in replaces the recorded
  # one (a hook that was re-armed under a new name is the heartbeat
  # now).
  defp update_context(context, "CHECKIN", _origin, event) do
    cadence =
      case context["checkinSeconds"] do
        seconds when is_integer(seconds) and seconds in 1..@max_lease_sla_seconds -> seconds
        _ -> @default_checkin_seconds
      end

    at = event["at"] || ""

    context
    |> Map.put("lastCheckinAt", at)
    |> put_or_delete("checkinMonitor", event["checkinMonitor"] || context["checkinMonitor"])
    |> put_expiry_at("nextCheckinAt", at, cadence)
  end

  # (The dormancy field helpers — drop_dormancy/1,
  # drop_dormancy_if_dormant/1, put_expiry_at/3 — live below the
  # update_context clauses, with the other context helpers.)

  # Waking is leaving dormancy: the claim is spent. Into active the
  # lease re-issues to the recorded holder, as on GATE_APPROVE; into
  # proposed the node simply waits to be activated again.
  defp update_context(context, "WAKE", _origin, event) do
    target = context["dormantOrigin"] || "active"
    context = drop_dormancy(context)

    if target == "active" do
      issue_lease(
        context,
        context["holder"] || context["owner"],
        lease_sla(%{}, context),
        event["at"] || ""
      )
    else
      context
    end
  end

  defp update_context(context, "ADOPT", _origin, event) do
    context
    |> Map.drop(["lastHolder", "orphanedAt", "transferredFrom", "transferReason"])
    |> issue_lease(event["holder"], lease_sla(event, nil), event["at"] || "")
  end

  defp update_context(context, "TRANSFER", _origin, event) do
    context =
      Map.merge(context, %{
        "transferredFrom" => context["holder"] || context["owner"],
        "transferReason" => event["reason"] || ""
      })

    # Only an active node has a live lease window to re-issue; a
    # gated node's lease is suspended (GATE dropped the window), so
    # a transfer there changes the recorded holder and nothing else
    # (review F-48 on PR #418).
    if Map.has_key?(context, "leaseExpiresAt") do
      issue_lease(context, event["newHolder"], lease_sla(event, context), event["at"] || "")
    else
      Map.put(context, "holder", event["newHolder"])
    end
  end

  defp update_context(context, "REPARENT", _origin, event) do
    if event["newParent"] in [nil, ""] do
      Map.delete(context, "parent")
    else
      Map.put(context, "parent", event["newParent"])
    end
  end

  defp update_context(context, _type, _origin, _event), do: context

  # An EXPIRE out of dormancy (1.3.0) is a lapsed cadence, not a
  # lapsed lease: the dormancy claim is spent, so its fields go with
  # it — the orphaned record names the wake condition that failed in
  # the EXPIRE row's reason, written by the surface that fired it.
  defp drop_gate(context),
    do: Map.drop(context, ["gateQuestion", "gateOwner", "gateExpiresAt", "gateSubject"])

  defp put_or_delete(map, key, value) when is_binary(value) and value != "",
    do: Map.put(map, key, value)

  defp put_or_delete(map, key, _value), do: Map.delete(map, key)

  defp drop_dormancy_if_dormant(context) do
    if Map.has_key?(context, "dormantOrigin"), do: drop_dormancy(context), else: context
  end

  defp drop_dormancy(context),
    do:
      Map.drop(context, [
        "wakeCondition",
        "checkinSeconds",
        "checkinMonitor",
        "dormantSince",
        "lastCheckinAt",
        "nextCheckinAt",
        "dormantOrigin"
      ])

  defp put_expiry_at(context, key, at, seconds) do
    case expiry(at, seconds) do
      nil -> Map.delete(context, key)
      expires -> Map.put(context, key, expires)
    end
  end

  # Where RESUME lands, from the recorded hold origin (kernel rule:
  # a hold out of a gate returns to the gate; 1.2.0 adds orphaned;
  # 1.3.0 adds dormant — a hold out of dormancy returns to dormancy,
  # with the wake condition and cadence the hold clause never
  # dropped).
  defp resume_target(%{"holdOrigin" => "gated"}), do: "gated"
  defp resume_target(%{"holdOrigin" => "orphaned"}), do: "orphaned"
  defp resume_target(%{"holdOrigin" => "dormant"}), do: "dormant"
  defp resume_target(%{"holdOrigin" => "proposed"}), do: "proposed"
  defp resume_target(_context), do: "active"

  defp hold(context, origin, event),
    do: Map.merge(context, %{"holdReason" => event["reason"], "holdOrigin" => origin})

  # Absent and empty both omit the key, matching the kernel machine's
  # conditional spreads (`...(cond ? { note } : {})`).
  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, _key, ""), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)
end
