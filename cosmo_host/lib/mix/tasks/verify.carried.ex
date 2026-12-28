defmodule Mix.Tasks.Verify.Carried do
  @shortdoc "Loads every carried skill and default tool descriptor through the verifier"

  @moduledoc """
  Runs skill `LOAD` for every entry of `priv/skills/manifest.json` and tool
  `LOAD` for every tool of `CosmoHost.Agent.Tools.default/0` (see
  `docs/verification.md`). The application is not booted: only the verifier
  is started.

  Exits non-zero when any check fails, or the verifier cannot answer. The
  binary is the configured one, by default `priv/native/cosmo_verify_port`.

      mix verify.carried
  """

  use Mix.Task

  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Verifier
  alias CosmoHost.Skills

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _pid} = Verifier.start_link([])

    entries =
      case Skills.list() do
        {:ok, entries} -> entries
        {:error, message} -> Mix.raise(message)
      end

    tools = Tools.default()

    failures =
      Enum.flat_map(entries, &skill_failure/1) ++ Enum.flat_map(tools, &tool_failure/1)

    Enum.each(failures, fn failure -> Mix.shell().error(failure) end)

    summary =
      "verified #{length(entries)} skills and #{length(tools)} tools, #{length(failures)} failed"

    if failures == [], do: Mix.shell().info(summary), else: Mix.raise(summary)
  end

  defp skill_failure(%{"id" => id}) do
    case Skills.carried(id) do
      {:ok, entry, bytes} -> failure("skill #{id}", Verifier.skill_load(entry, bytes))
      {:error, message} -> ["skill #{id}: #{message}"]
    end
  end

  defp tool_failure(tool), do: failure("tool #{tool.name}", Verifier.tool_load(tool))

  defp failure(subject, %{verdict: :failed, reason: reason}), do: ["#{subject}: #{reason}"]
  defp failure(_subject, _verdict), do: []
end
