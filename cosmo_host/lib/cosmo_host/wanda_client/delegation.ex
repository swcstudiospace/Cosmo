defmodule CosmoHost.WandaClient.Delegation do
  @moduledoc """
  The tool-surface delegation map (COSMO-36), as ruled by the owner
  under D3 (2026-12-29, card widget-68e9592b6cb5): SPLIT BY SURFACE.

  A surface has exactly one home:

    * Cosmo's native surfaces — the served tools in
      `CosmoHost.KeptTools` (the gate trio, the desk read set, the
      Ultrathink reads, and the bounded actions `skill_read` /
      `forge_run` / `dispatch`) plus the continuum ledger — are NEVER
      delegated. `CosmoHost.WandaClient` refuses them by name.
    * Wanda's execution and user-facing surfaces delegate to the base
      through the client: the work-tree tools the connector declares
      (`read`, `list`, `search` at read access; `edit`, `write`,
      `shell`, `job_*` above it) and the connector's own tools
      (`wanda_status`, the task inbox tools).
    * Anything else is UNRULED. Unruled surfaces stay host-native by
      default (the COSMO-36 step PRD): the client never delegates a
      name the map does not name, so a tool Wanda gains later is not
      silently adopted — it is routed only once the map names it.

  The map is data, stated flat here and nowhere else (design of
  record: W5-DESIGN.md sections 1 and 3).
  """

  alias CosmoHost.KeptTools

  # Wanda work-tree reads, served at the connector's `read` access.
  @delegated_read ~w(read list search)

  # The connector front's own read tools (connector/src/tools.mjs:
  # wanda_status is declared read-only by the front itself, and
  # wanda_tasks only lists the inbox).
  @delegated_front_read ~w(wanda_status wanda_tasks)

  # Wanda surfaces above read access, in the connector's own tiers
  # (connector/README.md): the edit tier adds the file-changing tools
  # and the task-inbox tools that change task state; the work tier
  # adds command execution in the guest. Known to the map; the client
  # calls them only when its configured access reaches the tier —
  # the access is raised by an owner ruling, never by default
  # (W5-DESIGN.md section 2).
  @delegated_edit ~w(edit write wanda_task_take wanda_task_report)
  @delegated_work ~w(shell job_start job_poll job_wait job_kill)
  @delegated_above_read @delegated_edit ++ @delegated_work

  @doc "Cosmo's native served tools (never delegated)."
  @spec native_tools() :: [String.t()]
  def native_tools, do: KeptTools.tools()

  @doc "Wanda surfaces delegated at read access."
  @spec delegated_read() :: [String.t()]
  def delegated_read, do: @delegated_read ++ @delegated_front_read

  @doc "Wanda surfaces delegated only above read access."
  @spec delegated_above_read() :: [String.t()]
  def delegated_above_read, do: @delegated_above_read

  @doc """
  Route one tool name: `:native`, `{:delegated, tier}` with tier
  `:read`, `:edit` or `:work` (the connector's access tiers), or
  `:unruled`.
  """
  @spec route(term()) :: :native | {:delegated, :read | :edit | :work} | :unruled
  def route(name) when is_binary(name) do
    cond do
      name in native_tools() -> :native
      name in delegated_read() -> {:delegated, :read}
      name in @delegated_edit -> {:delegated, :edit}
      name in @delegated_work -> {:delegated, :work}
      true -> :unruled
    end
  end

  def route(_name), do: :unruled

  @doc "Whether the map delegates this name at any access level."
  @spec delegated?(term()) :: boolean()
  def delegated?(name), do: match?({:delegated, _level}, route(name))
end
