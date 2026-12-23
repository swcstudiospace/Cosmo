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
  passed. Candidate code is **never compiled or loaded into the
  host VM**: production invocation (`invoke/2`) hash-checks the
  promoted bytes against the registry row and runs them in the
  verifier's sandbox subprocess (`priv/forge/runner.exs`), which
  is the loader for both the production and trial paths.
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
    args = if is_map(args), do: args, else: %{}

    with {:ok, row} <- Store.registry_for(tool),
         :ok <- check_promoted_bytes(dir, row) do
      OmegaHost.Forge.Verifier.invoke_candidate(dir, tool, args)
    else
      {:error, _} = error -> error
      :none -> {:error, "forged tool #{tool} is not registered"}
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

      File.exists?(Path.join(dir, ".git")) ->
        {:error, "forged tool #{row["artefact_id"]}: promoted dir carries a .git (file or directory) — refusing to load"}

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
      |> Enum.filter(fn file ->
        ".git" not in Path.split(Path.relative_to(file, dir)) and
          match?({:ok, %File.Stat{type: :regular}}, File.lstat(file))
      end)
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
  Host-VM loading of candidate code is refused by design (F-35):
  compiling a forged artefact in the host VM would execute
  untrusted code with host authority. This function is retained
  only as the explicit refusal surface for callers holding the
  old contract — it always returns `{:error, _}` naming the
  supported path instead of a module. Invoke promoted artefacts
  via `invoke/2` and staged candidates via
  `OmegaHost.Forge.Verifier.invoke_candidate/3` /
  `trial_candidate/3`, both of which run in the sandbox
  subprocess. (The production and trial paths never called this;
  they always went through the sandbox.)
  """
  def load_module(_file, _artefact_id) do
    {:error,
     "refusing to compile/load candidate code in the host VM — use Registry.invoke/2 (promoted) or Verifier.invoke_candidate/3 (staged), which run in the sandbox subprocess (F-35, F-87)"}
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
