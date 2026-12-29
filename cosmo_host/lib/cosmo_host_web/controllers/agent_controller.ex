defmodule CosmoHostWeb.AgentController do
  @moduledoc """
  The operator JSON surface of the agent engine (`CosmoHost.Agent`):
  open, list and read sessions, submit input, list and answer approvals,
  answer questions, switch the mode, cancel and revive a given-up session. Mounted behind the operator bearer pipeline; the acting
  principal comes from `conn.assigns`, never from params.

  Refusals are JSON `{"ok": false, "error": ...}`: 400 for a bad
  parameter, 404 for an unknown session, 422 for an engine refusal.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.Agent

  @lanes ~w(steering aside follow_up continuation)
  @modes ~w(execute plan)
  @session_id ~r/\Aagt-[0-9a-f]{16}\z/
  @max_title 200
  @max_content 100_000

  # `revive` is for a session that was given up, which has no status to give.
  plug :require_session when action not in [:create, :index, :approvals, :revive]

  def create(conn, _params) do
    with {:ok, title_opts} <- parse_title_opt(conn.body_params),
         {:ok, provider_opts} <- parse_provider_opt(conn.body_params) do
      open(conn, title_opts ++ provider_opts)
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  defp parse_title_opt(params) do
    case Map.fetch(params, "title") do
      :error ->
        {:ok, []}

      {:ok, title} ->
        if text?(title, @max_title) do
          {:ok, [title: String.trim(title)]}
        else
          {:error, "title must be a non-blank string of at most #{@max_title} characters"}
        end
    end
  end

  defp parse_provider_opt(params) do
    case Map.fetch(params, "provider") do
      :error ->
        {:ok, []}

      {:ok, nil} ->
        {:ok, []}

      {:ok, name} when is_binary(name) ->
        case CosmoHost.Agent.Provider.resolve(name) do
          {:ok, mod} -> {:ok, [provider: mod]}
          {:error, :invalid_provider} -> {:error, "provider must be one of: muse, grokbot"}
        end

      {:ok, _other} ->
        {:error, "provider must be one of: muse, grokbot"}
    end
  end

  def index(conn, _params) do
    json(conn, %{ok: true, sessions: Agent.list()})
  end

  def approvals(conn, _params) do
    {approvals, _gave_up, _stopped} = CosmoHostWeb.Approvals.list()
    json(conn, %{ok: true, approvals: approvals})
  end

  def revive(conn, %{"id" => id}) do
    with true <- Regex.match?(@session_id, id),
         {:ok, _pid} <- CosmoHost.Agent.Warden.revive(id) do
      json(conn, %{ok: true})
    else
      false -> error(conn, 404, "no such session")
      {:error, :not_found} -> error(conn, 404, "no such session")
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def show(conn, _params) do
    json(conn, %{ok: true, session: conn.assigns.session})
  end

  def transcript(conn, %{"id" => id}) do
    case Agent.transcript(id) do
      {:ok, entries} -> json(conn, %{ok: true, entries: entries})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def input(conn, %{"id" => id}) do
    content = conn.body_params["content"]
    lane = Map.get(conn.body_params, "lane", "follow_up")

    cond do
      not text?(content, @max_content) ->
        bad_request(
          conn,
          "content must be a non-blank string of at most #{@max_content} characters"
        )

      lane not in @lanes ->
        bad_request(conn, "lane must be one of: #{Enum.join(@lanes, ", ")}")

      true ->
        case Agent.submit(id, content, lane: lane, source: "operator") do
          {:ok, input_id} ->
            conn |> put_status(202) |> json(%{ok: true, input_id: input_id})

          {:error, reason} ->
            refuse(conn, reason)
        end
    end
  end

  def approval(conn, %{"id" => id, "call_id" => call_id}) do
    case conn.body_params do
      %{"approved" => approved} when is_boolean(approved) ->
        opts = [principal: conn.assigns.principal]

        case Agent.answer_approval(id, call_id, approved, opts) do
          :ok -> json(conn, %{ok: true})
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        bad_request(conn, "approved must be a boolean")
    end
  end

  def mode(conn, %{"id" => id}) do
    case conn.body_params do
      %{"mode" => mode} when mode in @modes ->
        case Agent.set_mode(id, mode, principal: conn.assigns.principal) do
          :ok -> json(conn, %{ok: true})
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        bad_request(conn, "mode must be one of: #{Enum.join(@modes, ", ")}")
    end
  end

  def question(conn, %{"id" => id, "qid" => qid}) do
    answer = conn.body_params["answer"]

    if text?(answer, @max_content) do
      case Agent.answer_question(id, qid, answer, principal: conn.assigns.principal) do
        {:ok, input_id} ->
          conn |> put_status(202) |> json(%{ok: true, input_id: input_id})

        {:error, :unknown_question} ->
          error(conn, 404, "no such question")

        {:error, reason} ->
          refuse(conn, reason)
      end
    else
      bad_request(conn, "answer must be a non-blank string of at most #{@max_content} characters")
    end
  end

  def cancel(conn, %{"id" => id}) do
    case Agent.cancel(id) do
      :ok -> json(conn, %{ok: true})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  # ------------------------------------------------------------------

  defp open(conn, opts) do
    case conn.assigns[:principal] do
      principal when is_binary(principal) and principal != "" ->
        case Agent.open_session([owner: principal] ++ opts) do
          {:ok, id} -> conn |> put_status(201) |> json(%{ok: true, session_id: id})
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        refuse(conn, :operator_only)
    end
  end

  # A malformed id never reaches the engine; an unknown one is 404
  # for every per-session route.
  defp require_session(conn, _opts) do
    with id when is_binary(id) <- conn.path_params["id"],
         true <- Regex.match?(@session_id, id),
         {:ok, status} <- Agent.status(id) do
      assign(conn, :session, status)
    else
      {:error, :not_found} -> conn |> error(404, "no such session") |> halt()
      {:error, reason} -> conn |> refuse(reason) |> halt()
      _ -> conn |> error(404, "no such session") |> halt()
    end
  end

  defp text?(value, max) do
    is_binary(value) and String.valid?(value) and String.length(value) <= max and
      String.trim(value) != ""
  end

  defp bad_request(conn, message), do: error(conn, 400, message)

  defp refuse(conn, :not_found), do: error(conn, 404, "not found")

  defp refuse(conn, reason) do
    message = if is_binary(reason), do: reason, else: inspect(reason)
    error(conn, 422, message)
  end

  defp error(conn, status, message) do
    conn |> put_status(status) |> json(%{ok: false, error: message})
  end
end
