defmodule OmegaHost.Continuum.Machine do
  @moduledoc """
  The Continuum Kernel phase machine — phase machine version **1.1.0**
  (kernel SPEC 1.0.0 §2/§3/§4) as a pure Elixir value.

  A semantic port of the estate kernel's XState machine
  (`@continuum/kernel`, `phase-state.machine.ts`): identical states,
  events, guards, history-record shapes and context updates, so the
  record this host writes is indistinguishable from the reference
  implementation's. The context is kept string-keyed so a node's
  persisted snapshot has exactly the XState persisted-snapshot shape
  the kernel ledger carries (conformance K8/K10 read that shape).

  Semantics that are load-bearing (SPEC §4):

    * five states, `landed` the only terminal state — no event exits it;
    * nine events; `REPROPOSE` (held → proposed) is the only backward edge;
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
  """

  @version "1.1.0"
  @states ["proposed", "active", "gated", "held", "landed"]
  @events [
    "ACTIVATE",
    "GATE",
    "GATE_APPROVE",
    "GATE_REJECT",
    "HOLD",
    "BLOCK",
    "RESUME",
    "REPROPOSE",
    "LAND"
  ]

  def version, do: @version
  def states, do: @states
  def events, do: @events

  @doc "A fresh machine for a node, in `proposed` with an empty history."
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

  def state(%{"state" => state}), do: state
  def context(%{"context" => context}), do: context
  def history(%{"context" => %{"history" => history}}), do: history

  @doc """
  Send an event (a string-keyed map with `"type"` plus the event's
  payload fields). Returns `{:ok, machine, record}` when the machine
  took the transition — the history grows by exactly `record` — or
  `:refused` when it did not (illegal transition for the current state,
  or the LAND evidence guard). A refusal changes nothing and is never
  mirrored (SPEC §3).
  """
  def send(machine, event) do
    type = event["type"]
    at = event["at"] || ""

    case {machine["state"], type} do
      {"proposed", "ACTIVATE"} ->
        transition(machine, "active", type, at)

      {"active", "GATE"} ->
        transition(machine, "gated", type, at,
          note: event["question"],
          context: &Map.put(&1, "gateQuestion", event["question"])
        )

      {"active", "LAND"} ->
        if is_binary(event["evidenceRef"]) and event["evidenceRef"] != "" do
          transition(machine, "landed", type, at,
            note: event["evidenceRef"],
            context: &Map.put(&1, "evidenceRef", event["evidenceRef"])
          )
        else
          :refused
        end

      {"active", hold} when hold in ["HOLD", "BLOCK"] ->
        transition(machine, "held", type, at,
          note: event["reason"],
          origin: "active",
          context:
            &(&1
              |> Map.put("holdReason", event["reason"])
              |> Map.put("holdOrigin", "active"))
        )

      {"gated", "GATE_APPROVE"} ->
        transition(machine, "active", type, at,
          note: event["note"],
          context: &Map.delete(&1, "gateQuestion")
        )

      {"gated", "GATE_REJECT"} ->
        transition(machine, "held", type, at,
          note: event["reason"],
          origin: "gated",
          context:
            &(&1
              |> Map.put("holdReason", event["reason"])
              |> Map.put("holdOrigin", "gated")
              |> Map.delete("gateQuestion"))
        )

      {"gated", hold} when hold in ["HOLD", "BLOCK"] ->
        # The gate question is deliberately preserved: RESUME returns
        # to the gate (kernel machine 1.1.0, recordHoldFromGated).
        transition(machine, "held", type, at,
          note: event["reason"],
          origin: "gated",
          context:
            &(&1
              |> Map.put("holdReason", event["reason"])
              |> Map.put("holdOrigin", "gated"))
        )

      {"held", "RESUME"} ->
        origin = machine["context"]["holdOrigin"] || "active"

        transition(machine, origin, type, at,
          context:
            &(&1
              |> Map.delete("holdReason")
              |> Map.delete("holdOrigin"))
        )

      {"held", "REPROPOSE"} ->
        transition(machine, "proposed", type, at,
          note: event["note"],
          context:
            &(&1
              |> Map.delete("holdReason")
              |> Map.delete("holdOrigin")
              |> Map.delete("gateQuestion"))
        )

      _ ->
        :refused
    end
  end

  @doc """
  The XState persisted-snapshot shape for this machine — the exact
  JSON the kernel ledger's `continuum_snapshots.snapshot` column
  carries, so the estate's restore/replay tooling reads this host's
  snapshots unmodified.
  """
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
  def from_persisted_snapshot(%{"value" => state, "context" => context}) do
    %{"state" => state, "context" => context}
  end

  # Append exactly one history record and apply the context update.
  # Record key presence mirrors the kernel machine's actions: `note`
  # appears only where the XState record carries one, `origin` only on
  # transitions into `held`.
  defp transition(machine, to, type, at, opts \\ []) do
    record =
      %{"from" => machine["state"], "to" => to, "event" => type, "at" => at}
      |> put_opt("origin", Keyword.get(opts, :origin))
      |> put_opt("note", Keyword.get(opts, :note))

    context = machine["context"]

    context =
      if Keyword.has_key?(opts, :context),
        do: Keyword.get(opts, :context).(context),
        else: context

    context = Map.put(context, "history", context["history"] ++ [record])

    {:ok, %{"state" => to, "context" => context}, record}
  end

  # Absent and empty both omit the key, matching the kernel machine's
  # conditional spreads (`...(cond ? { note } : {})`).
  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, _key, ""), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)
end
