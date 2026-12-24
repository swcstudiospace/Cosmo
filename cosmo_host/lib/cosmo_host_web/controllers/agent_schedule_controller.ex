defmodule CosmoHostWeb.AgentScheduleController do
  @moduledoc """
  The operator JSON surface of agent schedules
  (`CosmoHost.Agent.Scheduler`) and session goals (`CosmoHost.Agent.Goals`).
  Mounted behind the operator bearer pipeline.

  Refusals are JSON `{"ok": false, "error": ...}`: 400 for a bad or unknown
  parameter, 404 for an unknown session, schedule or goal, 422 for a refusal
  and 503 when the store is unavailable.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.Agent.{Goals, Scheduler}

  @session_id ~r/\Aagt-[0-9a-f]{16}\z/
  @schedule_id ~r/\Asch-[0-9a-f]{16}\z/
  @min_every_s 60
  @max_every_s 31_536_000
  @max_prompt 16_000
  @max_goal 4_000
  @max_turns 100
  # How far in the past a one-shot may lie (clock skew of the caller).
  @past_grace_s 60

  def index(conn, _params) do
    case conn.query_params do
      params when map_size(params) == 0 ->
        schedules(conn, nil)

      %{"session_id" => id} = params when map_size(params) == 1 and is_binary(id) ->
        if id =~ @session_id,
          do: schedules(conn, id),
          else: bad_request(conn, "session_id is malformed")

      _ ->
        bad_request(conn, "only session_id may be given")
    end
  end

  def create(conn, _params) do
    body = conn.body_params

    with :ok <- only(body, ~w(session_id prompt every_seconds at)),
         {:ok, session_id} <- session_id(body["session_id"]),
         {:ok, prompt} <- text(body["prompt"], "prompt", @max_prompt),
         {:ok, spec} <- spec(body) do
      case Scheduler.add(session_id, spec, prompt) do
        {:ok, schedule} -> conn |> put_status(201) |> json(%{ok: true, schedule: schedule})
        {:error, reason} -> refuse(conn, reason)
      end
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  def delete(conn, %{"id" => id}) do
    case with_schedule(id, &Scheduler.remove/1) do
      :ok -> json(conn, %{ok: true})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def pause(conn, %{"id" => id}), do: changed(conn, with_schedule(id, &Scheduler.pause/1))
  def resume(conn, %{"id" => id}), do: changed(conn, with_schedule(id, &Scheduler.resume/1))

  def set_goal(conn, %{"id" => id}) do
    body = conn.body_params
    max_turns = Map.get(body, "max_turns", 20)

    with :ok <- only(body, ~w(goal max_turns)),
         {:ok, goal} <- text(body["goal"], "goal", @max_goal),
         :ok <- turns(max_turns) do
      case with_session(id, &Goals.set(&1, goal, max_turns: max_turns)) do
        {:ok, goal} -> json(conn, %{ok: true, goal: goal})
        {:error, reason} -> refuse(conn, reason)
      end
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  def show_goal(conn, %{"id" => id}) do
    case with_session(id, &Goals.get/1) do
      {:ok, goal} -> json(conn, %{ok: true, goal: goal})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def clear_goal(conn, %{"id" => id}) do
    case with_session(id, &Goals.clear/1) do
      :ok -> json(conn, %{ok: true})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  defp schedules(conn, session_id) do
    case Scheduler.list(session_id) do
      {:ok, schedules} -> json(conn, %{ok: true, schedules: schedules})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  defp changed(conn, {:ok, schedule}), do: json(conn, %{ok: true, schedule: schedule})
  defp changed(conn, {:error, reason}), do: refuse(conn, reason)

  defp with_schedule(id, fun),
    do: if(id =~ @schedule_id, do: fun.(id), else: {:error, :not_found})

  defp with_session(id, fun),
    do: if(id =~ @session_id, do: fun.(id), else: {:error, :unknown_session})

  defp only(body, allowed) do
    case Map.keys(body) -- allowed do
      [] -> :ok
      unknown -> {:error, "unknown parameters: " <> Enum.join(Enum.sort(unknown), ", ")}
    end
  end

  defp session_id(id) do
    if is_binary(id) and id =~ @session_id,
      do: {:ok, id},
      else: {:error, "session_id is missing or malformed"}
  end

  defp text(value, name, max) do
    if is_binary(value) and String.trim(value) != "" and byte_size(value) <= max,
      do: {:ok, value},
      else: {:error, "#{name} must be a non-blank string of at most #{max} bytes"}
  end

  defp turns(n) when is_integer(n) and n >= 1 and n <= @max_turns, do: :ok
  defp turns(_n), do: {:error, "max_turns must be an integer from 1 to #{@max_turns}"}

  defp spec(%{"every_seconds" => _, "at" => _}),
    do: {:error, "give either every_seconds or at, not both"}

  defp spec(%{"every_seconds" => s})
       when is_integer(s) and s >= @min_every_s and s <= @max_every_s,
       do: {:ok, {:every, s * 1000}}

  defp spec(%{"every_seconds" => _}),
    do: {:error, "every_seconds must be an integer from #{@min_every_s} to #{@max_every_s}"}

  defp spec(%{"at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, time, 0} ->
        if DateTime.diff(DateTime.utc_now(), time) <= @past_grace_s,
          do: {:ok, {:at, time}},
          else: {:error, "at is in the past"}

      _ ->
        {:error, "at must be an ISO 8601 UTC time"}
    end
  end

  defp spec(%{"at" => _}), do: {:error, "at must be an ISO 8601 UTC time"}
  defp spec(_body), do: {:error, "every_seconds or at is required"}

  defp bad_request(conn, message),
    do: conn |> put_status(400) |> json(%{ok: false, error: message})

  defp refuse(conn, reason) do
    {status, message} =
      case reason do
        :unknown_session -> {404, "unknown session"}
        :not_found -> {404, "not found"}
        :unavailable -> {503, "the store is unavailable"}
        {:store, _} -> {503, "the store is unavailable"}
        other when is_atom(other) -> {422, Atom.to_string(other)}
        _ -> {422, "refused"}
      end

    conn |> put_status(status) |> json(%{ok: false, error: message})
  end
end
