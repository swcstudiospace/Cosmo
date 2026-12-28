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

  # Wanda surfaces above read access: the edit tier, the work tier,
  # and the task-inbox tools that change task state. Known to the map,
  # but the client's read-first posture refuses them until the
  # connector's access is raised by an owner ruling (W5-DESIGN.md
  # section 2).
  @delegated_above_read ~w(edit write shell job_start job_poll job_wait job_kill
                           wanda_task_take wanda_task_report)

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
  Route one tool name: `:native`, `{:delegated, :read}`,
  `{:delegated, :above_read}`, or `:unruled`.
  """
  @spec route(term()) :: :native | {:delegated, :read | :above_read} | :unruled
  def route(name) when is_binary(name) do
    cond do
      name in native_tools() -> :native
      name in delegated_read() -> {:delegated, :read}
      name in @delegated_above_read -> {:delegated, :above_read}
      true -> :unruled
    end
  end

  def route(_name), do: :unruled

  @doc "Whether the map delegates this name at any access level."
  @spec delegated?(term()) :: boolean()
  def delegated?(name), do: match?({:delegated, _level}, route(name))
end
