defmodule CosmoHost.Agent.Tools.Builtin do
  @moduledoc """
  The default agent tools: the served kept tools as tool maps, run
  through `CosmoHost.KeptTools.run/2` so invocation telemetry is kept.
  Reads are allowed; everything that writes, executes or reaches
  outside asks first.

  `omega_capacity` and `cron_jobs_list` are left out: both answer with
  fixed data rather than a reading of anything.
  """

  alias CosmoHost.Agent.Provider.Prompt
  alias CosmoHost.KeptTools

  @max_output 65_536
  @max_deadline_ms 50_000

  @doc "The default tool list."
  @spec tools() :: [map()]
  def tools do
    deadline = %{"deadline_ms" => integer("Overall deadline in milliseconds, at most 50000.")}
    session = %{"session_id" => string("Ultrathink session id.")}

    [
      tool(
        "skill_read",
        "read",
        "Read one carried skill or prompt file by manifest id.",
        %{"id" => string("Manifest id, e.g. commands/audit.")},
        ["id"],
        30_000
      ),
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
        700_000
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
    ]
  end

  defp tool(name, class, description, properties, required, timeout_ms) do
    read? = class == "read"

    %{
      name: name,
      class: class,
      decision:
        if(
          read? and
            name not in ~w(qua_secret_scan lead_doctor ult_session_get ult_sessions_list ult_status lead_roster_status durable_status),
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

  # Only declared arguments reach the kept tool, each of its declared type.
  @sensitive ~w(qua_secret_scan lead_doctor ult_session_get ult_sessions_list ult_status lead_roster_status durable_status)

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

        case KeptTools.run(name, args) do
          {:ok, value} -> {:ok, output(unwrap_ok(value))}
          {:error, reason} -> {:error, output(unwrap_error(reason))}
        end
    end
  end

  defp type?("string", value), do: is_binary(value)
  defp type?("integer", value), do: is_integer(value)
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
        case KeptTools.jsonable_with_flag(envelope) do
          {%{"ok" => true, "result" => walked}, true} when is_map(walked) ->
            Map.put(walked, "truncated", true)

          {%{"ok" => true, "result" => walked}, false} when is_map(walked) ->
            walked

          _ ->
            envelope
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

  defp output(value) when is_binary(value),
    do: value |> String.replace_invalid() |> Prompt.truncate(@max_output)

  defp output(value) do
    case Jason.encode(value) do
      {:ok, json} -> Prompt.truncate(json, @max_output)
      {:error, _} -> output(inspect(value))
    end
  end
end
