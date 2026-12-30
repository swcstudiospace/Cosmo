defmodule CosmoHost.Agent.Tools.Builtin do
  @moduledoc """
  The default agent tools: the served kept tools as tool maps, run
  through `CosmoHost.KeptTools.run/2` so invocation telemetry is kept.
  Reads are allowed; everything that writes, executes or reaches
  outside asks first. A kept tool that wants `"approved" => true` gets it here:
  it only runs once the operator has answered this call's ask, and the model
  cannot pass the flag itself.

  `omega_capacity` and `cron_jobs_list` are left out: both answer with
  fixed data rather than a reading of anything.
  """

  alias CosmoHost.KeptTools

  @max_deadline_ms 50_000

  # These reads ask first and run only for a primary session.
  @sensitive KeptTools.sensitive_tools()
  @approval_required KeptTools.approval_required_tools()

  @doc "The default tool list."
  @spec tools() :: [map()]
  def tools do
    deadline = %{"deadline_ms" => integer("Overall deadline in milliseconds, at most 50000.")}
    session = %{"session_id" => string("Ultrathink session id.")}

    [
      # Its result is checked against the manifest (`CosmoHost.Agent.Verifier`).
      "skill_read"
      |> tool(
        "read",
        "Read one carried skill or prompt file by manifest id.",
        %{"id" => string("Manifest id, e.g. commands/audit.")},
        ["id"],
        30_000
      )
      |> Map.put(:verify, "skill"),
      tool(
        "qua_secret_scan",
        "read",
        "Scan the host source tree for secret-shaped text.",
        %{},
        [],
        60_000
      ),
      tool(
        "qua_supply_chain_check",
        "read",
        "Check that mix.lock and Cargo.lock are present.",
        %{},
        [],
        30_000
      ),
      tool(
        "lead_roster_status",
        "read",
        "Connection status and continuum ledger counts.",
        %{},
        [],
        60_000
      ),
      tool(
        "lead_doctor",
        "read",
        "Run the host health legs under a deadline.",
        deadline,
        [],
        60_000
      ),
      tool("lead_brief", "read", "Compose a host brief under a deadline.", deadline, [], 60_000),
      tool(
        "lead_receipt_check",
        "read",
        "Verify one ledger receipt.",
        %{"ref" => string("Receipt reference.")},
        ["ref"],
        30_000
      ),
      tool(
        "durable_status",
        "read",
        "Ledger counts and the last reconciler report.",
        %{},
        [],
        60_000
      ),
      tool(
        "ult_status",
        "read",
        "Status of an Ultrathink session (newest by default).",
        session,
        [],
        60_000
      ),
      tool(
        "ult_ship_assess",
        "read",
        "Summarise Ultrathink sessions and the newest status.",
        %{},
        [],
        60_000
      ),
      tool("ult_sessions_list", "read", "List Ultrathink sessions.", %{}, [], 60_000),
      tool(
        "ult_session_get",
        "read",
        "Show one Ultrathink session record.",
        Map.put(session, "key", string("Pending record key.")),
        ["session_id"],
        60_000
      ),
      tool(
        "qua_gates_run",
        "execute",
        "Run the host gates: mix test and cargo test.",
        %{},
        [],
        # More than the legs' own limits together.
        1_500_000
      ),
      tool(
        "forge_run",
        "execute",
        "Run a forge trial; the artefact stays quarantined.",
        %{
          "spec" =>
            object(
              "Forge job: kind, name, capability, answers_gap, category, risk_class, contract, verification_plan."
            ),
          "files" => object("Candidate files: path to content.")
        },
        ["spec"],
        600_000
      ),
      tool(
        "dispatch",
        "external",
        "Originate one work order for a roster seat.",
        %{
          "seat" => string("ember, wonder, haiku or spark."),
          "task" => string("The work-order text."),
          "idempotency_key" => string("Dedupe key.")
        },
        ["seat", "task", "idempotency_key"],
        60_000
      )
    ] ++ web_tools() ++ agentos_tools() ++ actor_tools() ++ authoring_tools()
  end

  # Skill writing and harness entries. Local entries are the calling session's.
  defp authoring_tools do
    name = %{"name" => string("Lower-case letters, digits and dashes.")}

    skill = %{
      "action" => string("What to do."),
      "name" => name["name"],
      "description" => string("One line on when to use the skill."),
      "content" => string("The skill's instructions, in Markdown."),
      "old_string" => string("patch only: the exact text to replace; it must appear once."),
      "new_string" => string("patch only: the replacement.")
    }

    scope = %{"global_" => boolean("Shared entries instead of this session's own.")}

    entry =
      Map.merge(scope, %{
        "kind" => string("prompt, memory, skill, subagent or factory."),
        "id" => string("Entry id."),
        "title" => string("Short title."),
        "body" => string("The entry's text."),
        "tags" => array("Optional tags.")
      })

    [
      tool(
        "skill_view",
        "read",
        "Read one skill written at run time, or list them.",
        name,
        [],
        30_000
      ),
      tool(
        "skill_manage",
        "write",
        "Write a skill: action create, edit (replace content) or patch (replace one string).",
        skill,
        ["action", "name"],
        30_000
      ),
      tool(
        "manage_skill",
        "write",
        "Write a skill: action create, update or delete.",
        Map.drop(skill, ["old_string", "new_string"]),
        ["action", "name"],
        30_000
      ),
      tool("harness_get", "read", "Read one harness entry.", entry_key(), ["kind", "id"], 30_000),
      tool(
        "harness_list",
        "read",
        "List harness entries, of one kind or all.",
        Map.merge(scope, %{"kind" => string("Optional kind.")}),
        [],
        30_000
      ),
      tool(
        "harness_upsert",
        "write",
        "Create or replace a harness entry. Entries are records, not part of the prompt.",
        entry,
        ["kind", "id", "title", "body"],
        30_000
      ),
      tool(
        "harness_delete",
        "write",
        "Delete a harness entry.",
        entry_key(),
        ["kind", "id"],
        30_000
      ),
      tool(
        "harness_refine",
        "write",
        "Apply proposed entries whose evidence strings appear in the trajectory. " <>
          "Each proposal has kind, id, title, body, optional tags and an evidence list.",
        Map.merge(scope, %{
          "trigger" => string("Why this review runs."),
          "proposals" => array("The proposed entries."),
          "trajectory" => string("What happened, as text the evidence is quoted from.")
        }),
        ["trigger", "proposals", "trajectory"],
        30_000
      ),
      tool(
        "harness_rollback",
        "write",
        "Restore the entries from before the last refinement.",
        scope,
        [],
        30_000
      )
    ]
  end

  defp entry_key do
    %{
      "global_" => boolean("Shared entries instead of this session's own."),
      "kind" => string("prompt, memory, skill, subagent or factory."),
      "id" => string("Entry id.")
    }
  end

  # Each sends a request off the host, so each is a sensitive read.
  defp web_tools do
    url = %{"url" => string("A public http or https address.")}

    [
      tool("web_fetch", "read", "Fetch the body of a public page or file.", url, ["url"], 30_000),
      tool(
        "web_extract",
        "read",
        "Fetch a public page's readable text and links.",
        url,
        ["url"],
        30_000
      ),
      tool(
        "web_search",
        "read",
        "Search the web with the configured provider.",
        %{"query" => string("Search words."), "limit" => integer("1 to 20, default 5.")},
        ["query"],
        30_000
      )
    ]
  end

  # The AgentOS side machine: a separate filesystem and shell with no network,
  # and the folder the bots share.
  defp agentos_tools do
    path = %{"path" => string("Path in the shared folder.")}

    [
      tool(
        "agentos_fs_list",
        "read",
        "List a folder of the AgentOS shared folder.",
        path,
        ["path"],
        160_000
      ),
      tool(
        "agentos_fs_read",
        "read",
        "Read a file of the AgentOS shared folder.",
        path,
        ["path"],
        160_000
      ),
      tool(
        "agentos_fs_stat",
        "read",
        "Size and kind of a path in the AgentOS shared folder.",
        path,
        ["path"],
        160_000
      ),
      tool(
        "agentos_fs_write",
        "write",
        "Write a file in the AgentOS shared folder.",
        %{
          "path" => string("Path in the shared folder."),
          "content" => string("The file's content."),
          "encoding" => string("utf8 (default) or base64.")
        },
        ["path", "content"],
        160_000
      ),
      tool(
        "agentos_fs_move",
        "write",
        "Move or rename within the AgentOS shared folder.",
        %{"from" => string("Current path."), "to" => string("New path.")},
        ["from", "to"],
        160_000
      ),
      tool(
        "agentos_fs_remove",
        "write",
        "Remove a path from the AgentOS shared folder.",
        %{
          "path" => string("Path in the shared folder."),
          "recursive" => boolean("Remove a folder and what is in it.")
        },
        ["path"],
        160_000
      ),
      tool(
        "agentos_exec",
        "execute",
        "Run a shell command on the AgentOS side machine.",
        %{
          "command" => string("Shell command line."),
          "timeout_ms" => integer("Time limit for the command, in milliseconds.")
        },
        ["command"],
        160_000
      )
    ]
  end

  # Rivet Actors: durable key-value state the bots share, one actor per scope.
  defp actor_tools do
    scope = string("Which actor: a name such as a bot or a project.")
    key = string("Entry name inside the scope.")

    [
      tool(
        "actor_state_get",
        "read",
        "Read one entry of a durable actor's state.",
        %{"scope" => scope, "key" => key},
        ["scope", "key"],
        40_000
      ),
      tool(
        "actor_state_list",
        "read",
        "List the entry names of a durable actor's state.",
        %{
          "scope" => scope,
          "prefix" => string("Only names starting with this."),
          "limit" => integer("Most names to return, at most 200.")
        },
        ["scope"],
        40_000
      ),
      tool(
        "actor_state_put",
        "write",
        "Store one entry in a durable actor's state.",
        %{"scope" => scope, "key" => key, "value" => string("Text to store, at most 64 KiB.")},
        ["scope", "key", "value"],
        40_000
      ),
      tool(
        "actor_state_delete",
        "write",
        "Delete one entry from a durable actor's state.",
        %{"scope" => scope, "key" => key},
        ["scope", "key"],
        40_000
      )
    ]
  end

  defp tool(name, class, description, properties, required, timeout_ms) do
    read? = class == "read"

    %{
      name: name,
      class: class,
      decision:
        if(read? and name not in @sensitive and name not in @approval_required,
          do: "allow",
          else: "ask"
        ),
      interruptible: read?,
      ends_turn: false,
      required: required,
      description: description,
      schema: %{"type" => "object", "properties" => properties, "required" => required},
      timeout_ms: timeout_ms,
      run: fn args, ctx -> invoke(name, properties, required, args, ctx) end
    }
  end

  defp string(description), do: %{"type" => "string", "description" => description}
  defp integer(description), do: %{"type" => "integer", "description" => description}
  defp object(description), do: %{"type" => "object", "description" => description}
  defp boolean(description), do: %{"type" => "boolean", "description" => description}
  defp array(description), do: %{"type" => "array", "description" => description}

  # Only declared arguments reach the kept tool, each of its declared type.
  defp invoke(name, properties, required, args, ctx) do
    cond do
      Map.get(ctx, :principal) != "operator" ->
        {:error, "#{name}: operator_only"}

      name in @sensitive and Map.get(ctx, :kind) not in [nil, "primary"] ->
        {:error, "#{name}: primary_only"}

      true ->
        invoke_checked(name, properties, required, args, ctx)
    end
  end

  defp invoke_checked(name, properties, required, args, ctx) do
    args = args |> Map.take(Map.keys(properties)) |> Map.reject(fn {_k, v} -> is_nil(v) end)
    missing = Enum.find(required, &(Map.get(args, &1) in [nil, ""]))
    wrong = Enum.find(args, fn {k, v} -> not type?(properties[k]["type"], v) end)

    cond do
      missing ->
        {:error, "#{name}: missing required argument #{missing}"}

      wrong ->
        key = elem(wrong, 0)
        {:error, "#{name}: argument #{key} must be of type #{properties[key]["type"]}"}

      true ->
        args = args |> clamp_deadline() |> Map.put("correlation", "agent:" <> ctx.session_id)
        args = if name in @approval_required, do: Map.put(args, "approved", true), else: args

        name |> KeptTools.run(args) |> answer()
    end
  end

  @doc "A `KeptTools.run/2` result as an agent tool's answer."
  @spec answer({:ok, term()} | {:error, term()}) :: {:ok, binary()} | {:error, binary()}
  def answer({:ok, value}), do: {:ok, output(unwrap_ok(value))}
  def answer({:error, reason}), do: {:error, output(unwrap_error(reason))}

  defp type?("string", value), do: is_binary(value)
  defp type?("integer", value), do: is_integer(value)
  defp type?("boolean", value), do: is_boolean(value)
  defp type?("array", value) when is_list(value), do: json_value?(value)
  defp type?("array", _value), do: false
  # Any JSON object: values may nest maps/lists arbitrarily; KeptTools
  # performs its own validation of the contents.
  defp type?("object", value) when is_map(value) do
    Enum.all?(value, fn {k, v} -> is_binary(k) and json_value?(v) end)
  end

  defp type?("object", _value), do: false

  defp json_value?(value)
       when is_binary(value) or is_number(value) or is_boolean(value) or is_nil(value),
       do: true

  defp json_value?(value) when is_list(value), do: Enum.all?(value, &json_value?/1)

  defp json_value?(value) when is_map(value),
    do: Enum.all?(value, fn {k, v} -> is_binary(k) and json_value?(v) end)

  defp json_value?(_value), do: false

  defp clamp_deadline(%{"deadline_ms" => ms} = args),
    do: %{args | "deadline_ms" => ms |> max(1) |> min(@max_deadline_ms)}

  defp clamp_deadline(args), do: args

  # KeptTools.run/2 answers the W4 structured-output envelope
  # (superlean-deepening W4, design D4): the envelope is the
  # connector/harness wire shape, while the agent surface consumes
  # the carried result/error itself, so unwrap it here. A value
  # that is not an exact envelope passes through unchanged.
  # F-5: a genuine near-budget envelope (result walked and xml
  # rendered under separate 16M budgets) can fail strict
  # ok_envelope?/1 combined accounting while still being a real
  # Dispatch render — mirror the controllers' walked fallback
  # and unwrap the walked result instead of shipping the whole
  # envelope (xml twin included) to the agent surface.
  defp unwrap_ok(%{"ok" => true, "result" => result} = envelope) do
    cond do
      KeptTools.ok_envelope?(envelope) ->
        result

      genuine_envelope?(envelope) ->
        case KeptTools.jsonable(envelope) do
          %{"ok" => true, "result" => walked} when is_map(walked) -> walked
          _ -> envelope
        end

      true ->
        envelope
    end
  end

  defp unwrap_ok(other), do: other

  defp unwrap_error(%{"ok" => false, "error" => error} = envelope) do
    cond do
      KeptTools.error_envelope?(envelope) ->
        error

      genuine_envelope?(envelope) ->
        case KeptTools.jsonable(envelope) do
          %{"ok" => false, "error" => walked} when is_binary(walked) -> walked
          _ -> envelope
        end

      true ->
        envelope
    end
  end

  defp unwrap_error(other), do: other

  defp genuine_envelope?(%{"tool" => tool, "xml" => xml} = envelope)
       when is_binary(tool) and is_binary(xml) do
    map_size(envelope) == 4 and
      CosmoHost.Dispatch.tool_envelope_xml?(xml, tool, Map.delete(envelope, "xml"))
  end

  defp genuine_envelope?(_other), do: false

  # Not cut here: the session caps every result, and verifies that cut.
  defp output(value) when is_binary(value), do: String.replace_invalid(value)

  defp output(value) do
    case Jason.encode(value) do
      {:ok, json} -> json
      {:error, _} -> output(inspect(value))
    end
  end
end
