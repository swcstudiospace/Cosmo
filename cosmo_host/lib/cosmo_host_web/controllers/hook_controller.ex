defmodule CosmoHostWeb.HookController do
  @moduledoc """
  What an operator says in a tracker reaches the linked session (behind
  `CosmoHostWeb.Plugs.WebhookAuth`). Only the accounts named in `:hooks`
  (`:github_actors` logins, `:plane_actors` user ids) are heard, with operator
  authority; with none named, nobody is.

  A comment on a linked GitHub issue or pull request, or Plane issue:

    * `/cosmo approve <call_id>`, `/cosmo deny <call_id>` answer an approval
      that exactly one linked session waits on; call ids repeat between
      sessions, so else name it: `/cosmo approve <session_id> <call_id>`;
    * `/cosmo answer <question_id> <text>` answers a question;
    * `/cosmo resume` revives the given-up linked sessions and resumes the
      halted ones;
    * any other text is an operator input.

  Each comment is acted on once, however often it is delivered. A GitHub issue labelled `cosmo` becomes one intake work order. A redelivery
  changes nothing.
  """

  use CosmoHostWeb, :controller

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Reviver, Warden}
  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.DeskCore
  alias CosmoHost.VendorApi

  @label "cosmo"
  # What the host writes itself (tracker reports, intake acks).
  @marker "<!-- cosmo"
  @max_ask 20_000
  # The comments acted on, in `Scheduler.Store`.
  @handled "hook_comments"

  def github(conn, params) do
    event = conn |> get_req_header("x-github-event") |> List.first()

    if actor?(:github_actors, [get_in(params, ["sender", "login"])]) do
      reply(conn, github_event(event, params))
    else
      reply(conn, {:ignored, "actor not allowed"})
    end
  end

  def plane(conn, params) do
    data = params["data"] || %{}
    actors = [get_in(params, ["activity", "actor", "id"]), data["actor"], data["created_by"]]

    cond do
      conn |> get_req_header("x-plane-event") |> List.first() != "issue_comment" or
          params["action"] not in ["create", "created"] ->
        reply(conn, {:ignored, "event"})

      not actor?(:plane_actors, [Enum.find(actors, &is_binary/1)]) ->
        reply(conn, {:ignored, "actor not allowed"})

      true ->
        reply(conn, plane_comment(data))
    end
  end

  defp actor?(key, [actor]) do
    allowed = :cosmo_host |> Application.get_env(:hooks, []) |> Keyword.get(key, [])
    is_binary(actor) and actor in allowed
  end

  defp github_event("issue_comment", %{"action" => "created"} = params) do
    with %{"comment" => %{"id" => id, "body" => body} = comment, "issue" => issue} <- params,
         %{"repository" => %{"full_name" => repo}} <- params,
         false <- get_in(comment, ["user", "type"]) == "Bot" do
      comment("github:#{repo}##{issue["number"]}", body, "github-comment-#{id}")
    else
      _ -> {:ignored, "comment"}
    end
  end

  defp github_event("issues", %{"action" => action, "issue" => issue} = params)
       when action in ["opened", "labeled"] do
    labels =
      if action == "labeled",
        do: [params["label"]],
        else: issue["labels"] || []

    with true <- Enum.any?(labels, &(&1["name"] == @label)),
         %{"html_url" => url} <- issue do
      ask = String.slice("#{issue["title"]}\n\n#{issue["body"]}", 0, @max_ask)

      {:ok, order} = DeskCore.submit_intake(ask, "github", [url])
      {:ok, "intake #{order["intake_id"]}"}
    else
      _ -> {:ignored, "issue"}
    end
  end

  defp github_event(_event, _params), do: {:ignored, "event"}

  # Plane names the issue by UUID only: its key is asked of Plane.
  defp plane_comment(%{"issue" => issue, "project" => project, "id" => id} = data)
       when is_binary(issue) and is_binary(project) do
    text = data["comment_stripped"] || strip_html(data["comment_html"] || "")

    case plane_key(project, issue) do
      {:ok, key} -> comment("plane:" <> key, text, "plane-comment-#{id}")
      {:error, reason} -> {:error, reason}
    end
  end

  defp plane_comment(_data), do: {:ignored, "comment"}

  defp plane_key(project, issue) do
    case Application.get_env(:cosmo_host, :tracker, [])[:plane] do
      nil ->
        {:error, "the Plane tracker is not configured"}

      config ->
        root =
          Keyword.get(config, :api_url, "https://api.plane.so") <>
            "/api/v1/workspaces/" <>
            encode(config[:workspace]) <> "/projects/" <> encode(project) <> "/"

        with {:ok, %{"identifier" => identifier}} <- plane_get(root, config),
             {:ok, %{"sequence_id" => number}} <-
               plane_get(root <> "work-items/#{encode(issue)}/", config) do
          {:ok, "#{identifier}-#{number}"}
        else
          {:ok, _unexpected} -> {:error, "Plane sent an unexpected reply"}
          {:error, _} = error -> error
        end
    end
  end

  defp encode(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  defp plane_get(url, config) do
    case VendorApi.exchange("Plane", :get, url, {"x-api-key", config[:token]}) do
      {:ok, status, body} when status in 200..299 -> {:ok, body}
      {:ok, status, body} -> {:error, VendorApi.refusal("Plane", status, body)}
      {:error, _} = error -> error
    end
  end

  defp strip_html(html), do: String.replace(html, ~r/<[^>]*>/, " ")

  defp comment(link, body, key) when is_binary(body) do
    text = String.trim(body)

    cond do
      text == "" or String.contains?(body, @marker) ->
        {:ignored, "comment"}

      true ->
        case Agent.find_by_link(link) do
          [] ->
            {:ignored, "no linked session"}

          ids ->
            once(key, fn -> command(String.split(text, ~r/\s+/, parts: 4), text, ids, key) end)
        end
    end
  end

  defp comment(_link, _body, _key), do: {:ignored, "comment"}

  # A redelivery finds other sessions waiting, under the same call ids: it must
  # not act again. A failed one is not recorded, so that it can be sent again.
  defp once(key, fun) do
    store = Store.default()

    :global.trans(
      {{__MODULE__, key}, self()},
      fn ->
        with {:ok, handled} <- store.all(@handled) do
          if Enum.any?(handled, &(&1["key"] == key)),
            do: {:ignored, "already handled"},
            else: handle_once(store, key, fun.())
        end
      end,
      [node()]
    )
  end

  defp handle_once(_store, _key, {:error, _} = error), do: error

  # What was done stands: a redelivery asked for now would do it again.
  defp handle_once(store, key, result) do
    with {:error, reason} <- store.put(@handled, key, %{"key" => key}),
         do: Logger.warning("hooks: #{key} not recorded as handled: #{inspect(reason)}")

    result
  end

  defp command(["/cosmo", verb, call_id], _text, ids, _key) when verb in ["approve", "deny"],
    do: approve(ids, call_id, verb == "approve")

  defp command(["/cosmo", verb, session_id, call_id], _text, ids, _key)
       when verb in ["approve", "deny"],
       do: approve(Enum.filter(ids, &(&1 == session_id)), call_id, verb == "approve")

  defp command(["/cosmo", "answer", question_id | _], text, ids, _key) do
    case String.split(text, ~r/\s+/, parts: 4) do
      [_, _, _, answer] ->
        asked? = fn _id, status -> Enum.any?(status["questions"], &(&1["id"] == question_id)) end

        with {:ok, [id | _]} <- holders(ids, asked?) do
          answer(id, fn ->
            Agent.answer_question(id, question_id, answer, principal: "operator")
          end)
        else
          {:ok, []} -> nothing_waits()
          error -> error
        end

      _ ->
        {:ignored, "no answer given"}
    end
  end

  defp command(["/cosmo", "resume"], _text, ids, _key) do
    stuck? = fn _id, status -> status["state"] == "gave_up" or status["halted"] == true end

    case holders(ids, stuck?) do
      {:ok, []} -> {:ignored, "nothing to resume"}
      {:ok, stuck} -> resume(stuck)
      error -> error
    end
  end

  defp command(["/cosmo" | _], _text, _ids, _key), do: {:ignored, "unknown command"}

  defp command(_words, text, [id | _], key) do
    case Agent.submit(id, text, key: key) do
      {:ok, _input} -> {:ok, "queued for #{id}"}
      {:error, _} = error -> error
    end
  end

  defp approve(ids, call_id, approved) do
    case holders(ids, &waits_on?(&1, &2, call_id)) do
      {:ok, []} ->
        nothing_waits()

      {:ok, [id]} ->
        answer(id, fn -> Agent.answer_approval(id, call_id, approved, principal: "operator") end)

      {:ok, several} ->
        {:ignored,
         "more than one session waits on #{call_id}, name one: " <>
           "/cosmo approve <session_id> #{call_id} (#{Enum.join(several, ", ")})"}

      error ->
        error
    end
  end

  # The sessions `holds?` is true of. Reading a status starts nothing.
  defp holders(ids, holds?) do
    Enum.reduce_while(Enum.reverse(ids), {:ok, []}, fn id, {:ok, found} ->
      case Agent.status(id) do
        {:ok, %{"state" => "unreadable"}} -> {:cont, {:ok, found}}
        {:ok, status} -> {:cont, {:ok, if(holds?.(id, status), do: [id | found], else: found)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # A given-up session's status names no approvals: they are in its journal.
  defp waits_on?(id, %{"state" => "gave_up"}, call_id) do
    with {:ok, records} <- Journal.default().load(id),
         turn when turn != nil <- Reviver.open_turn(records) do
      records
      |> Enum.filter(&(&1["turn"] == turn))
      |> Enum.reduce(false, fn
        %{"kind" => "cancel"}, _ ->
          false

        %{"kind" => "approval", "id" => ^call_id}, _ ->
          true

        %{"kind" => kind, "id" => ^call_id}, _
        when kind in ["approval_answer", "started", "tool_result"] ->
          false

        _record, waits ->
          waits
      end)
    else
      _ -> false
    end
  end

  defp waits_on?(_id, status, call_id),
    do: Enum.any?(status["pending_approvals"], &(&1["id"] == call_id))

  # A given-up session is revived to be answered.
  defp answer(id, fun) do
    result =
      with {:error, :gave_up} <- fun.(),
           {:ok, _pid} <- Warden.revive(id),
           do: fun.()

    case result do
      :ok -> {:ok, "answered #{id}"}
      {:ok, _input} -> {:ok, "answered #{id}"}
      {:error, reason} when reason in [:unknown_call, :unknown_question] -> nothing_waits()
      {:error, _} = error -> error
    end
  end

  defp nothing_waits, do: {:ignored, "nothing waits for this answer"}

  # Each is tried: one that cannot come back does not keep the others down.
  defp resume(ids) do
    results =
      Enum.map(ids, fn id ->
        with {:ok, _pid} <- Warden.revive(id), do: Agent.resume(id)
      end)

    Enum.find(results, {:ok, "resumed #{Enum.join(ids, ", ")}"}, &match?({:error, _}, &1))
  end

  # A failure is a 503, so that the delivery can be sent again.
  defp reply(conn, {:error, reason}),
    do: conn |> put_status(503) |> json(%{ok: false, error: inspect(reason)})

  defp reply(conn, {outcome, text}),
    do: conn |> put_status(202) |> json(%{ok: true, outcome: outcome, result: text})
end
