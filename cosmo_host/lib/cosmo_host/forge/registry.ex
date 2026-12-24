defmodule CosmoHost.Forge.Registry do
  @moduledoc """
  The forge registry's read + invocation side (design §5.1): where
  a forged artefact's pipeline state is consulted, and how a
  **promoted** tool is invoked on the production path.

  State discipline (§5.4 — a forged artefact inherits the §7.4
  category of its effect, and being self-written lowers no bar):

    * `shadow` — discoverable in the registry, invocable ONLY
      through the forge's trial path (`CosmoHost.Forge.trial_invoke/3`);
      the production path refuses it, and the refusal is telemetry;
    * `promoted` — invocable through the production path
      (`CosmoHost.KeptTools.run/2` falls through to here);
    * `archived` — retired through the gated retire stage; never
      invocable, never deleted.

  Promoted modules live in the forge area (`promoted/<name>/`) —
  files the promote stage copied out of staging after the gate
  passed — and are loaded into the host VM on first invocation
  (re-loaded when their bytes change), only while that directory
  hashes to the registry's `content_sha256`. The loader is deliberately
  small: compile the one file, find the module whose `__forge__/0`
  names the tool, call its `run/1`.
  """

  alias CosmoHost.Forge.{Store, Verifier}

  @doc """
  The production-path state of a tool name: `:promoted`,
  `:shadow`, `:archived`, or `:none` (not a forged artefact, or
  the ledger is unreachable — the caller treats `:none` as "not
  ours" and falls back to its own refusal).
  """
  def production_state(tool) do
    if CosmoHost.Continuum.Ledger.enabled?() do
      case Store.registry_for(tool) do
        {:ok, %{"state" => "promoted"}} -> :promoted
        {:ok, %{"state" => "shadow"}} -> :shadow
        {:ok, %{"state" => "archived"}} -> :archived
        _ -> :none
      end
    else
      :none
    end
  rescue
    _ -> :none
  end

  @doc """
  Invoke a promoted forged tool on the production path. The caller
  (`CosmoHost.KeptTools`) has already established the registry
  state; this loads the module and runs it, containing raises and
  timeouts the way any tool invocation is contained.
  """
  def invoke(tool, args) do
    dir = Path.join(CosmoHost.Forge.promoted_root(), tool)
    file = Path.join(dir, tool <> ".ex")

    with :ok <- check_promoted(tool, dir),
         {:ok, mod} <- load_module(file, tool),
         true <- function_exported?(mod, :run, 1) do
      run_contained(mod, args)
    else
      false -> {:error, "forged tool #{tool}: promoted module does not export run/1"}
      {:error, _} = error -> error
    end
  end

  defp check_promoted(tool, dir) do
    case Store.registry_for(tool) do
      {:ok, %{"content_sha256" => sha}} when is_binary(sha) ->
        if Verifier.candidate_ref(dir) == sha do
          :ok
        else
          {:error,
           "forged tool #{tool}: promoted files do not match the registered content_sha256; not loaded"}
        end

      {:error, reason} ->
        {:error, "forged tool #{tool}: registry unreadable: #{inspect(reason)}"}

      _ ->
        {:error, "forged tool #{tool}: no registered content_sha256; not loaded"}
    end
  end

  @doc """
  Load (or re-load, when the bytes changed) the candidate module
  staged for `artefact_id` in `dir`. Returns the module whose
  `__forge__/0` names the artefact, or the first module compiled.
  Used by the production path (promoted area) and the forge's
  trial path (staging area).
  """
  def load_module(file, artefact_id) do
    if File.regular?(file) do
      hash = file |> File.read!() |> sha256()
      key = {:forge_loaded, file}

      if :persistent_term.get(key, nil) == hash do
        case :persistent_term.get({:forge_module, file}, nil) do
          nil -> compile(file, artefact_id, hash)
          mod -> {:ok, mod}
        end
      else
        compile(file, artefact_id, hash)
      end
    else
      {:error, "forged artefact file not found: #{file}"}
    end
  end

  defp compile(file, artefact_id, hash) do
    compiled = Code.compile_file(file)
    mods = Enum.map(compiled, fn {mod, _} -> mod end)

    mod =
      Enum.find(mods, List.first(mods), fn m ->
        function_exported?(m, :__forge__, 0) and m.__forge__()["name"] == artefact_id
      end)

    if mod do
      :persistent_term.put({:forge_loaded, file}, hash)
      :persistent_term.put({:forge_module, file}, mod)
      {:ok, mod}
    else
      {:error, "no module compiled from #{file}"}
    end
  rescue
    e -> {:error, "candidate failed to compile: #{Exception.message(e)}"}
  end

  @doc "Invoke a loaded candidate module's run/1 under a timeout, containing raises/exits."
  def run_contained(mod, args, timeout_ms \\ 30_000) do
    # Unlinked: a crashing tool is an `{:exit, _}` here, not the caller's death.
    task =
      Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
        apply(mod, :run, [args])
      end)

    case Task.yield(task, timeout_ms) do
      {:ok, {:ok, result}} when is_map(result) ->
        {:ok, result}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:ok, other} ->
        {:error, "forged tool returned a non-contract shape: #{inspect(other)}"}

      {:exit, reason} ->
        {:error, "forged tool exited: #{inspect(reason)}"}

      nil ->
        Task.shutdown(task, :brutal_kill)
        {:error, "forged tool timed out after #{timeout_ms} ms"}
    end
  end

  defp sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
