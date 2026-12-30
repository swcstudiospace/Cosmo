defmodule CosmoHost.Tracker do
  @moduledoc """
  A tracker the host reports session progress to, and the report itself. A
  report names the session, its state, what it waits on (tool names and
  questions, scrubbed) and how to resume it: never arguments or transcript.
  """

  alias CosmoHost.Agent.Redact

  @typedoc "A journalled work link: `\"system\"` and `\"key\"` at least."
  @type link :: %{String.t() => String.t()}

  @doc "Write `view`, a session's status, to the linked item. Repeating a call changes nothing."
  @callback upsert(link(), view :: map(), config :: keyword()) :: :ok | {:error, String.t()}

  @adapters %{github: __MODULE__.GitHub, plane: __MODULE__.Plane}
  @blocked ["awaiting_approval", "held", "gave_up"]

  @doc "The configured trackers by link system. Empty when `:tracker` is not configured."
  @spec configured() :: %{String.t() => {module(), keyword()}}
  def configured do
    for {system, config} <- Application.get_env(:cosmo_host, :tracker, []), into: %{} do
      {Atom.to_string(system), {Map.fetch!(@adapters, system), config}}
    end
  end

  @doc "Whether the session waits for someone or for something before it goes on."
  @spec blocked?(map()) :: boolean()
  def blocked?(view) do
    view["state"] in @blocked or view["halted"] == true or
      view["questions"] not in [nil, []] or failed?(view)
  end

  @doc "The state as written to a tracker."
  @spec state_text(map()) :: String.t()
  def state_text(view) do
    halted = if view["halted"] == true, do: ", halted", else: ""
    blocked = if blocked?(view), do: " (blocked)", else: ""
    view["state"] <> halted <> blocked
  end

  @doc "Whether the last turn completed and nothing is left to do."
  @spec completed?(map()) :: boolean()
  def completed?(view),
    do: view["state"] == "idle" and view["last_reason"] == "text_response" and not blocked?(view)

  @doc "The report's lines, in Markdown code spans where the text is not the host's own."
  @spec lines(map()) :: [String.t()]
  def lines(view) do
    id = view["id"]

    approvals =
      for call <- view["pending_approvals"] || [] do
        "Waiting for approval of #{quoted(call["name"])} (call #{quoted(call["id"])}): " <>
          "POST /agent/sessions/#{id}/approvals/#{call["id"] |> to_string() |> URI.encode()}"
      end

    questions =
      for question <- view["questions"] || [] do
        "Question #{quoted(question["id"])}: #{quoted(question["question"])}"
      end

    reason =
      if view["last_reason"],
        do: ["Last turn ended: #{quoted(view["last_reason"])}"],
        else: []

    ["Session #{id}: #{state_text(view)}"] ++
      approvals ++ questions ++ reason ++ ["Resume: POST /agent/sessions/#{id}/revive"]
  end

  defp failed?(view),
    do: view["state"] == "idle" and view["last_reason"] not in [nil, "text_response"]

  # One scrubbed line that can neither mention anyone nor leave its code span.
  defp quoted(value) do
    text =
      value
      |> to_string()
      |> Redact.scrub()
      |> String.replace(~r/[\s`]+/u, " ")
      |> String.slice(0, 200)

    "`" <> text <> "`"
  end
end
