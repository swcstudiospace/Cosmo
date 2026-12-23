# The forge's candidate runner (Learning Continuum Wave 4) —
# executed as a subprocess:
#
#   elixir runner.exs <candidate_dir> <compile|test|trial>
#
# A candidate under verification runs in its OWN VM, under the
# caller's timeout: a crashing or hanging candidate cannot take the
# host down with it (the trial-invocation sandbox, design §5.1).
# Stdlib only — no Mix project, no Jason; results are printed as
# flat `FORGE_RESULT key=value` lines for the caller to parse, and
# the fixture is an Elixir data file (`fixture.exs`), not JSON.
#
# Candidate contract: the candidate directory holds one or more
# `.ex` module files; a tool module defines `__forge__/0` (metadata:
# name/kind/category/version) and `run/1` (args map ->
# {:ok, map} | {:error, term}); its tests are `*_test.exs` ExUnit
# files; its trial fixture is `fixture.exs`, a map with "module"
# (the module name as a string), "args" and optional "expect_keys"
# (keys the trial result must carry).

[dir, mode | rest] = System.argv()

emitted = :atomics.new(1, [])

# The result nonce arrives on stdin (one line, consumed here,
# before any candidate code is compiled or run in this VM) —
# never via the environment: /proc/self/environ exposes the
# initial environment stack area even after unsetenv, so a
# candidate could recover an env nonce and forge a result line.
nonce = (IO.read_line(:stdio) || "") |> String.trim()
System.delete_env("FORGE_RESULT_NONCE")

emit = fn kv ->
  if :atomics.get(emitted, 1) == 1, do: raise("FORGE_RESULT already emitted")
  :atomics.put(emitted, 1, 1)
  kv = Map.put(kv, "nonce", nonce)
  line = Enum.map_join(kv, " ", fn {k, v} -> "#{k}=#{v}" end)
  IO.puts("FORGE_RESULT " <> line)
end

clean = fn text -> text |> to_string() |> String.replace(~r/\s+/, "_") end

load_modules = fn ->
  dir
  |> Path.join("*.ex")
  |> Path.wildcard()
  |> Enum.sort()
  |> Enum.flat_map(fn file ->
    file |> Code.compile_file() |> Enum.map(fn {mod, _} -> mod end)
  end)
end

case mode do
  "compile" ->
    try do
      mods = load_modules.()

      meta =
        Enum.find_value(mods, %{}, fn mod ->
          if function_exported?(mod, :__forge__, 0), do: mod.__forge__()
        end)

      emit.(%{
        "status" => "ok",
        "modules" => mods |> Enum.map(&inspect/1) |> Enum.join(","),
        "forge_name" => meta["name"] || "",
        "forge_kind" => meta["kind"] || "",
        "forge_category" => meta["category"] || "",
        "forge_version" => meta["version"] || ""
      })
    rescue
      e -> emit.(%{"status" => "error", "error" => clean.(Exception.message(e))})
    end

  "test" ->
    try do
      _mods = load_modules.()
      ExUnit.start(auto_run: false, seed: 0)

      dir
      |> Path.join("*_test.exs")
      |> Path.wildcard()
      |> Enum.sort()
      |> Enum.each(&Code.require_file/1)

      stats = ExUnit.run()
      emit.(%{"status" => "ok", "tests" => stats.total, "failures" => stats.failures})
    rescue
      e -> emit.(%{"status" => "error", "error" => clean.(Exception.message(e))})
    end

  "invoke" ->
    try do
      mods = load_modules.()
      [artefact_id, args_path] = rest
      {invoke_args, _} = Code.eval_file(args_path)

      mod =
        Enum.find(mods, fn m ->
          function_exported?(m, :__forge__, 0) and m.__forge__()["name"] == artefact_id
        end) ||
          raise("no compiled module declares __forge__ name #{inspect(artefact_id)} — refusing to invoke a fallback module")

      case apply(mod, :run, [invoke_args]) do
        {:ok, out} when is_map(out) ->
          emit.(%{
            "status" => "ok",
            "outcome" => "ok",
            "result_b64" => Base.encode64(:erlang.term_to_binary(out)),
            "keys" => out |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.join(",")
          })

        {:error, reason} ->
          emit.(%{"status" => "ok", "outcome" => "error", "error" => clean.(inspect(reason))})

        other ->
          emit.(%{"status" => "ok", "outcome" => "bad_shape", "got" => clean.(inspect(other))})
      end
    rescue
      e -> emit.(%{"status" => "error", "error" => clean.(Exception.message(e))})
    end

  "trial" ->
    try do
      _mods = load_modules.()
      {fixture, _binding} = Code.eval_file(Path.join(dir, "fixture.exs"))
      mod = Module.concat([fixture["module"]])

      case apply(mod, :run, [fixture["args"] || %{}]) do
        {:ok, out} when is_map(out) ->
          missing = Enum.filter(fixture["expect_keys"] || [], &(not Map.has_key?(out, &1)))

          if missing == [] do
            emit.(%{
              "status" => "ok",
              "outcome" => "ok",
              "result_b64" => Base.encode64(:erlang.term_to_binary(out)),
              "keys" => out |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.join(",")
            })
          else
            emit.(%{"status" => "ok", "outcome" => "missing_keys", "missing" => Enum.join(missing, ",")})
          end

        {:error, reason} ->
          emit.(%{"status" => "ok", "outcome" => "error", "error" => clean.(inspect(reason))})

        other ->
          emit.(%{"status" => "ok", "outcome" => "bad_shape", "got" => clean.(inspect(other))})
      end
    rescue
      e -> emit.(%{"status" => "error", "error" => clean.(Exception.message(e))})
    end
end
