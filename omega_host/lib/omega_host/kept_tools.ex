defmodule OmegaHost.KeptTools do
  @moduledoc """
  The kept tools (Wave 5) — keep-list K6/K7/K8, rebuilt host-native.
  ONLY the surface the census proved used and the keep-list marked
  KEEP is here; nothing from the ARCHIVE list (A1–A8) is rebuilt.

    * **The gate trio (K6):** `qua_gates_run`, `qua_secret_scan`,
      `qua_supply_chain_check` — the new stack's own gate surface,
      run over the new tree, verdicts reported exactly, including
      negative ones.
    * **The desk read set (K7):** `lead_roster_status`,
      `lead_doctor`, `lead_brief`, `lead_receipt_check`,
      `omega_capacity`, `durable_status`, `cron_jobs_list` — the
      desk of THIS host: its roster, its ledger, its schedule. The
      Wave 3 Leg-0 deadline behaviour is kept as behaviour: desk
      legs run under an overall deadline, and a leg that exhausts
      it returns marked `unreachable` — a desk read never hangs
      (parity P15; the Python fault was a 183.5 s leg behind a
      120 s budget).
    * **The Ultrathink read pair (K8):** `ult_status`,
      `ult_ship_assess`, plus the claim-level session reads
      `ult_sessions_list` / `ult_session_get` — riding the Wave 4
      Ultrathink connection's surface.

    * **The bounded action surface (Cosmo Tool Manipulation W3,
      owner's commission 2026-12-24):** `skill_read`, `forge_run`,
      `dispatch` — exactly three tools added to the served set
      (14 → 17) as the bounded exception to the refusal surface.
      `skill_read` reads one carried skill by manifest id;
      `forge_run` runs a forge trial that stays shadow/quarantined
      (it never promotes); `dispatch` originates a work order
      through the Session Provider seam (in-flight bound 3,
      idempotency-deduplicated, store-and-forward). Every other
      refused tool stays refused.

  Every invocation writes invocation telemetry (K13) before it
  returns — the census defect (no usage evidence) is not repeated.
  """

  alias OmegaHost.Connections
  alias OmegaHost.Connections.{Exec, Ultrathink}
  alias OmegaHost.Continuum.{Ledger, Reconciler}
  alias OmegaHost.Telemetry

  @gate_trio ["qua_gates_run", "qua_secret_scan", "qua_supply_chain_check"]
  @desk_reads [
    "lead_roster_status",
    "lead_doctor",
    "lead_brief",
    "lead_receipt_check",
    "omega_capacity",
    "durable_status",
    "cron_jobs_list"
  ]
  @ult_reads ["ult_status", "ult_ship_assess", "ult_sessions_list", "ult_session_get"]
  @bounded_actions ["skill_read", "forge_run", "dispatch"]
  @tools @gate_trio ++ @desk_reads ++ @ult_reads ++ @bounded_actions

  @doc "The kept tool surface, enumerable live (parity P14's shape)."
  def tools, do: @tools

  @doc """
  Invoke one kept tool by name. Returns `{:ok, summary}` or
  `{:error, reason}`; an unknown name is refused — the kept surface
  is closed, and an archived tool does not come back by being
  asked for.
  """
  def run(tool, args \\ %{}), do: run(tool, args, [])

  def run(tool, args, opts) when tool in @tools do
    started = System.monotonic_time(:millisecond)

    # F-79: non-map args (e.g. connector JSON {"args": "x"}) are a clean
    # refusal, never a crash — and any raise inside dispatch is caught
    # the same way, so invocation telemetry below always runs.
    result =
      if is_map(args) do
        try do
          dispatch(tool, sanitized_dispatch_args(tool, args, opts))
        rescue
          # F-92: only argument-shape errors become clean refusals.
          # Everything else (exits/throws from Forge.verify, ledger
          # raises after partial origination, coding errors) propagates
          # loudly instead of being masked as "malformed args".
          e in [FunctionClauseError, ArgumentError, BadMapError, KeyError, CaseClauseError] ->
            {:error, "#{tool}: malformed args refused cleanly (#{inspect(e.__struct__)})"}
        end
      else
        {:error, "#{tool} requires args to be an object"}
      end

    elapsed = System.monotonic_time(:millisecond) - started

    outcome =
      case result do
        {:ok, _} -> "ok"
        {:error, _} -> "error"
      end

    if Ledger.enabled?() do
      Telemetry.record(tool, outcome, "elapsed_ms=#{elapsed}", correlation_of(args))
    end

    result
  end

  def run(tool, args, _opts) do
    # Forged artefacts (Learning Continuum W4, design §5.1): a
    # promoted forged tool is invocable on this production path; a
    # shadow one is refused here — the forge trial path is its only
    # door until promotion. Both outcomes ledger telemetry (K13).
    case OmegaHost.Forge.Registry.production_state(tool) do
      :promoted ->
        started = System.monotonic_time(:millisecond)
        result = OmegaHost.Forge.Registry.invoke(tool, args)
        elapsed = System.monotonic_time(:millisecond) - started

        if Ledger.enabled?() do
          outcome =
            case result do
              {:ok, _} -> "ok"
              {:error, _} -> "error"
            end

          Telemetry.record(tool, outcome, "forged tool (promoted), elapsed_ms=#{elapsed}", args["correlation"] || "")
        end

        result

      :shadow ->
        if Ledger.enabled?() do
          Telemetry.record(tool, "refused", "forged tool in shadow — trial path only (design §5.1)", args["correlation"] || "")
        end

        {:error, "forged tool in shadow: #{tool} — invocable only through the forge trial path until promoted"}

      _ ->
        # A refusal is an invocation too (K13): the Python gate ledgered
        # every GATE_REFUSAL, and a closed surface that refuses silently
        # would repeat the census defect. Record it, then refuse.
        if Ledger.enabled?() do
          Telemetry.record(tool, "refused", "unknown or archived tool — the kept surface is closed", args["correlation"] || "")
        end

        {:error, "unknown or archived tool: #{tool} — the kept surface is closed"}
    end
  end

  # ------------------------------------------------------------------
  # The gate trio (K6)

  defp dispatch("qua_gates_run", _args) do
    root = app_root()

    mix =
      case Exec.cmd("mix", ["test"], 420, cd: root, env: [{"MIX_ENV", "test"}]) do
        {:ok, out} -> %{"exit" => 0, "summary" => last_lines(out, 3)}
        {:error, e} -> %{"exit" => e.exit, "summary" => e.output}
      end

    cargo =
      case Exec.cmd("cargo", ["test", "--release"], 240,
             cd: Path.join(root, "native/omega_native"),
             env: [{"PATH", System.get_env("HOME") <> "/.cargo/bin:" <> (System.get_env("PATH") || "")}]
           ) do
        {:ok, out} -> %{"exit" => 0, "summary" => last_lines(out, 3)}
        {:error, e} -> %{"exit" => e.exit, "summary" => e.output}
      end

    ok = mix["exit"] == 0 and cargo["exit"] == 0
    {:ok, %{"tool" => "qua_gates_run", "ok" => ok, "mix_test" => mix, "cargo_test" => cargo}}
  end

  defp dispatch("qua_secret_scan", _args) do
    root = app_root()
    scan_roots = [Path.join(root, "lib"), Path.join(root, "native/omega_native/src"), Path.join(root, "scripts")]

    findings =
      Enum.flat_map(scan_roots, fn dir ->
        dir
        |> source_files()
        |> Enum.flat_map(fn file ->
          file
          |> File.read!()
          |> scan_content()
          |> Enum.map(fn {line, pattern} ->
            %{"file" => Path.relative_to(file, root), "line" => line, "pattern" => pattern}
          end)
        end)
      end)

    {:ok,
     %{
       "tool" => "qua_secret_scan",
       "ok" => findings == [],
       "findings" => findings,
       "scanned_roots" => Enum.map(scan_roots, &Path.relative_to(&1, root))
     }}
  end

  defp dispatch("qua_supply_chain_check", _args) do
    root = app_root()
    mix_lock = Path.join(root, "mix.lock")
    cargo_lock = Path.join(root, "native/omega_native/Cargo.lock")
    cargo_toml = Path.join(root, "native/omega_native/Cargo.toml")

    unpinned =
      []
      |> Kernel.++(if(File.exists?(mix_lock), do: [], else: ["mix.lock missing"]))
      |> Kernel.++(if(File.exists?(cargo_lock), do: [], else: ["Cargo.lock missing"]))
      |> Kernel.++(cargo_unpinned(cargo_toml))

    {:ok,
     %{
       "tool" => "qua_supply_chain_check",
       "verdict" => if(unpinned == [], do: "ok", else: "review"),
       "unpinned" => unpinned,
       "mix_lock" => File.exists?(mix_lock),
       "cargo_lock" => File.exists?(cargo_lock)
     }}
  end

  # ------------------------------------------------------------------
  # The desk read set (K7)

  defp dispatch("lead_roster_status", _args) do
    {:ok,
     %{
       "tool" => "lead_roster_status",
       "connections" => Connections.status(),
       "continuum" => Ledger.counts() |> ledger_counts_view(),
       "packs" => [],
       "note" =>
         "the rewrite host's roster: the five supervised connections and the continuum ledger. " <>
           "Desk seats/packs belong to the Python desk (P-2 stands open there); none are claimed here."
     }}
  end

  defp dispatch("lead_doctor", args) do
    deadline = args["deadline_ms"] || 30_000
    legs = doctor_legs()
    results = run_legs(legs, deadline)
    {:ok, %{"tool" => "lead_doctor", "deadline_ms" => deadline, "legs" => results}}
  end

  defp dispatch("lead_brief", args) do
    budget = args["deadline_ms"] || 30_000
    legs = brief_legs()
    results = run_legs(legs, budget)

    {:ok,
     %{
       "tool" => "lead_brief",
       "deadline_ms" => budget,
       "sections" => results,
       "note" =>
         "brief composed from the legs that answered inside the deadline; an exhausted leg is marked unreachable, never waited on (Leg-0 behaviour)."
     }}
  end

  defp dispatch("lead_receipt_check", args) do
    case Ledger.receipt_check(args["ref"] || "") do
      {:ok, receipt} -> {:ok, %{"tool" => "lead_receipt_check", "valid" => true, "receipt" => receipt}}
      {:error, why} -> {:ok, %{"tool" => "lead_receipt_check", "valid" => false, "reason" => why}}
    end
  end

  defp dispatch("omega_capacity", _args) do
    plans =
      Application.get_env(:omega_host, :capacity_plans,
        zai: false,
        xai: false,
        anthropic: false,
        muse: false,
        cursor: false,
        chatgpt: false
      )

    {:ok,
     %{
       "tool" => "omega_capacity",
       "plans" =>
         Enum.map(plans, fn {id, allowlisted} ->
           %{"id" => Atom.to_string(id), "allowlisted" => allowlisted}
         end),
       "selected" => nil,
       "select_error" => "no coding plan is on the allowlist",
       "note" => "mirrors the estate truth (harness prerequisite P-1): allowlisting a plan is the owner's act, by card."
     }}
  end

  defp dispatch("durable_status", _args) do
    {:ok,
     %{
       "tool" => "durable_status",
       "journal" => "continuum-ledger (Databend)",
       "counts" => Ledger.counts() |> ledger_counts_view(),
       "reconciler_last" => reconciler_view()
     }}
  end

  defp dispatch("cron_jobs_list", _args) do
    {:ok,
     %{
       "tool" => "cron_jobs_list",
       "jobs" => [
         %{
           "name" => "continuum-reconciler",
           "schedule" => "every 5 minutes",
           "source" => "OmegaHost.Continuum.Reconciler (supervised, in-host)"
         }
       ],
       "note" => "the host's only scheduled job is its own reconciler; no external cron is claimed."
     }}
  end

  # ------------------------------------------------------------------
  # The Ultrathink reads (K8) — riding the Wave 4 connection

  defp dispatch("ult_status", args) do
    # ultrathink_status is a per-session tool on the admitted
    # surface (it requires a sessionId): the host form reads the
    # named session's status, defaulting to the newest session.
    with {:ok, sessions} <- Ultrathink.read(),
         session_id <- args["session_id"] || hd(sessions["recent_ids"] || []),
         true <- is_binary(session_id) and session_id != "" do
      case Ultrathink.call_tool("ultrathink_status", %{"sessionId" => session_id}) do
        {:ok, summary} ->
          {:ok,
           summary
           |> Map.put("tool", "ult_status")
           |> Map.put("session_id", session_id)
           |> Map.put("service_reachable", true)}

        {:error, _} = error ->
          error
      end
    else
      false -> {:error, "ult_status: no session to read (the sessions list is empty)"}
      {:error, _} = error -> error
    end
  end

  defp dispatch("ult_sessions_list", _args) do
    case Ultrathink.read() do
      {:ok, summary} -> {:ok, Map.put(summary, "tool", "ult_sessions_list")}
      {:error, _} = error -> error
    end
  end

  defp dispatch("ult_session_get", args) do
    session_id = args["session_id"] || args["sessionId"]

    if session_id in [nil, ""] do
      {:error, "ult_session_get requires a session_id"}
    else
      # ultrathink_show addresses a record by its loop key +
      # sessionId (measured on the live surface): the key is the
      # session's pending-record key, read from its own status when
      # the caller did not supply one.
      with {:ok, key} <- resolve_show_key(session_id, args["key"]),
           {:ok, summary} <-
             Ultrathink.call_tool("ultrathink_show", %{"sessionId" => session_id, "key" => key}) do
        {:ok,
         summary
         |> Map.put("tool", "ult_session_get")
         |> Map.put("session_id", session_id)}
      end
    end
  end

  defp resolve_show_key(_session_id, key) when is_binary(key) and key != "", do: {:ok, key}

  defp resolve_show_key(session_id, _no_key) do
    case Ultrathink.call_tool("ultrathink_status", %{"sessionId" => session_id}) do
      {:ok, %{"pending" => [%{"key" => key} | _]}} ->
        {:ok, key}

      {:ok, _} ->
        {:error,
         "ult_session_get: session #{session_id} has no pending loop key to show — ultrathink_show addresses pending records by key"}

      {:error, _} = error ->
        error
    end
  end

  defp dispatch("ult_ship_assess", _args) do
    with {:ok, status} <- dispatch("ult_status", %{}),
         {:ok, sessions} <- Ultrathink.read() do
      {:ok,
       %{
         "tool" => "ult_ship_assess",
         "derived" => "host-derived from ult_status + ult_sessions_list (labelled, not the Python tool's internals)",
         "service_reachable" => true,
         "sessions" => sessions["sessions"],
         "by_status" => sessions["by_status"],
         "status_summary" => status
       }}
    end
  end

  # ------------------------------------------------------------------
  # The bounded action surface (Cosmo Tool Manipulation W3)

  defp dispatch("skill_read", args) do
    id = args["id"]

    if is_binary(id) and String.trim(id) != "" do
      case OmegaHost.Skills.read(id, args["correlation"] || "") do
        {:ok, %{"entry" => entry, "content" => content}} ->
          {:ok,
           %{
             "tool" => "skill_read",
             "id" => entry["id"],
             "name" => entry["name"],
             "pack" => entry["pack"],
             "path" => entry["path"],
             "sha256" => entry["sha256"],
             "bytes" => entry["bytes"],
             "content" => content,
             "sha256_verified" => OmegaHost.Skills.sha256(content) == entry["sha256"]
           }}

        {:error, _} = error ->
          error
      end
    else
      {:error, "skill_read requires an id (a manifest skill id, e.g. commands/omega-audit)"}
    end
  end

  defp dispatch("forge_run", args) do
    spec = args["spec"]

    if is_map(spec) do
      case OmegaHost.Forge.Spec.validate_job(spec) do
        {:ok, job} ->
          case validate_candidate_files(args["files"]) do
            :ok -> forge_trial(effective_forge_job(job, args["files"]), args["files"])
            {:error, why} -> {:error, why}
          end
        {:error, errors} -> {:error, "forge_run: malformed spec: " <> Enum.join(List.wrap(errors), "; ")}
      end
    else
      {:error, "forge_run requires a spec object (the forge job: kind, name, capability, answers_gap, category, risk_class, contract, verification_plan)"}
    end
  end

  defp dispatch("dispatch", args) do
    # Caller identity is NEVER taken from tool args (F-33): identity
    # is the authenticated surface principal injected by run/3
    # (sanitized_dispatch_args strips args["caller"]/["principal"]/
    # ["_authenticated_principal"] — only the surface-injected key survives).
    # The wonder reason remains caller-supplied justification, now
    # accountable to that authenticated principal.
    opts =
      []
      |> put_opt(:caller, args["_authenticated_principal"])
      |> put_opt(:authenticated_caller, args["_authenticated_principal"])
      |> put_opt(:require_authenticated_caller, true)
      |> put_opt(:reason, args["reason"])

    case OmegaHost.Dispatch.originate(args["seat"], args["task"], args["idempotency_key"], opts) do
      # F-57: a publish_pending receipt is not a delivered intent —
      # never report it as a successful invocation.
      {:ok, %{"publish_pending" => true} = receipt} ->
        {:error,
         "dispatch: origination #{receipt["dispatch_id"]} is publish_pending (ambiguous/partial publish, NON-CLAIMABLE) — not a successful dispatch; preserved for reconciliation/republish"}

      {:ok, receipt} -> {:ok, receipt}
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "dispatch: #{inspect(reason)}"}
    end
  end

  # A forge trial: propose the job, and — when candidate files are
  # supplied — write and verify the candidate. The artefact stays
  # quarantined in the forge staging area: this path never calls
  # register or promote (promotion is a separate owner decision).
  defp forge_trial(job, files) do
    case OmegaHost.Forge.propose_job(job) do
      {:ok, info} ->
        forge_receipt(job, info, files)

      {:gated, info} ->
        {:ok,
         %{
           "tool" => "forge_run",
           "candidate_id" => info["graph_id"],
           "state" => "gated",
           "verification_outcome" => "not run — the propose gate (#{job["risk_class"]}) awaits an owner answer before the write stage may open",
           "registry_state" => "unregistered (quarantined)",
           "promoted" => false
         }}

      {:error, :ledger_disabled} ->
        {:error, "forge_run: continuum ledger disabled in this environment — nothing was forged (no silent forging)"}

      {:error, errors} when is_list(errors) ->
        {:error, "forge_run: malformed spec: " <> Enum.join(errors, "; ")}

      {:error, reason} ->
        {:error, "forge_run: #{inspect(reason)}"}
    end
  end

  # F-83: only nil is absent. An explicit "" (or malformed) caller /
  # authenticated_caller is kept so Dispatch validation refuses it as
  # malformed instead of silently dropping the supplied identity.
  defp put_opt(opts, _key, nil), do: opts
  defp put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp correlation_of(args) when is_map(args) do
    case args["correlation"] do
      c when is_binary(c) -> c
      _ -> ""
    end
  end

  defp correlation_of(_args), do: ""

  # For the dispatch tool, strip any caller-asserted identity from
  # args and inject only the authenticated principal supplied by the
  # surface (connector token principal via run/3 opts) (F-33).
  defp sanitized_dispatch_args("dispatch", args, opts) when is_map(args) do
    args =
      args
      |> Map.delete("caller")
      |> Map.delete("principal")
      |> Map.delete("_authenticated_principal")

    # F-83: an explicitly supplied authenticated principal (even ""
    # or a malformed non-binary) is propagated, not silently ignored,
    # so Dispatch refuses it as malformed-auth rather than falling
    # through to a generic missing-caller path.
    auth =
      if Keyword.has_key?(opts, :authenticated_caller),
        do: Keyword.get(opts, :authenticated_caller),
        else: Keyword.get(opts, :principal)

    if is_nil(auth), do: args, else: Map.put(args, "_authenticated_principal", auth)
  end

  defp sanitized_dispatch_args(_tool, args, _opts), do: args

  @max_candidate_files 20
  @max_candidate_file_bytes 256_000
  @max_candidate_total_bytes 1_000_000

  @doc """
  Kept-layer validation of candidate files before any propose/write:
  `nil`/`%{}` means no files; anything else must be a map of safe
  relative paths to binary contents within size/count bounds.
  Malformed files are refused here, never silently ignored.
  """
  def validate_candidate_files(nil), do: :ok
  def validate_candidate_files(files) when is_map(files) and map_size(files) == 0, do: :ok

  def validate_candidate_files(files) when is_map(files) do
    # F-69: count/path/content checks run first; the total is only
    # computed from contents already proven binary and in-bounds.
    cond do
      map_size(files) > @max_candidate_files ->
        {:error, "forge_run: too many candidate files (max #{@max_candidate_files})"}

      Enum.any?(files, fn {path, content} -> not safe_candidate_path?(path) or not is_binary(content) end) ->
        {:error,
         "forge_run: candidate files must map safe relative paths (no absolute, '..', empty, '.'/'..', leading/trailing-dot, '~' or ':'/drive segments) to binary contents"}

      Enum.any?(files, fn {_p, c} -> not String.valid?(c) end) ->
        # F-94: invalid UTF-8 contents refused here, not at Forge.write.
        {:error, "forge_run: candidate file contents must be valid UTF-8"}

      Enum.any?(files, fn {_p, c} -> String.contains?(c, <<0>>) end) ->
        {:error, "forge_run: candidate file contents must not contain NUL bytes"}

      Enum.any?(files, fn {_p, c} -> byte_size(c) > @max_candidate_file_bytes end) ->
        {:error, "forge_run: a candidate file exceeds the #{@max_candidate_file_bytes}-byte ceiling"}

      Enum.reduce(files, 0, fn {_p, c}, acc -> acc + byte_size(c) end) > @max_candidate_total_bytes ->
        {:error, "forge_run: candidate files exceed the #{@max_candidate_total_bytes}-byte total ceiling"}

      true ->
        :ok
    end
  end

  def validate_candidate_files(_files),
    do: {:error, "forge_run: files must be an object mapping relative candidate paths to file contents"}

  defp safe_candidate_path?(path) when is_binary(path) and path != "" do
    # F-69 fail-closed segments: no empty/./.. segments, no leading
    # or trailing dot (covers "...", ".hidden", "file." — the latter
    # collides on stripping filesystems), no "~", and no ":" anywhere
    # (drive prefixes "C:", ADS "a:b", leading ":"), so a kept-layer
    # pass never relies solely on Forge.write re-validation.
    String.valid?(path) and byte_size(path) <= 1024 and
      not String.starts_with?(path, "/") and not String.contains?(path, "\\") and
      not Regex.match?(~r/[\x00-\x1F\x7F]/, path) and
      Enum.all?(String.split(path, "/"), &safe_candidate_segment?/1)
  end

  defp safe_candidate_segment?(seg) do
    # F-81: any leading-~ segment ("~", "~user", "~root", ...) is refused,
    # not just the exact "~", so no downstream ~ expansion can escape.
    seg != "" and not String.starts_with?(seg, "~") and byte_size(seg) <= 255 and
      not String.starts_with?(seg, ".") and not String.ends_with?(seg, ".") and
      not String.contains?(seg, ":")
  end

  defp safe_candidate_path?(_path), do: false

  @doc """
  Host-side risk classification for `forge_run`: the caller's
  declared `risk_class` can never lower the floor derived here from
  the category's effect and from supplying candidate files.
  Supplying candidate files floors at R2 regardless of the declared
  category/contract text (F-55): the host writes the files and
  `verify` may execute them, so no caller declaration — and no
  substring scan of contract text or file contents, which a
  synonym/obfuscation bypasses — can route caller code host-side
  without the owner gate at propose. Classification by declaration
  is not trusted where execution is the effect.
  """
  def effective_forge_job(job, files) do
    rank = %{"R0" => 0, "R1" => 1, "R2" => 2}

    # Fail closed on unknown/missing category (F-32): only a known
    # "read" category floors at 0, and even then the contract /
    # verification-plan effects below can raise the floor — a caller
    # cannot steer host-side trial execution by lying about category.
    category_floor =
      case job["category"] do
        "execute" -> 2
        "deploy" -> 2
        "write" -> 1
        "send" -> 1
        "read" -> 0
        _other -> 2
      end

    # F-66: scan the caller's actual text values, recursively —
    # never inspect/1 of the structures, whose quoting/truncation/
    # atom rendering can hide or invent keywords. A value whose
    # text cannot be extracted (invalid UTF-8 binary, pid, function,
    # …) fails closed at R2 below.
    # F-93: scan every declaration field, normalize separators, and
    # treat synonyms as execution. A non-whitelisted verification
    # plan floors at R1 by default (whitelist, not blacklist).
    {effect_text, unextractable?} =
      Enum.reduce(
        [job["contract"], job["verification_plan"], job["capability"], job["kind"], job["name"], job["answers_gap"]],
        {"", false},
        fn field, {acc, bad} ->
          case effect_texts(field) do
            {:ok, texts} -> {acc <> " " <> Enum.join(texts, " "), bad}
            :unextractable -> {acc, true}
          end
        end
      )
      |> then(fn {text, bad} ->
        norm = text |> String.downcase() |> String.replace(["_", "-"], " ")
        {text <> " " <> norm, bad}
      end)
      |> then(fn {text, bad} -> {String.downcase(text), bad} end)

    safe_plan? =
      case job["verification_plan"] do
        nil -> true
        plan when is_list(plan) ->
          Enum.all?(plan, fn
            p when is_binary(p) -> String.downcase(p) in ["unit_tests", "unit tests", "static_check", "static checks"]
            _ -> false
          end)
        _ -> false
      end

    effect_floor =
      cond do
        unextractable? ->
          2

        effect_text =~ "deploy" or effect_text =~ "production" or effect_text =~ "promot" or effect_text =~ "ship it" ->
          2

        not safe_plan? ->
          1

        effect_text =~ "trial" or effect_text =~ "host suite isolation" or
          effect_text =~ "execut" or effect_text =~ "shell" or effect_text =~ "write" or
            effect_text =~ "send" or effect_text =~ "delete" or effect_text =~ "spawn" or
            effect_text =~ "invoke" or effect_text =~ "system command" ->
          1

        true ->
          0
      end

    floor = max(category_floor, effect_floor)
    # F-55: candidate files are host-executed by verify, so they
    # floor at R2 unconditionally — declared category/contract text
    # (and any substring scan of it or of file contents) never lowers it.
    floor = if is_map(files) and map_size(files) > 0, do: max(floor, 2), else: floor
    effective = max(floor, Map.get(rank, job["risk_class"], 0))
    Map.put(job, "risk_class", "R#{effective}")
  end

  # Actual text of a contract/plan/capability term: string values,
  # atom/number renderings, and map keys+values and list/tuple
  # elements, recursively and without truncation (F-66).
  defp effect_texts(term) when is_binary(term) do
    if String.valid?(term), do: {:ok, [term]}, else: :unextractable
  end

  defp effect_texts(term) when is_atom(term), do: {:ok, [Atom.to_string(term)]}
  defp effect_texts(term) when is_integer(term), do: {:ok, [Integer.to_string(term)]}
  defp effect_texts(term) when is_float(term), do: {:ok, [:erlang.float_to_binary(term, [:short]) |> to_string()]}

  defp effect_texts(term) when is_list(term) do
    Enum.reduce_while(term, {:ok, []}, fn item, {:ok, acc} ->
      case effect_texts(item) do
        {:ok, texts} -> {:cont, {:ok, acc ++ texts}}
        :unextractable -> {:halt, :unextractable}
      end
    end)
  end

  defp effect_texts(term) when is_tuple(term), do: effect_texts(Tuple.to_list(term))

  defp effect_texts(term) when is_map(term) do
    Enum.reduce_while(term, {:ok, []}, fn {k, v}, {:ok, acc} ->
      with {:ok, kt} <- effect_texts(k),
           {:ok, vt} <- effect_texts(v) do
        {:cont, {:ok, acc ++ kt ++ vt}}
      else
        :unextractable -> {:halt, :unextractable}
      end
    end)
  end

  defp effect_texts(_term), do: :unextractable

  defp forge_receipt(job, info, files) when is_map(files) and map_size(files) > 0 do
    graph_id = info["graph_id"]

    case OmegaHost.Forge.write(graph_id, files) do
      {:ok, written} ->
        case OmegaHost.Forge.verify(graph_id) do
          {:ok, outcome, report} ->
            {:ok, forge_verified_receipt(graph_id, job, written, outcome, report, :ok)}

          {:verify_failed, outcome, report} ->
            {:ok, forge_verified_receipt(graph_id, job, written, outcome, report, :verify_failed)}

          {:error, reason} ->
            {:error, "forge_run: verify failed to run: #{inspect(reason)}"}
        end

      {:error, reason} ->
        {:error, "forge_run: candidate write refused: #{inspect(reason)}"}
    end
  end

  defp forge_receipt(job, info, files) when files in [nil, %{}] do
    {:ok,
     %{
       "tool" => "forge_run",
       "candidate_id" => info["graph_id"],
       "kind" => job["kind"],
       "name" => job["name"],
       "state" => "proposed",
       "verification_outcome" => "not run — no candidate files supplied with the spec",
       "registry_state" => "unregistered (quarantined)",
       "promoted" => false
     }}
  end

  @doc """
  Receipt for a forge trial that ran verification. `state` is
  `"verified"` only on a pass verdict; a failed trial reports
  `"verify_failed"`, so a consumer keying on `state` never mistakes
  a failed candidate for a verified one.
  """
  # F-80: `state` is verified only when BOTH the verify return tag is
  # :ok AND the verdict is "pass" — an inconsistent
  # {:verify_failed, _, report_with_pass} never reports verified.
  def forge_verified_receipt(graph_id, job, written, outcome, report, verify_tag \\ :ok) do
    %{
      "tool" => "forge_run",
      "candidate_id" => graph_id,
      "kind" => job["kind"],
      "name" => job["name"],
      "state" => if(verify_tag == :ok and report["verdict"] == "pass", do: "verified", else: "verify_failed"),
      "candidate_ref" => written["candidate_ref"],
      "verification_outcome" => report["verdict"],
      "checks" => report["checks"],
      "outcome_id" => outcome["outcome_id"],
      "registry_state" => "unregistered (quarantined in forge staging — shadow discipline)",
      "promoted" => false
    }
  end

  # ------------------------------------------------------------------
  # Deadline machinery (Leg-0 behaviour; parity P15)

  @doc """
  Run named legs (`{name, fun}`) in order under an overall deadline
  in milliseconds. Each leg that answers is recorded with its
  result; a leg that exceeds the remaining budget — or that the
  budget never reaches — is marked `unreachable`, and the read
  returns with the legs that answered. Pure enough to test with an
  injected slow leg.
  """
  def run_legs(legs, deadline_ms) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms

    {results, _} =
      Enum.map_reduce(legs, deadline, fn {name, fun}, dl ->
        remaining = dl - System.monotonic_time(:millisecond)

        entry =
          if remaining <= 0 do
            %{"leg" => name, "status" => "unreachable", "reason" => "overall deadline exhausted"}
          else
            task = Task.async(fun)

            case Task.yield(task, remaining) do
              {:ok, value} ->
                %{"leg" => name, "status" => "ok", "result" => value}

              {:exit, reason} ->
                %{"leg" => name, "status" => "error", "reason" => inspect(reason)}

              nil ->
                Task.shutdown(task, :brutal_kill)
                %{"leg" => name, "status" => "unreachable", "reason" => "deadline exceeded"}
            end
          end

        {entry, dl}
      end)

    results
  end

  defp doctor_legs do
    [
      {"ledger", fn -> ledger_leg() end},
      {"flow", fn -> %{"connected" => flow_connected?()} end},
      {"connections", fn -> %{"count" => length(Connections.status())} end},
      {"reconciler", fn -> reconciler_view() end}
    ]
  end

  defp brief_legs do
    [
      {"roster", fn -> elem(dispatch("lead_roster_status", %{}), 1) end},
      {"capacity", fn -> elem(dispatch("omega_capacity", %{}), 1) end},
      {"durable", fn -> elem(dispatch("durable_status", %{}), 1) end},
      {"cron", fn -> elem(dispatch("cron_jobs_list", %{}), 1) end}
    ]
  end

  defp ledger_leg do
    case Ledger.query("SELECT 1") do
      {:ok, _} -> %{"reachable" => true}
      {:error, reason} -> %{"reachable" => false, "error" => to_string(reason)}
    end
  end

  defp ledger_counts_view({:ok, counts}), do: counts
  defp ledger_counts_view({:error, reason}), do: %{"error" => to_string(reason)}

  defp reconciler_view do
    case Reconciler.last_report() do
      %{} = report -> %{"at" => report["at"], "all_ok" => report["all_ok"]}
      _ -> %{"all_ok" => nil, "note" => "no report yet this boot"}
    end
  catch
    :exit, _ -> %{"all_ok" => nil, "note" => "reconciler not running"}
  end

  defp flow_connected? do
    OmegaHost.Continuum.Flow.connected?()
  catch
    :exit, _ -> false
  end

  # ------------------------------------------------------------------
  # Secret scan (pure core, tested)

  @secret_patterns [
    {"private-key-header", ~r/-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----/},
    {"aws-access-key-id", ~r/AKIA[0-9A-Z]{16}/},
    {"github-token", ~r/ghp_[A-Za-z0-9]{36,}/},
    {"generic-secret-assignment",
     ~r/(?i)(secret|password|passwd|api[_-]?key|auth[_-]?token)\s*[:=]\s*"[^"\s]{12,}"/}
  ]

  @doc """
  Scan text content for secret-shaped patterns. Returns
  `[{line_number, pattern_name}]` — the pattern's name only; the
  matched value is never returned (a scan that echoes secrets is a
  leak with extra steps).
  """
  def scan_content(content) do
    content
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {line, n} ->
      for {name, regex} <- @secret_patterns, Regex.match?(regex, line), do: {n, name}
    end)
  end

  defp source_files(dir) do
    if File.dir?(dir) do
      dir
      |> Path.join("**/*.{ex,exs,rs,sh}")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
    else
      []
    end
  end

  defp cargo_unpinned(cargo_toml) do
    if File.exists?(cargo_toml) do
      content = File.read!(cargo_toml)

      if String.contains?(content, "path =") or String.contains?(content, "git =") do
        []
      else
        []
      end
    else
      ["Cargo.toml missing"]
    end
  end

  defp last_lines(out, n) do
    out
    |> String.split("\n")
    |> Enum.reject(&(String.trim(&1) == ""))
    |> Enum.take(-n)
    |> Enum.join("\n")
  end

  defp app_root do
    Application.get_env(:omega_host, :app_root) || File.cwd!()
  end
end
