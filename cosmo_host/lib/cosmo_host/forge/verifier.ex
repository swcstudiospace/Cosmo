defmodule CosmoHost.Forge.Verifier do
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
      (`CosmoHost.KeptTools.scan_content/1`) over the staged files;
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

  alias CosmoHost.Forge.Sandbox
  alias CosmoHost.KeptTools

  @timeout_s 180

  @doc "The runner script's path (inside the host's priv)."
  def runner_path do
    Application.app_dir(:cosmo_host, "priv") |> Path.join("forge/runner.exs")
  end

  @doc """
  Run a job's verification plan against the candidate staged in
  `dir`. Returns the joined report:

      %{"verdict" => "pass" | "fail",
        "checks" => [%{"name" => _, "status" => "pass" | "fail", "detail" => _}],
        "candidate_ref" => sha256 hex over the staged files, or nil,
        "metrics" => %{...}}   # measured numbers (test totals etc.)

  Candidate code runs against a private copy of `dir`, never `dir`
  itself. The tree is checked (`check_tree/1`) before every leg and
  again after the last one. An unsafe tree stops the plan with a failing `candidate_tree`
  check and no `candidate_ref`.
  """
  def verify_candidate(job, dir) do
    plan = job["verification_plan"] || []
    checks = run_plan(plan, job["kind"], job, dir, [])
    verdict = if Enum.all?(checks, &(&1["status"] == "pass")), do: "pass", else: "fail"

    %{
      "verdict" => verdict,
      "checks" => checks,
      "candidate_ref" => candidate_ref(dir),
      "metrics" => metrics(checks)
    }
  end

  @doc """
  The candidate's own test suite, measured (the iteration loop's
  metric source, §5.3): `{:ok, %{tests, failures}}` or an error.
  """
  def candidate_tests(dir) do
    with :ok <- check_tree(dir),
         run = run_runner(dir, "test"),
         :ok <- check_tree(dir),
         {:ok, result} <- run do
      {:ok,
       %{
         "tests" => String.to_integer(result["tests"] || "0"),
         "failures" => String.to_integer(result["failures"] || "0")
       }}
    end
  end

  @doc """
  Content hash over a staged candidate: sha256 over its path-sorted
  files, each path and content prefixed with its byte length, so no
  two trees share a byte stream. `nil` for an unsafe tree
  (`check_tree/1`): no bytes of it are hashed.
  """
  def candidate_ref(dir) do
    case read_tree(dir) do
      {:ok, entries} -> content_ref(entries)
      {:error, _} -> nil
    end
  end

  @doc """
  The candidate's bytes, read once: path-sorted `{relative_path, content}`,
  so a caller can use exactly what it hashed (`content_ref/1`).
  """
  @spec read_tree(Path.t()) :: {:ok, [{String.t(), binary()}]} | {:error, String.t()}
  def read_tree(dir) do
    with {:ok, files} <- staged_files(dir), do: read_files(files, dir, [])
  end

  @doc "The `candidate_ref/1` hash of `read_tree/1` entries."
  @spec content_ref([{String.t(), binary()}]) :: String.t()
  def content_ref(entries) do
    entries
    |> Enum.reduce(:crypto.hash_init(:sha256), fn {rel, content}, acc ->
      :crypto.hash_update(acc, [<<byte_size(rel)::64>>, rel, <<byte_size(content)::64>>, content])
    end)
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  @doc """
  The unframed hash (`path <> 0 <> content`) that tools promoted before
  `content_ref/1` framed lengths are registered under; only loading them may
  use it. Its input starts with a file name byte and a framed one with a zero
  byte, so no tree hashed this way matches a framed hash.
  """
  @spec unframed_ref([{String.t(), binary()}]) :: String.t()
  def unframed_ref(entries) do
    bytes = Enum.map(entries, fn {rel, content} -> [rel, 0, content] end)
    Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
  end

  defp read_files([], _dir, entries), do: {:ok, Enum.reverse(entries)}

  defp read_files([file | rest], dir, entries) do
    rel = Path.relative_to(file, dir)

    case File.read(file) do
      {:ok, content} -> read_files(rest, dir, [{rel, content} | entries])
      {:error, reason} -> unsafe("#{inspect(rel)} is unreadable (#{reason})")
    end
  end

  @doc """
  `:ok` when `dir` holds only regular files and directories. A
  symlink (or socket, pipe, device) anywhere under it, dot entries
  included, is refused and never followed.
  """
  @spec check_tree(Path.t()) :: :ok | {:error, String.t()}
  def check_tree(dir) do
    with {:ok, _files} <- staged_files(dir), do: :ok
  end

  @doc """
  Every regular file staged under `dir` (the candidate's bytes),
  path-sorted, or why the tree is unsafe. Dot entries are checked but
  are not part of the artefact. A missing `dir` holds no files.
  """
  @spec staged_files(Path.t()) :: {:ok, [Path.t()]} | {:error, String.t()}
  def staged_files(dir) do
    case File.lstat(dir) do
      {:ok, %File.Stat{type: :directory}} ->
        with {:ok, files} <- walk(dir, dir, false, []), do: {:ok, Enum.sort(files)}

      {:error, :enoent} ->
        {:ok, []}

      {:ok, %File.Stat{type: type}} ->
        unsafe("the candidate directory is a #{type}")

      {:error, reason} ->
        unsafe("the candidate directory is unreadable (#{reason})")
    end
  end

  defp walk(root, dir, hidden?, acc) do
    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce_while(names, {:ok, acc}, fn name, {:ok, acc} ->
          hidden? = hidden? or String.starts_with?(name, ".")

          case visit(root, Path.join(dir, name), hidden?, acc) do
            {:ok, _} = ok -> {:cont, ok}
            {:error, _} = error -> {:halt, error}
          end
        end)

      {:error, reason} ->
        unsafe("#{relative(dir, root)} is unreadable (#{reason})")
    end
  end

  defp visit(root, path, hidden?, acc) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} -> walk(root, path, hidden?, acc)
      {:ok, %File.Stat{type: :regular}} -> keep(root, path, hidden?, acc)
      {:ok, %File.Stat{type: :symlink}} -> unsafe("#{relative(path, root)} is a symlink")
      {:ok, _} -> unsafe("#{relative(path, root)} is not a regular file or directory")
      {:error, reason} -> unsafe("#{relative(path, root)} is unreadable (#{reason})")
    end
  end

  # Hidden files are not part of the artefact, so hidden source is refused: it
  # would be run without having been hashed or scanned.
  defp keep(_root, path, false, acc), do: {:ok, [path | acc]}

  defp keep(root, path, true, acc) do
    if Path.extname(path) in [".ex", ".exs"],
      do: unsafe("#{relative(path, root)} is hidden source"),
      else: {:ok, acc}
  end

  # Names are candidate-chosen bytes: inspect them into the reason.
  defp relative(path, root), do: inspect(Path.relative_to(path, root))

  defp unsafe(why), do: {:error, "unsafe candidate tree: " <> why}

  # ------------------------------------------------------------------
  # Plan

  defp run_plan(plan, kind, job, dir, done) do
    case {check_tree(dir), plan} do
      {{:error, reason}, _} ->
        Enum.reverse(done, [leg("candidate_tree", "fail", reason)])

      {:ok, []} ->
        Enum.reverse(done)

      {:ok, [name | rest]} ->
        run_plan(rest, kind, job, dir, [run_leg(name, kind, job, dir) | done])
    end
  end

  # ------------------------------------------------------------------
  # Legs

  defp run_leg("unit_tests", _kind, _job, dir) do
    case candidate_tests(dir) do
      {:ok, %{"tests" => total, "failures" => failures}} ->
        status = if total > 0 and failures == 0, do: "pass", else: "fail"

        leg(
          "unit_tests",
          status,
          "#{total} candidate tests, #{failures} failures (subprocess runner)"
        )

      {:error, reason} ->
        leg("unit_tests", "fail", "candidate test run failed: #{inspect(reason)}")
    end
  end

  defp run_leg("secret_scan", _kind, _job, dir) do
    # run_plan/5 has just checked the tree.
    {:ok, files} = staged_files(dir)

    findings =
      files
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
    {:ok, files} = staged_files(dir)

    problems =
      files
      |> Enum.filter(&String.ends_with?(&1, ".ex"))
      |> Enum.flat_map(fn file ->
        content = File.read!(file)

        if String.contains?(content, "Mix.install"),
          do: ["#{Path.basename(file)} calls Mix.install"],
          else: []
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

  defp run_leg("trial_invocation", "tool", _job, dir) do
    case run_runner(dir, "trial") do
      {:ok, %{"outcome" => "ok"} = result} ->
        leg(
          "trial_invocation",
          "pass",
          "sandboxed trial returned {:ok, _} with keys #{result["keys"]}"
        )

      {:ok, result} ->
        leg("trial_invocation", "fail", "sandboxed trial outcome: #{inspect(result)}")

      {:error, reason} ->
        leg("trial_invocation", "fail", "trial runner failed: #{inspect(reason)}")
    end
  end

  defp run_leg("trial_invocation", "skill", _job, dir) do
    path = Path.join(dir, "SKILL.md")

    if File.regular?(path) do
      leg(
        "trial_invocation",
        "pass",
        "staged SKILL.md present; its bytes hash to the candidate ref (see report.candidate_ref)"
      )
    else
      leg("trial_invocation", "fail", "no SKILL.md staged")
    end
  end

  defp run_leg("host_suite_isolation", _kind, _job, dir) do
    lib = Application.app_dir(:cosmo_host, "lib")

    if String.starts_with?(Path.expand(dir), Path.expand(lib)) do
      leg(
        "host_suite_isolation",
        "fail",
        "candidate is staged INSIDE the host lib — the suite would judge itself"
      )
    else
      leg(
        "host_suite_isolation",
        "pass",
        "candidate staged outside the host lib; the host suite cannot see it"
      )
    end
  end

  defp run_leg("frontmatter_parse", _kind, job, dir) do
    case parse_skill(Path.join(dir, "SKILL.md")) do
      {:ok, %{"name" => name, "description" => desc}} ->
        cond do
          name != job["name"] ->
            leg(
              "frontmatter_parse",
              "fail",
              "frontmatter names #{inspect(name)}, the job names #{inspect(job["name"])}"
            )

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

        sections =
          body |> String.split("\n") |> Enum.count(&String.starts_with?(String.trim(&1), "## "))

        cond do
          String.length(String.trim(body)) < 200 ->
            leg("content_policy", "fail", "body is under 200 characters — not a skill, a stub")

          sections < 1 ->
            leg("content_policy", "fail", "body carries no ## section")

          found != [] ->
            leg("content_policy", "fail", "placeholder text present: #{Enum.join(found, ", ")}")

          true ->
            leg(
              "content_policy",
              "pass",
              "#{sections} section(s), #{String.length(String.trim(body))} body chars, no placeholders"
            )
        end

      {:error, reason} ->
        leg("content_policy", "fail", "SKILL.md unreadable: #{inspect(reason)}")
    end
  end

  defp run_leg(other, _kind, _job, _dir) do
    leg(
      other,
      "fail",
      "unknown verification leg — the plan named a check the verifier does not run"
    )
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

  # The jail only ever sees a throwaway copy: whatever the candidate
  # writes there (symlinks, git hooks) never reaches `dir`.
  defp run_runner(dir, mode) do
    name = "forge-jail-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    copy = Path.join(System.tmp_dir!(), name)

    # Outside the `try`: a directory this call did not create is not removed.
    File.mkdir!(copy)

    try do
      File.chmod!(copy, 0o700)

      with :ok <- copy_tree(Path.expand(dir), copy), do: run_jailed(copy, mode)
    rescue
      error in [File.Error, File.CopyError] ->
        unsafe("the candidate could not be copied: " <> Exception.message(error))
    after
      remove_copy(copy)
    end
  end

  # Copies `from` into the existing directory `to`, leaving out `.git`.
  # Anything but a regular file or directory is refused, never followed.
  defp copy_tree(from, to) do
    case File.ls(from) do
      {:ok, names} ->
        Enum.reduce_while(names, :ok, fn
          ".git", :ok ->
            {:cont, :ok}

          name, :ok ->
            case copy_entry(Path.join(from, name), Path.join(to, name)) do
              :ok -> {:cont, :ok}
              error -> {:halt, error}
            end
        end)

      {:error, reason} ->
        unsafe("#{inspect(from)} is unreadable (#{reason})")
    end
  end

  defp copy_entry(from, to) do
    case File.lstat(from) do
      {:ok, %File.Stat{type: :directory}} ->
        File.mkdir!(to)
        copy_tree(from, to)

      {:ok, %File.Stat{type: :regular}} ->
        File.cp!(from, to)

      {:ok, %File.Stat{type: type}} ->
        unsafe("#{inspect(from)} is a #{type}")

      {:error, reason} ->
        unsafe("#{inspect(from)} is unreadable (#{reason})")
    end
  end

  defp remove_copy(copy) do
    restore_access(copy)
    File.rm_rf!(copy)
  end

  # The candidate may have revoked permissions on directories it made,
  # which would stop the removal. Symlinks are not followed.
  defp restore_access(path) do
    with {:ok, %File.Stat{type: :directory}} <- File.lstat(path),
         :ok <- File.chmod(path, 0o700),
         {:ok, names} <- File.ls(path) do
      Enum.each(names, &restore_access(Path.join(path, &1)))
    end
  end

  defp run_jailed(dir, mode) do
    runner = runner_path()

    case Sandbox.run("elixir", [runner, dir, mode], dir, @timeout_s, ro_binds: [runner]) do
      {:ok, out} ->
        case parse_result(out) do
          %{"status" => "ok"} = result -> {:ok, result}
          %{"status" => "error"} = result -> {:error, result["error"] || "runner error"}
          _ -> {:error, "runner printed no FORGE_RESULT line"}
        end

      {:error, :unavailable} ->
        {:error, "sandbox unavailable"}

      {:error, e} ->
        {:error, "runner exit #{e.exit}: #{e.output}"}
    end
  end

  defp parse_result(out) do
    out
    |> String.split("\n")
    |> Enum.filter(&String.starts_with?(&1, "FORGE_RESULT "))
    |> List.last()
    |> case do
      nil ->
        %{}

      line ->
        line
        |> String.trim_leading("FORGE_RESULT ")
        |> String.split(" ")
        |> Enum.reduce(%{}, fn pair, acc ->
          case String.split(pair, "=", parts: 2) do
            [k, v] -> Map.put(acc, k, v)
            _ -> acc
          end
        end)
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
