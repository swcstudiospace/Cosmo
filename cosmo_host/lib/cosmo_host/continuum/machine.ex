defmodule CosmoHost.Continuum.Machine do
  @moduledoc """
  The Continuum Kernel phase machine — phase machine version **1.2.0**
  (kernel SPEC 1.0.0 §2/§3/§4, extended by the continuum edge-case
  fixes W1) as a plain Elixir value.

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

    * six states, `landed` the only terminal state — no event exits it;
    * fifteen events; `REPROPOSE` (held → proposed) is the only backward edge;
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
  """

  alias CosmoHost.Native

  @version "1.2.0"
  @states ["proposed", "active", "gated", "held", "landed", "orphaned"]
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
    "REPARENT"
  ]

  @default_lease_sla_seconds 7_200

  @type t :: %{required(String.t()) => term()}

  @doc "The phase machine version."
  @spec version() :: String.t()
  def version, do: @version

  @doc "The six states."
  @spec states() :: [String.t()]
  def states, do: @states

  @doc "The fifteen events."
  @spec events() :: [String.t()]
  def events, do: @events

  @doc "The default heartbeat-lease SLA in seconds (2 h), declared per node at ACTIVATE."
  @spec default_lease_sla_seconds() :: pos_integer()
  def default_lease_sla_seconds, do: @default_lease_sla_seconds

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
    held_from = context["holdOrigin"] || "none"

    if payload_guard?(context, type, event) do
      case Native.phase_step(from, type, held_from, evidence?(event)) do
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

  defp payload_guard?(_context, _type, _event), do: true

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

  defp note(_context, "GATE", event), do: event["question"]
  defp note(_context, "LAND", event), do: event["evidenceRef"]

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
  # PR #418).
  @max_lease_sla_seconds 30 * 24 * 3_600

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
  defp update_context(context, "GATE", _origin, event),
    do: context |> drop_lease() |> Map.put("gateQuestion", event["question"])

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
    |> Map.delete("gateQuestion")
    |> issue_lease(
      context["holder"] || context["owner"],
      lease_sla(%{}, context),
      event["at"] || ""
    )
  end

  # The gate was answered, so its question goes with it.
  defp update_context(context, "GATE_REJECT", origin, event),
    do: context |> hold(origin, event) |> Map.delete("gateQuestion")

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
      |> Map.drop([
        "holdReason",
        "holdOrigin",
        "gateQuestion",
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

  # Where RESUME lands, from the recorded hold origin (kernel rule:
  # a hold out of a gate returns to the gate; 1.2.0 adds orphaned).
  defp resume_target(%{"holdOrigin" => "gated"}), do: "gated"
  defp resume_target(%{"holdOrigin" => "orphaned"}), do: "orphaned"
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
