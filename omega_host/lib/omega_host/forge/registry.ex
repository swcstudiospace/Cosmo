defmodule OmegaHost.Forge.Registry do
  @moduledoc """
  The forge registry's read + invocation side (design §5.1): where
  a forged artefact's pipeline state is consulted, and how a
  **promoted** tool is invoked on the production path.

  State discipline (§5.4 — a forged artefact inherits the §7.4
  category of its effect, and being self-written lowers no bar):

    * `shadow` — discoverable in the registry, invocable ONLY
      through the forge's trial path (`OmegaHost.Forge.trial_invoke/3`);
      the production path refuses it, and the refusal is telemetry;
    * `promoted` — invocable through the production path
      (`OmegaHost.KeptTools.run/2` falls through to here);
    * `archived` — retired through the gated retire stage; never
      invocable, never deleted.

  Promoted modules live in the forge area (`promoted/<name>/`) —
  files the promote stage copied out of staging after the gate
  passed — and are loaded into the host VM on first invocation
  (re-loaded when their bytes change). The loader is deliberately
  small: compile every top-level `*.ex` file in the artefact's
  directory (the same file set `priv/forge/runner.exs` loads in
  the subprocess), find the module whose `__forge__/0` names the
  tool, call its `run/1`.
  """

  alias OmegaHost.Forge.Store

  @doc """
  The production-path state of a tool name: `:promoted`,
  `:shadow`, `:archived`, or `:none` (not a forged artefact, or
  the ledger is unreachable — the caller treats `:none` as "not
  ours" and falls back to its own refusal).
  """
  def production_state(tool) do
    if OmegaHost.Continuum.Ledger.enabled?() do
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
  (`OmegaHost.KeptTools`) has already established the registry
  state; this loads the module and runs it, containing raises and
  timeouts the way any tool invocation is contained.
  """
  def invoke(tool, args) do
    dir = Path.join(OmegaHost.Forge.promoted_root(), tool)
    file = Path.join(dir, tool <> ".ex")

    _ = file

    with {:ok, row} <- Store.registry_for(tool),
         :ok <- check_promoted_bytes(dir, row) do
      OmegaHost.Forge.Verifier.invoke_candidate(dir, tool, args)
    else
      {:error, _} = error -> error
    end
  end

  # The promoted bytes must hash (candidate_ref over the promoted
  # dir, which promotion fills with the full staged set) to the
  # registry row's content_sha256 — a substituted/extra .ex then
  # refuses instead of executing in the host VM. Fail closed on a
  # missing hash, a non-promoted row, or a planted .git.
  defp check_promoted_bytes(dir, row) do
    expected = row["content_sha256"]

    cond do
      row["state"] != "promoted" ->
        {:error, "forged tool #{row["artefact_id"]}: registry state is #{inspect(row["state"])}, not promoted"}

      not (is_binary(expected) and expected != "") ->
        {:error, "forged tool #{row["artefact_id"]}: no content_sha256 on registry row — refusing to load"}

      File.dir?(Path.join(dir, ".git")) ->
        {:error, "forged tool #{row["artefact_id"]}: promoted dir carries a .git — refusing to load"}

      promoted_ref(dir) != expected ->
        {:error, "forged tool #{row["artefact_id"]}: promoted bytes do not match registry content_sha256 — refusing to load"}

      true ->
        :ok
    end
  end

  defp promoted_ref(dir) do
    if File.dir?(dir) do
      dir
      |> Path.join("**/*")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
      |> Enum.reject(&String.contains?(&1, "/.git/"))
      |> Enum.sort()
      |> Enum.reduce(:crypto.hash_init(:sha256), fn file, acc ->
        :crypto.hash_update(acc, Path.relative_to(file, dir) <> "\0" <> File.read!(file))
      end)
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)
    else
      nil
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
    files =
      file
      |> Path.dirname()
      |> Path.join("*.ex")
      |> Path.wildcard()
      |> Enum.sort()

    if File.regular?(file) and files != [] do
      hash =
        Enum.reduce(files, :crypto.hash_init(:sha256), fn f, acc ->
          :crypto.hash_update(acc, Path.basename(f) <> "\0" <> File.read!(f))
        end)
        |> :crypto.hash_final()
        |> Base.encode16(case: :lower)

      key = {:forge_loaded, file}

      if :persistent_term.get(key, nil) == hash do
        case :persistent_term.get({:forge_module, file}, nil) do
          nil -> compile(files, artefact_id, hash, file)
          mod -> {:ok, mod}
        end
      else
        compile(files, artefact_id, hash, file)
      end
    else
      {:error, "forged artefact file not found: #{file}"}
    end
  end

  defp compile(_files, _artefact_id, _hash, _file) do
    {:error, "refusing to compile candidate code in the host VM — promotion/invoke runs in the sandbox subprocess (F-35)"}
  end

  defp compile_unused(files, artefact_id, hash, file) do
    compiled = Enum.flat_map(files, &Code.compile_string(File.read!(hd(files))))
    mods = Enum.map(compiled, fn {mod, _} -> mod end)

    mod =
      Enum.find(mods, fn m ->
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

  @doc "Invoke a loaded candidate module's run/1 under a timeout, containing raises/exits. Unlinked monitored spawn: a raising candidate cannot kill the caller via an exit signal."
  def run_contained(mod, args, timeout_ms \\ 30_000) do
    parent = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        result =
          try do
            apply(mod, :run, [args])
          rescue
            e -> {:error, "forged tool raised: #{Exception.message(e)}"}
          catch
            kind, reason -> {:error, "forged tool exited: #{kind} #{inspect(reason)}"}
          end

        send(parent, {ref, result})
      end)

    receive do
      {^ref, {:ok, result}} when is_map(result) ->
        Process.demonitor(mon, [:flush])
        {:ok, result}

      {^ref, {:error, reason}} ->
        Process.demonitor(mon, [:flush])
        {:error, reason}

      {^ref, other} ->
        Process.demonitor(mon, [:flush])
        {:error, "forged tool returned a non-contract shape: #{inspect(other)}"}

      {:DOWN, ^mon, _, _, reason} ->
        {:error, "forged tool exited: #{inspect(reason)}"}
    after
      timeout_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^mon, _, _, _} -> :ok
        after
          1_000 -> :ok
        end

        {:error, "forged tool timed out after #{timeout_ms} ms"}
    end
  end

  defp sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
