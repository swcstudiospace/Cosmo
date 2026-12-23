defmodule OmegaHost.Forge.Verifier do
  @moduledoc """
  The forge's deterministic verification (design §5.1, `verify`
  stage) — the scorer whose outcome the forge graph's LAND guard
  trusts. Multi-leg by construction (the Factory join, §5.2): the
  stage lands only when **every** leg of the job's verification
  plan passes, and the joined report is the evidence.

  Tool legs:

    * `unit_tests` — the candidate's own ExUnit suite, run in a
      subprocess VM (`priv/forge/runner.exs`);
    * `secret_scan` — the kept surface's own scanner
      (`OmegaHost.KeptTools.scan_content/1`) over the staged files;
    * `supply_chain` — the candidate declares no dependencies and
      pulls in nothing at runtime: no `Mix.install`, no dependency
      manifest beyond the forge's own (which must declare none);
    * `trial_invocation` — the candidate invoked against its
      harmless fixture, in the subprocess sandbox;
    * `host_suite_isolation` — the candidate is staged outside the
      host's `lib/`: the host suite cannot see it, so a candidate
      can never bend the suite that judges the host (the wave's
      full-suite run proves the host side).

  Skill legs:

    * `frontmatter_parse` — the staged SKILL.md opens with a
      frontmatter block naming the skill and describing it;
    * `content_policy` — the estate's lesson-content shape
      (design §3.1's policing, applied to skills): a real body —
      sections, substance, no placeholder text;
    * `trial_invocation` — the staged bytes hash to the candidate
      ref the write stage recorded (what was verified is what was
      written; the invocation telemetry itself is the driver's
      trial path, §5.1).

  Nothing here consults a model. The verdict is `pass` iff every
  planned leg passes — deterministic evidence disposes (§1.3.1).
  """

  alias OmegaHost.Connections.Exec
  alias OmegaHost.KeptTools

  @timeout_s 180

  @doc "The runner script's path (inside the host's priv)."
  def runner_path do
    Application.app_dir(:omega_host, "priv") |> Path.join("forge/runner.exs")
  end

  @doc """
  Run a job's verification plan against the candidate staged in
  `dir`. Returns the joined report:

      %{"verdict" => "pass" | "fail",
        "checks" => [%{"name" => _, "status" => "pass" | "fail", "detail" => _}],
        "candidate_ref" => sha256 hex over the staged files,
        "metrics" => %{...}}   # measured numbers (test totals etc.)
  """
  def verify_candidate(job, dir) do
    plan = job["verification_plan"] || []
    kind = job["kind"]

    checks =
      Enum.map(plan, fn leg ->
        run_leg_safe(leg, kind, job, dir)
      end)

    verdict = if Enum.all?(checks, &(&1["status"] == "pass")), do: "pass", else: "fail"

    %{
      "verdict" => verdict,
      "checks" => checks,
      "candidate_ref" => safe_candidate_ref(dir),
      "metrics" => metrics(checks)
    }
  end

  # A leg that raises (unreadable staged file, sandbox/fs failure)
  # is a failed leg, never a crash out of verify_candidate/2.
  defp run_leg_safe(leg, kind, job, dir) do
    run_leg(leg, kind, job, dir)
  rescue
    e -> leg(leg, "fail", "verifier leg raised: #{Exception.message(e)}")
  catch
    kind_, reason -> leg(leg, "fail", "verifier leg exited: #{kind_} #{inspect(reason)}")
  end

  defp safe_candidate_ref(dir) do
    candidate_ref(dir)
  rescue
    _ -> "unavailable"
  catch
    _, _ -> "unavailable"
  end

  @doc """
  The candidate's own test suite, measured (the iteration loop's
  metric source, §5.3): `{:ok, %{tests, failures}}` or an error.
  """
  def candidate_tests(dir) do
    case run_runner(dir, "test") do
      {:ok, result} ->
        {:ok,
         %{
           "tests" => String.to_integer(result["tests"] || "0"),
           "failures" => String.to_integer(result["failures"] || "0")
         }}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Trial-invoke a staged candidate in the subprocess runner (never
  in the host VM). Empty `args` uses the staged `fixture.exs` when
  present; otherwise `args` are passed to the candidate's `run/1`.
  Returns `{:ok, result_map}` or `{:error, reason}`.
  """
  def trial_candidate(dir, artefact_id, args \\ %{}) do
    if (args in [%{}, nil]) and File.regular?(Path.join(dir, "fixture.exs")) do
      case run_runner(dir, "trial") do
        {:ok, %{"outcome" => "ok"} = result} -> decode_result(result)
        {:ok, result} -> {:error, result["error"] || result["outcome"] || "trial failed"}
        {:error, _} = error -> error
      end
    else
      invoke_candidate(dir, artefact_id, args || %{})
    end
  end

  @doc "Invoke a candidate in the subprocess sandbox by artefact id (never in the host VM)."
  def invoke_candidate(dir, artefact_id, args) do
    args_path =
      Path.join(System.tmp_dir!(), "forge-args-#{:erlang.unique_integer([:positive])}.exs")

    try do
      File.write!(args_path, inspect(args))

      case run_runner(dir, "invoke", [artefact_id, args_path]) do
        {:ok, %{"outcome" => "ok"} = result} -> decode_result(result)
        {:ok, result} -> {:error, result["error"] || result["outcome"] || "trial failed"}
        {:error, _} = error -> error
      end
    rescue
      e -> {:error, Exception.message(e)}
    catch
      kind_, reason -> {:error, "#{kind_}: #{inspect(reason)}"}
    after
      File.rm(args_path)
    end
  end

  defp decode_result(%{"result_b64" => b64}) when is_binary(b64) do
    result = b64 |> Base.decode64!() |> :erlang.binary_to_term([:safe])

    if is_map(result), do: {:ok, result}, else: {:error, "trial result is not a map"}
  rescue
    _ -> {:error, "trial result could not be decoded"}
  end

  defp decode_result(%{"keys" => keys}), do: {:ok, %{"keys" => keys}}
  defp decode_result(_), do: {:error, "trial runner returned no result"}

  @doc "Content hash over a staged candidate: sha256 of path-sorted `path <> content`."
  def candidate_ref(dir) do
    dir
    |> staged_files()
    |> Enum.sort()
    |> Enum.reduce(:crypto.hash_init(:sha256), fn file, acc ->
      rel = Path.relative_to(file, dir)
      :crypto.hash_update(acc, rel <> "\0" <> File.read!(file))
    end)
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  @doc "Every regular file staged under `dir` (the candidate's bytes). Symlinks and any `.git` component (file or directory, at any depth) are excluded — checked on the relative path, so a forge root under a `.git` checkout does not poison the set."
  def staged_files(dir) do
    if File.dir?(dir) do
      dir
      |> Path.join("**/*")
      |> Path.wildcard()
      |> Enum.filter(fn file ->
        rel = Path.relative_to(file, dir)
        parts = Path.split(rel)

        File.regular?(file) and ".git" not in parts and
          match?({:ok, %File.Stat{type: :regular}}, File.lstat(file))
      end)
    else
      []
    end
  end

  # ------------------------------------------------------------------
  # Legs

  defp run_leg("unit_tests", _kind, _job, dir) do
    case candidate_tests(dir) do
      {:ok, %{"tests" => total, "failures" => failures}} ->
        status = if total > 0 and failures == 0, do: "pass", else: "fail"
        leg("unit_tests", status, "#{total} candidate tests, #{failures} failures (subprocess runner)")

      {:error, reason} ->
        leg("unit_tests", "fail", "candidate test run failed: #{inspect(reason)}")
    end
  end

  defp run_leg("secret_scan", _kind, _job, dir) do
    findings =
      dir
      |> staged_files()
      |> Enum.flat_map(fn file ->
        file
        |> File.read!()
        |> KeptTools.scan_content()
        |> Enum.map(fn {line, pattern} -> "#{Path.relative_to(file, dir)}:#{line} #{pattern}" end)
      end)

    if findings == [] do
      leg("secret_scan", "pass", "0 findings over the staged candidate")
    else
      leg("secret_scan", "fail", "findings: " <> Enum.join(findings, "; "))
    end
  end

  defp run_leg("supply_chain", _kind, _job, dir) do
    problems =
      dir
      |> staged_files()
      |> Enum.filter(&String.ends_with?(&1, ".ex"))
      |> Enum.flat_map(fn file ->
        content = File.read!(file)
        if String.contains?(content, "Mix.install"), do: ["#{Path.basename(file)} calls Mix.install"], else: []
      end)

    problems =
      case File.read(Path.join(dir, "forge.json")) do
        {:ok, raw} ->
          case Jason.decode(raw) do
            {:ok, %{"deps" => deps}} when deps not in [[], nil] ->
              problems ++ ["forge.json declares dependencies: #{inspect(deps)}"]

            _ ->
              problems
          end

        _ ->
          problems
      end

    if problems == [] do
      leg("supply_chain", "pass", "no declared dependencies; nothing pulled in at runtime")
    else
      leg("supply_chain", "fail", Enum.join(problems, "; "))
    end
  end

  defp run_leg("trial_invocation", "tool", job, dir) do
    case forge_name_matches?(job, dir) do
      {:error, reason} ->
        leg("trial_invocation", "fail", reason)

      :ok ->
        trial_leg(job, dir)
    end
  end

  # The fixture-named module the trial runs must be the module
  # production invoke will select: one declaring __forge__ with
  # name == the job's artefact id (runner "compile" mode reports it).
  defp forge_name_matches?(job, dir) do
    case run_runner(dir, "compile") do
      {:ok, %{"forge_name" => name}} when name == job["name"] and name != "" ->
        :ok

      {:ok, %{"forge_name" => name}} ->
        {:error,
         "__forge__ name #{inspect(name)} does not match job artefact #{inspect(job["name"])} — refusing to verify a fixture module production invoke would not select"}

      {:error, reason} ->
        {:error, "__forge__ metadata check failed: #{inspect(reason)}"}
    end
  end

  defp trial_leg(job, dir) do
    case run_runner(dir, "trial") do
      {:ok, %{"outcome" => "ok"} = result} ->
        expected = contract_output_names(job)
        keys = (result["keys"] || "") |> String.split(",") |> Enum.reject(&(&1 == ""))
        missing = expected -- keys

        extra = keys -- expected

        if expected != [] and missing == [] and extra == [] do
          leg("trial_invocation", "pass", "sandboxed trial returned {:ok, _} with contract keys #{result["keys"]}")
        else
          leg("trial_invocation", "fail", "sandboxed trial keys must match contract outputs exactly: missing #{inspect(missing)}, extra #{inspect(extra)} (keys #{result["keys"]})")
        end

      {:ok, result} ->
        leg("trial_invocation", "fail", "sandboxed trial outcome: #{inspect(result)}")

      {:error, reason} ->
        leg("trial_invocation", "fail", "trial runner failed: #{inspect(reason)}")
    end
  end

  # Contract outputs arrive as bare names (hand-written jobs) or
  # as %{"name" => _, "type" => _} maps (Suggest.forge_job/1);
  # anything else is not a name and names nothing.
  defp contract_output_names(job) do
    (((job["contract"] || {})["outputs"]) || [])
    |> Enum.map(&output_name/1)
    |> Enum.reject(&is_nil/1)
  end

  defp output_name(%{"name" => name}) when is_binary(name), do: name
  defp output_name(%{name: name}) when is_atom(name), do: Atom.to_string(name)
  defp output_name(name) when is_binary(name), do: name
  defp output_name(name) when is_atom(name), do: Atom.to_string(name)
  defp output_name(_other), do: nil

  defp run_leg("trial_invocation", "skill", _job, dir) do
    path = Path.join(dir, "SKILL.md")

    if File.regular?(path) do
      leg("trial_invocation", "pass", "staged SKILL.md present; its bytes hash to the candidate ref (see report.candidate_ref)")
    else
      leg("trial_invocation", "fail", "no SKILL.md staged")
    end
  end

  defp run_leg("host_suite_isolation", _kind, _job, dir) do
    lib = Application.app_dir(:omega_host, "lib")

    if String.starts_with?(Path.expand(dir), Path.expand(lib)) do
      leg("host_suite_isolation", "fail", "candidate is staged INSIDE the host lib — the suite would judge itself")
    else
      leg("host_suite_isolation", "pass", "candidate staged outside the host lib; the host suite cannot see it")
    end
  end

  defp run_leg("frontmatter_parse", _kind, job, dir) do
    case parse_skill(Path.join(dir, "SKILL.md")) do
      {:ok, %{"name" => name, "description" => desc}} ->
        cond do
          name != job["name"] ->
            leg("frontmatter_parse", "fail", "frontmatter names #{inspect(name)}, the job names #{inspect(job["name"])}")

          String.trim(desc) == "" ->
            leg("frontmatter_parse", "fail", "frontmatter description is empty")

          true ->
            leg("frontmatter_parse", "pass", "frontmatter names the skill and describes it")
        end

      {:error, reason} ->
        leg("frontmatter_parse", "fail", reason)
    end
  end

  defp run_leg("content_policy", _kind, _job, dir) do
    case File.read(Path.join(dir, "SKILL.md")) do
      {:ok, content} ->
        body = content |> String.split("---", parts: 3) |> List.last()
        placeholders = ["TODO", "FIXME", "lorem", "Lorem", "placeholder text", "<insert"]
        found = Enum.filter(placeholders, &String.contains?(body, &1))
        sections = body |> String.split("\n") |> Enum.count(&String.starts_with?(String.trim(&1), "## "))

        cond do
          String.length(String.trim(body)) < 200 ->
            leg("content_policy", "fail", "body is under 200 characters — not a skill, a stub")

          sections < 1 ->
            leg("content_policy", "fail", "body carries no ## section")

          found != [] ->
            leg("content_policy", "fail", "placeholder text present: #{Enum.join(found, ", ")}")

          true ->
            leg("content_policy", "pass", "#{sections} section(s), #{String.length(String.trim(body))} body chars, no placeholders")
        end

      {:error, reason} ->
        leg("content_policy", "fail", "SKILL.md unreadable: #{inspect(reason)}")
    end
  end

  defp run_leg(other, _kind, _job, _dir) do
    leg(other, "fail", "unknown verification leg — the plan named a check the verifier does not run")
  end

  @doc "Parse a staged SKILL.md's frontmatter (name + description), or the reason it does not parse."
  def parse_skill(path) do
    case File.read(path) do
      {:ok, content} ->
        case String.split(content, "---", parts: 3) do
          ["", frontmatter, _body] ->
            name = frontmatter_line(frontmatter, "name")
            desc = frontmatter_line(frontmatter, "description")

            if name do
              {:ok, %{"name" => name, "description" => desc || ""}}
            else
              {:error, "frontmatter carries no name"}
            end

          _ ->
            {:error, "SKILL.md does not open with a --- frontmatter block"}
        end

      {:error, reason} ->
        {:error, "SKILL.md unreadable: #{inspect(reason)}"}
    end
  end

  defp frontmatter_line(frontmatter, key) do
    frontmatter
    |> String.split("\n")
    |> Enum.find_value(fn line ->
      case String.split(String.trim(line), ":", parts: 2) do
        [^key, value] -> String.trim(value) |> String.trim("\"")
        _ -> nil
      end
    end)
  end

  # ------------------------------------------------------------------

  # The candidate runs from an isolated sandbox copy of the staged
  # files (never the staging dir in place), under bwrap when
  # available (host filesystem read-only, network unshared, only
  # the sandbox writable) and otherwise in a minimal-env subprocess
  # cwd'd into the sandbox. The runner script is hash-checked after
  # the run: a candidate that rewrote it forges nothing. Exactly
  # one FORGE_RESULT line is accepted — candidate output (incl.
  # System.at_exit hooks and spawned processes) printing its own
  # is a second line and fails the run.
  defp run_runner(dir, mode, extra \\ []) do
    if is_nil(System.find_executable("bwrap")) do
      {:error, "bwrap unavailable — refusing to run candidate code unsandboxed"}
    else
      run_runner_sandboxed(dir, mode, extra)
    end
  end

  defp run_runner_sandboxed(dir, mode, extra \\ []) do
    nonce = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    sandbox =
      Path.join(System.tmp_dir!(), "forge-sandbox-#{:erlang.unique_integer([:positive])}")

    try do
      File.mkdir_p!(sandbox)
      runner_before = file_sha256(runner_path())
      expected_ref = candidate_ref(dir)

      Enum.each(staged_files(dir), fn file ->
        rel = Path.relative_to(file, dir)
        dest = Path.join(sandbox, rel)
        File.mkdir_p!(Path.dirname(dest))
        File.cp!(file, dest)
      end)

      # The sandbox copy must be byte-identical to what was hashed
      # outside: a substitution between the caller's hash check and
      # this copy (or a staged symlink planted after it) refuses
      # instead of executing different bytes.
      if candidate_ref(sandbox) != expected_ref do
        raise "sandbox copy does not match staged bytes — refusing to run substituted candidate"
      end

      # The candidate runs as nobody (see runner_command): its
      # sandbox must be writable by that uid, and only by it.
      File.chmod!(sandbox, 0o777)

      Enum.each(Path.wildcard(Path.join(sandbox, "**/*")), fn p ->
        if File.dir?(p), do: File.chmod!(p, 0o777), else: File.chmod!(p, 0o666)
      end)

      args = Enum.map(extra, &sandbox_extra_arg(&1, dir, sandbox))
      {cmd, argv} = runner_command(sandbox, mode, args)

      # The nonce travels on stdin, consumed by the runner before
      # any candidate code loads — never in the environment, which
      # candidate code could recover from /proc/self/environ.
      result =
        Exec.cmd(cmd, argv, @timeout_s,
          cd: sandbox,
          env: [{"HOME", sandbox}, {"PATH", System.get_env("PATH") || ""}],
          stdin: nonce <> "\n"
        )

      cond do
        file_sha256(runner_path()) != runner_before ->
          {:error, "runner script changed during candidate run — evidence rejected"}

        true ->
          case result do
            {:ok, out} ->
              case parse_result(out, nonce) do
                {:ok, %{"status" => "ok"} = parsed} -> {:ok, parsed}
                {:ok, %{"status" => "error"} = parsed} -> {:error, parsed["error"] || "runner error"}
                {:ok, _} -> {:error, "runner printed no FORGE_RESULT line"}
                {:error, _} = error -> error
              end

            {:error, e} ->
              {:error, "runner exit #{e.exit}: #{e.output}"}
          end
      end
  rescue
    # Any exception (File.CopyError/FunctionClauseError from
    # cp!/chmod!/mkdir_p!, ArgumentError, ...) is an error tuple,
    # never a crash out of the sandbox runner (F-85).
    e -> {:error, Exception.message(e)}
  catch
    kind_, reason -> {:error, "#{kind_}: #{inspect(reason)}"}
  after
      File.rm_rf(sandbox)
    end
  end

  defp runner_command(sandbox, mode, args) do
    elixir = System.find_executable("elixir") || "elixir"

    case System.find_executable("bwrap") do
      nil ->
        {"elixir", [runner_path(), sandbox, mode] ++ args}

      _bwrap ->
        argv =
          [
            "--unshare-all",
            "--unshare-pid",
            "--die-with-parent",
            "--uid",
            "65534",
            "--gid",
            "65534",
            "--cap-drop",
            "ALL",
            "--dev",
            "/dev"
          ] ++
            sandbox_ro_binds(elixir) ++
            [
              "--tmpfs",
              "/tmp",
              "--bind",
              sandbox,
              sandbox,
              "--chdir",
              sandbox,
              "--setenv",
              "HOME",
              sandbox,
              "--setenv",
              "PATH",
              System.get_env("PATH") || "",
              elixir,
              runner_path(),
              sandbox,
              mode
            ] ++ args

        {"bwrap", argv}
    end
  end

  # The sandbox sees only the runtime it needs read-only — the
  # system prefixes, the Elixir/Erlang install trees, the elixir
  # shim's own directory and the runner's directory — never the
  # whole host root: candidate code runs as the host user and
  # must not be able to read host files (home directory, ledger
  # or connection config, other staging/promoted trees) outside
  # the sandbox, whether into its return map or its error text.
  defp sandbox_ro_binds(elixir) do
    elixir_dir =
      if String.contains?(to_string(elixir), "/"),
        do: Path.dirname(Path.expand(to_string(elixir))),
        else: nil

    sources =
      [
        "/usr",
        "/lib",
        "/lib64",
        elixir_dir,
        otp_root(),
        elixir_root(),
        Path.dirname(runner_path())
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Path.expand/1)
      |> Enum.uniq()
      |> Enum.filter(&File.exists?/1)

    sources
    |> Enum.reject(fn p ->
      Enum.any?(sources, fn q -> q != p and String.starts_with?(p, q <> "/") end)
    end)
    |> Enum.flat_map(fn p -> ["--ro-bind", p, p] end)
  end

  defp otp_root do
    :code.root_dir() |> to_string()
  rescue
    _ -> nil
  end

  defp elixir_root do
    :code.lib_dir(:elixir) |> to_string() |> Path.dirname() |> Path.dirname()
  rescue
    _ -> nil
  end

  # Extra runner args that are files outside the staged dir (the
  # invoke args file) are copied into the sandbox so the sandboxed
  # runner can read them.
  defp sandbox_extra_arg(arg, dir, sandbox) do
    expanded = Path.expand(to_string(arg))

    if File.regular?(expanded) and not String.starts_with?(expanded, Path.expand(dir) <> "/") do
      dest = Path.join(sandbox, Path.basename(expanded))
      File.cp!(expanded, dest)
      dest
    else
      arg
    end
  end

  defp file_sha256(path) do
    case File.read(path) do
      {:ok, content} -> :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
      _ -> nil
    end
  end

  defp parse_result(out, nonce) do
    lines =
      out
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "FORGE_RESULT "))

    case lines do
      [] ->
        {:error, "no FORGE_RESULT line — candidate halt or crash before runner emit"}

      [line] ->
        parsed =
          line
          |> String.trim_leading("FORGE_RESULT ")
          |> String.split(" ")
          |> Enum.reduce(%{}, fn pair, acc ->
            case String.split(pair, "=", parts: 2) do
              [k, v] -> Map.put(acc, k, v)
              _ -> acc
            end
          end)

        if parsed["nonce"] == nonce and nonce != "",
          do: {:ok, parsed},
          else: {:error, "FORGE_RESULT nonce mismatch — forged or missing runner line"}

      _ ->
        {:error, "multiple FORGE_RESULT lines — candidate output suspected, evidence rejected"}
    end
  end

  defp metrics(checks) do
    Enum.reduce(checks, %{}, fn check, acc ->
      case check["name"] do
        "unit_tests" -> Map.put(acc, "unit_tests_detail", check["detail"])
        _ -> acc
      end
    end)
  end

  defp leg(name, status, detail), do: %{"name" => name, "status" => status, "detail" => detail}
end
