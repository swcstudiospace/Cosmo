defmodule CosmoHost.Continuum.Machine do
  @moduledoc """
  The Continuum Kernel phase machine — phase machine version **1.1.0**
  (kernel SPEC 1.0.0 §2/§3/§4) as a plain Elixir value.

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

  alias CosmoHost.Native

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

  @type t :: %{required(String.t()) => term()}

  @doc "The phase machine version."
  @spec version() :: String.t()
  def version, do: @version

  @doc "The five states."
  @spec states() :: [String.t()]
  def states, do: @states

  @doc "The nine events."
  @spec events() :: [String.t()]
  def events, do: @events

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
  or the LAND evidence guard). A refusal changes nothing and is never
  mirrored (SPEC §3).
  """
  @spec send(t(), map()) :: {:ok, t(), map()} | :refused
  def send(%{"state" => from, "context" => context}, %{"type" => type} = event)
      when type in @events and is_binary(from) do
    held_from = context["holdOrigin"] || "none"

    case Native.phase_step(from, type, held_from, evidence?(event)) do
      {:ok, {true, to, origin}} -> transition(context, from, to, type, origin, event)
      _refused -> :refused
    end
  end

  def send(_machine, _event), do: :refused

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
      |> put_opt("note", note(type, event))

    context = update_context(context, type, origin, event)
    context = Map.put(context, "history", context["history"] ++ [record])

    {:ok, %{"state" => to, "context" => context}, record}
  end

  defp note("GATE", event), do: event["question"]
  defp note("LAND", event), do: event["evidenceRef"]
  defp note(type, event) when type in ["HOLD", "BLOCK", "GATE_REJECT"], do: event["reason"]
  defp note(type, event) when type in ["GATE_APPROVE", "REPROPOSE"], do: event["note"]
  defp note(_type, _event), do: nil

  defp update_context(context, "GATE", _origin, event),
    do: Map.put(context, "gateQuestion", event["question"])

  defp update_context(context, "LAND", _origin, event),
    do: Map.put(context, "evidenceRef", event["evidenceRef"])

  defp update_context(context, "GATE_APPROVE", _origin, _event),
    do: Map.delete(context, "gateQuestion")

  # The gate was answered, so its question goes with it.
  defp update_context(context, "GATE_REJECT", origin, event),
    do: context |> hold(origin, event) |> Map.delete("gateQuestion")

  # A hold from a gate keeps the question: RESUME returns to the gate
  # (kernel machine 1.1.0, recordHoldFromGated).
  defp update_context(context, type, origin, event) when type in ["HOLD", "BLOCK"],
    do: hold(context, origin, event)

  defp update_context(context, "RESUME", _origin, _event),
    do: Map.drop(context, ["holdReason", "holdOrigin"])

  defp update_context(context, "REPROPOSE", _origin, _event),
    do: Map.drop(context, ["holdReason", "holdOrigin", "gateQuestion"])

  defp update_context(context, "ACTIVATE", _origin, _event), do: context

  defp hold(context, origin, event),
    do: Map.merge(context, %{"holdReason" => event["reason"], "holdOrigin" => origin})

  # Absent and empty both omit the key, matching the kernel machine's
  # conditional spreads (`...(cond ? { note } : {})`).
  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, _key, ""), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)
end
