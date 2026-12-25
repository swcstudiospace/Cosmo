defmodule CosmoHost.Agent.Tools.Plan do
  @moduledoc """
  `plan_write` and `plan_read`: the session's step list, journalled so it
  survives restarts and shown to the operator.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Tools

  @statuses ["pending", "in_progress", "done"]
  @max_items 100
  @max_step 500

  @spec tools() :: [Tools.tool()]
  def tools do
    item = %{
      "type" => "object",
      "properties" => %{
        "step" => %{"type" => "string"},
        "status" => %{"type" => "string", "enum" => @statuses}
      },
      "required" => ["step", "status"]
    }

    [
      %{
        tool("plan_write", "write", &write/2)
        | required: ["items"],
          description: "Replace the session's plan: every step with its status.",
          schema: %{
            "type" => "object",
            "properties" => %{"items" => %{"type" => "array", "items" => item}},
            "required" => ["items"]
          }
      },
      tool("plan_read", "read", &read/2)
    ]
  end

  defp tool(name, class, run) do
    %{
      name: name,
      class: class,
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "Read the session's plan.",
      schema: %{"type" => "object", "properties" => %{}},
      timeout_ms: 60_000,
      run: run
    }
  end

  defp write(%{"items" => items}, context)
       when is_list(items) and length(items) <= @max_items do
    if Enum.all?(items, &item?/1) do
      items = Enum.map(items, &Map.take(&1, ["step", "status"]))

      case Agent.write_plan(context.session_id, items) do
        :ok -> {:ok, "plan saved: #{length(items)} step(s)"}
        {:error, reason} -> {:error, "plan not saved: #{inspect(reason)}"}
      end
    else
      invalid()
    end
  end

  defp write(_args, _context), do: invalid()

  defp invalid do
    {:error,
     "items must be at most #{@max_items} objects with a step of at most #{@max_step} bytes " <>
       "and a status of #{Enum.join(@statuses, ", ")}"}
  end

  defp item?(%{"step" => step, "status" => status}),
    do: is_binary(step) and step != "" and byte_size(step) <= @max_step and status in @statuses

  defp item?(_item), do: false

  defp read(_args, context) do
    case Agent.status(context.session_id) do
      {:ok, %{"plan" => []}} -> {:ok, "there is no plan yet"}
      {:ok, %{"plan" => items}} -> {:ok, Jason.encode!(items)}
      {:error, reason} -> {:error, "plan unavailable: #{inspect(reason)}"}
    end
  end
end
