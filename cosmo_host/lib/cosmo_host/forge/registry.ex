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
  hashes to the registry's `content_sha256`; the bytes compiled are
  the bytes hashed. The loader is deliberately small: compile the one
  file, find the module whose `__forge__/0` names the tool, call its
  `run/1`.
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

    with {:ok, source} <- promoted_source(tool, dir),
         {:ok, mod} <- load_module(file, source, tool),
         true <- function_exported?(mod, :run, 1) do
      run_contained(mod, args)
    else
      false -> {:error, "forged tool #{tool}: promoted module does not export run/1"}
      {:error, _} = error -> error
    end
  end

  # The tool's module source, from the same read that was checked against
  # the registered hash.
  defp promoted_source(tool, dir) do
    case Store.registry_for(tool) do
      {:ok, %{"content_sha256" => sha, "graph_id" => graph_id}} when is_binary(sha) ->
        verified_source(tool, dir, graph_id, sha)

      {:error, reason} ->
        {:error, "forged tool #{tool}: registry unreadable: #{inspect(reason)}"}

      _ ->
        {:error, "forged tool #{tool}: no registered content_sha256; not loaded"}
    end
  end

  defp verified_source(tool, dir, graph_id, sha) do
    with {:ok, entries} <- Verifier.read_tree(dir),
         {_, source} <- List.keyfind(entries, tool <> ".ex", 0),
         true <- registered?(entries, sha) or module_only?(entries, graph_id, sha) do
      {:ok, source}
    else
      nil ->
        {:error, "forged tool #{tool}: no promoted module file; not loaded"}

      _ ->
        {:error,
         "forged tool #{tool}: promoted files do not match the registered content_sha256; not loaded"}
    end
  end

  # Tools promoted before hashes framed lengths keep their registered one. That
  # form reads only one way when no file holds a NUL and each ends in a newline,
  # so it is trusted for nothing else.
  defp registered?(entries, sha),
    do:
      Verifier.content_ref(entries) == sha or
        (Enum.all?(entries, &one_reading?/1) and Verifier.unframed_ref(entries) == sha)

  defp one_reading?({rel, content}),
    do:
      not String.contains?(rel, "\n") and String.ends_with?(content, "\n") and
        not String.contains?(content, <<0>>)

  # Earlier promotions installed the module file alone, while the registered
  # hash covers the whole staged tree: that file must be the one in that tree.
  defp module_only?([{file, _} = module], graph_id, sha) do
    case Verifier.read_tree(CosmoHost.Forge.staging_dir(graph_id)) do
      {:ok, staged} -> registered?(staged, sha) and List.keyfind(staged, file, 0) == module
      {:error, _} -> false
    end
  end

  defp module_only?(_entries, _graph_id, _sha), do: false

  @doc """
  Load (or re-load, when the bytes changed) the module of `source`,
  compiled as `file`. Returns the module whose `__forge__/0` names
  `artefact_id`, and refuses a source declaring none. Production path
  only: shadow trials run in the jail (`CosmoHost.Forge.Trial`).
  """
  def load_module(file, source, artefact_id) do
    hash = sha256(source)

    with :miss <- cached(file, hash) do
      # The compiler refuses a module another process is still defining, so
      # loads of one file take turns.
      :global.trans(
        {{__MODULE__, file}, self()},
        fn ->
          with :miss <- cached(file, hash), do: compile(file, source, artefact_id, hash)
        end,
        [node()]
      )
    end
  end

  # Another file may declare the same module name and replace its code, so
  # a cached module is reused only while the VM still runs this file's build.
  defp cached(file, hash) do
    with {^hash, mod, md5} <- :persistent_term.get({:forge_loaded, file}, nil),
         ^md5 <- mod.module_info(:md5) do
      {:ok, mod}
    else
      _ -> :miss
    end
  end

  defp compile(file, source, artefact_id, hash) do
    compiled = Code.compile_string(source, file)

    mod =
      Enum.find_value(compiled, fn {m, _} ->
        if function_exported?(m, :__forge__, 0) and m.__forge__()["name"] == artefact_id, do: m
      end)

    if mod do
      :persistent_term.put({:forge_loaded, file}, {hash, mod, mod.module_info(:md5)})
      {:ok, mod}
    else
      {:error, "no module declares the forged tool #{artefact_id}"}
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
