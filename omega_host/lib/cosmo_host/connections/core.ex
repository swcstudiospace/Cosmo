defmodule CosmoHost.Connections.Core do
  @moduledoc """
  The Core connection (Wave 4): gsd-pstack's registry surface, reached
  exactly as the `custom.core` connector reaches it — the repo's own
  stdlib script on the host (`omp-plugin/scripts/tool_registry.py
  --validate`, read-only). Core has no MCP server and no invented API;
  the admitted scope is the connector's: registry reads plus the
  runner's gated lifecycle. This wave's live read is `core_validate`.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @doc """
  The live read: validate Core's tool registry. `{:ok, summary}` with
  the registry's tool count, or `{:error, reason}`.
  """
  def read do
    case Exec.cmd("python3", ["omp-plugin/scripts/tool_registry.py", "--validate"], 60,
           cd: Connections.repo(:core_repo)
         ) do
      {:ok, out} -> parse_validate(out)
      {:error, e} -> {:error, "core_validate exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc "Parse `tool_registry.py --validate` output (pure; fixture-tested)."
  def parse_validate(out) do
    case Regex.run(~r/OK: registry valid \((\d+) tools\)/, out) do
      [_, count] ->
        {:ok,
         %{
           "tool" => "core_validate",
           "registry" => "omp-plugin/registry/tools.json",
           "registry_tools" => String.to_integer(count),
           "verdict" => "registry valid"
         }}

      _ ->
        {:error,
         "core_validate: unexpected output: #{out |> String.split("\n") |> hd() |> String.slice(0, 200)}"}
    end
  end
end
