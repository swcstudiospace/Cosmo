defmodule CosmoHostWeb.ChatLive do
  @moduledoc """
  The console's chat at `/console/chat`: many chats, each one agent session
  under the same id, with a transcript, a composer with slash commands and the
  "Customize" view of the plugins.

  Everything goes through `CosmoHost.Agent` and `CosmoHost.Chat`; the page
  holds no agent state beyond what it reads. It sits behind operator
  authentication, so it always acts as the `operator` principal.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ChatComponents

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Provider, Warden, Workspace}
  alias CosmoHost.Chat
  alias CosmoHost.Chat.{Commands, Plugins, Transcript}

  @principal "operator"
  @tick_ms 15_000
  # Events of one turn come in bursts: they are read once.
  @reload_ms 30
  @busy_states ~w(running planning awaiting_approval held)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Chat.subscribe()
      Agent.subscribe_turns()
      Agent.subscribe_writes()
      Process.send_after(self(), :tick, @tick_ms)
    end

    # "default" stands for a configured provider that has no name of its own:
    # naming another one would pass it by.
    default = Provider.name(Provider.default())
    providers = [{"Muse", "muse"}, {"GrokBot", "grokbot"}]
    providers = if default, do: providers, else: [{"Default", "default"} | providers]
    default = default || "default"
    workspace = Workspace.root()

    {:ok,
     socket
     |> stream_configure(:items, dom_id: &dom_id(&1.chat_id, &1.id))
     |> stream(:items, [])
     |> assign(
       page_title: "Chat · Cosmo",
       view: :chat,
       chats: [],
       chat: nil,
       status: nil,
       statuses: %{},
       # Statuses of stopped sessions, so a refresh does not reload their journals.
       stopped: %{},
       # Chats whose status is to be read again.
       dirty: MapSet.new(),
       subscribed: MapSet.new(),
       rows: [],
       # What the sidebar's relative times count from.
       now: DateTime.utc_now(),
       # Scanned on each navigation.
       plugins: [],
       catalog: [],
       providers: providers,
       default_provider: default,
       provider: default,
       mode: "execute",
       workspace: workspace && Path.basename(workspace),
       draft: "",
       # Unsent text by chat id (nil: the New chat page), and whose the composer holds.
       drafts: %{},
       draft_key: :unset,
       suggestions: [],
       query: "",
       renaming: nil,
       show_archived: false,
       pending: %{},
       hashes: %{},
       reload_scheduled: false,
       reload_open: false
     )
     |> load_chats()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case {socket.assigns.live_action, params} do
      {:new, _params} ->
        {:noreply, socket |> assign(:mode, "execute") |> open(nil, :chat)}

      {:show, %{"id" => id}} ->
        case Chat.get(id) do
          {:ok, chat} ->
            {:noreply, open(socket, chat, :chat)}

          {:error, _reason} ->
            {:noreply,
             socket |> put_flash(:error, "chat not found") |> push_patch(to: ~p"/console/chat")}
        end

      {:plugins, params} ->
        chat =
          case Chat.get(params["chat"]) do
            {:ok, chat} -> chat
            {:error, _reason} -> nil
          end

        {:noreply, open(socket, chat, :plugins)}
    end
  end

  @impl true
  def handle_info({:agent_event, id, _entry}, socket),
    do: {:noreply, schedule_reload(socket, id)}

  # A turn ended, or a stopped session was written: its cached status is old.
  def handle_info({:agent_turn, id, _summary}, socket), do: {:noreply, changed(socket, id)}
  def handle_info({:agent_written, id}, socket), do: {:noreply, changed(socket, id)}

  def handle_info(:reload, socket) do
    %{reload_open: open?, dirty: dirty, chats: chats} = socket.assigns
    ids = for %{id: id} <- chats, MapSet.member?(dirty, id), do: id

    socket =
      socket
      |> assign(reload_scheduled: false, reload_open: false, dirty: MapSet.new())
      |> refresh_statuses(ids)

    socket = if open?, do: load_open(socket, false), else: socket
    {:noreply, put_rows(socket)}
  end

  # Every write of the chat store ends here, a plugin toggle of any tab included.
  def handle_info({:chats_changed}, socket) do
    socket = socket |> load_chats() |> put_catalog()

    if socket.assigns.view == :plugins do
      chat = socket.assigns.chat

      send_update(CosmoHostWeb.ChatPluginsComponent, id: "cc-plugins", chat_id: chat && chat.id)
    end

    {:noreply, socket}
  end

  # Only a session at work changes without an event or a write to tell of it.
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_ms)
    %{chats: chats, statuses: statuses} = socket.assigns

    ids =
      for %{id: id} <- chats,
          Agent.whereis(id) != nil or statuses[id]["state"] in @busy_states,
          do: id

    socket = assign(socket, :now, DateTime.utc_now())
    {:noreply, socket |> refresh_statuses(ids) |> put_rows()}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", %{"q" => query}, socket) when is_binary(query),
    do: {:noreply, assign(socket, :query, query)}

  def handle_event("compose", %{"content" => content} = params, socket)
      when is_binary(content) do
    # Typing and form recovery carry the select's value too: only a change of
    # the select itself is a choice.
    socket =
      if params["_target"] == ["provider"],
        do: elem(choose_provider(socket, params["provider"]), 1),
        else: socket

    {:noreply, put_draft(socket, content)}
  end

  def handle_event("send", %{"content" => content} = params, socket) when is_binary(content) do
    case socket |> put_draft(content) |> choose_provider(params["provider"]) do
      {:ok, socket} -> {:noreply, send_draft(socket, content)}
      # Not to the provider the operator turned away from.
      {:error, socket} -> {:noreply, socket}
    end
  end

  def handle_event(event, _params, socket) when event in ~w(stop retry pause resume) do
    {_result, socket} = session_action(socket, String.to_existing_atom(event))
    {:noreply, socket}
  end

  def handle_event("approval", %{"call_id" => call_id, "decision" => decision}, socket)
      when decision in ["approve", "deny"] do
    with %{id: id} <- socket.assigns.chat,
         true <- listed?(socket.assigns.status, "pending_approvals", call_id) do
      result = Agent.answer_approval(id, call_id, decision == "approve", principal: @principal)
      {_result, socket} = done(socket, decision, result)
      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("answer", %{"question_id" => question_id, "answer" => answer}, socket)
      when is_binary(answer) do
    with %{id: id} <- socket.assigns.chat,
         true <- listed?(socket.assigns.status, "questions", question_id) do
      result = Agent.answer_question(id, question_id, answer, principal: @principal)
      {_result, socket} = done(socket, "answer", result)
      {:noreply, socket}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle_mode", _params, socket) do
    mode = if shown_mode(socket.assigns) == "plan", do: "execute", else: "plan"
    {_result, socket} = set_mode(socket, mode)
    {:noreply, socket}
  end

  def handle_event(event, %{"id" => id}, socket)
      when event in ~w(pin unpin archive unarchive) do
    {_result, socket} = change_chat(socket, id, flag(event))
    {:noreply, socket}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    {_result, socket} = delete_chat(socket, id)
    {:noreply, socket}
  end

  def handle_event("rename_start", %{"id" => id}, socket) do
    if Chat.valid_id?(id),
      do: {:noreply, assign(socket, :renaming, id)},
      else: {:noreply, socket}
  end

  def handle_event("rename", %{"chat_id" => id, "title" => title}, socket)
      when is_binary(title) do
    case rename(socket, id, title) do
      {:ok, socket} -> {:noreply, assign(socket, :renaming, nil)}
      {:error, socket} -> {:noreply, socket}
    end
  end

  def handle_event("rename_cancel", _params, socket),
    do: {:noreply, assign(socket, :renaming, nil)}

  def handle_event("toggle_archived", _params, socket),
    do: {:noreply, update(socket, :show_archived, &(not &1))}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        activity: Transcript.activity(assigns.status),
        shown_pending: shown_pending(assigns),
        shown_provider: shown_provider(assigns),
        shown_mode: shown_mode(assigns),
        plugins_path: plugins_path(assigns.chat)
      )

    assigns =
      assign(assigns, :empty, map_size(assigns.hashes) == 0 and assigns.shown_pending == [])

    ~H"""
    <.sidebar
      rows={@rows}
      active_id={@chat && @chat.id}
      view={@view}
      query={@query}
      renaming={@renaming}
      show_archived={@show_archived}
      now={@now}
    />
    <main class={["cc-main", @view == :chat && @empty && "cc-main-empty"]}>
      <.topbar
        title={title(@view, @chat, @status)}
        activity={if @view == :plugins, do: :new, else: @activity}
      />
      <%= if @view == :plugins do %>
        <.live_component
          module={CosmoHostWeb.ChatPluginsComponent}
          id="cc-plugins"
          chat_id={@chat && @chat.id}
          plugins={@plugins}
        />
      <% else %>
        <div id="cc-transcript" class="cc-transcript" phx-hook="CcScroll">
          <div id="cc-items" class="cc-items" phx-update="stream">
            <.item :for={{dom_id, item} <- @streams.items} id={dom_id} item={item} />
          </div>
          <.pending pending={@shown_pending} />
          <.plan plan={@status && @status["plan"]} />
          <.approvals approvals={@status && @status["pending_approvals"]} />
          <.questions questions={@status && @status["questions"]} />
          <.thinking activity={@activity} reason={@status && @status["held_reason"]} />
        </div>
        <h2 :if={@empty} class="cc-greeting">What should we build?</h2>
        <div :if={@status && @status["state"] == "gave_up"} class="cc-composer-wrap cc-actions">
          <button type="button" class="cc-btn cc-btn-primary" phx-click="resume">Resume</button>
        </div>
        <.composer
          draft={@draft}
          suggestions={@suggestions}
          running={@activity in [:running, :planning, :awaiting_approval]}
          provider={@shown_provider}
          providers={@providers}
          mode={@shown_mode}
          workspace={@workspace}
          plugins_path={@plugins_path}
          disabled_reason={disabled_reason(@chat, @status)}
        />
        <.empty_pills :if={@empty} plugins_path={@plugins_path} />
      <% end %>
    </main>
    """
  end

  # -- loading --------------------------------------------------------------

  defp open(socket, chat, view) do
    socket =
      socket
      |> assign(chat: chat, view: view, status: nil, renaming: nil, suggestions: [])
      |> assign(:plugins, Plugins.list())
      |> restore_draft(chat && chat.id)
      |> subscribe(if(chat, do: [chat.id], else: []))
      |> put_catalog()

    socket |> load_open(true) |> put_rows()
  end

  defp load_chats(socket) do
    known = MapSet.new(socket.assigns.chats, & &1.id)
    chats = Chat.list()
    added = for %{id: id} <- chats, not MapSet.member?(known, id), do: id

    socket =
      socket
      |> assign(:chats, chats)
      |> subscribe(Enum.map(chats, & &1.id))
      |> refresh_statuses(added)

    case socket.assigns.chat do
      nil ->
        put_rows(socket)

      %{id: id} ->
        case Enum.find(chats, &(&1.id == id)) do
          nil ->
            socket |> assign(:chat, nil) |> put_rows() |> push_patch(to: ~p"/console/chat")

          chat ->
            socket |> assign(:chat, chat) |> put_rows()
        end
    end
  end

  defp subscribe(socket, ids) do
    if connected?(socket) do
      subscribed =
        Enum.reduce(ids, socket.assigns.subscribed, fn id, subscribed ->
          if not MapSet.member?(subscribed, id), do: Agent.subscribe(id)
          MapSet.put(subscribed, id)
        end)

      assign(socket, :subscribed, subscribed)
    else
      socket
    end
  end

  # Reads the named chats' sessions. The static render shows the sidebar
  # without them: it would load every journal for a page about to be replaced.
  defp refresh_statuses(socket, []), do: socket

  defp refresh_statuses(socket, ids) do
    if connected?(socket) do
      %{statuses: statuses, stopped: stopped} = socket.assigns
      {read, read_stopped} = Agent.statuses_cached(ids, stopped)

      assign(socket,
        statuses: statuses |> Map.drop(ids) |> Map.merge(Map.new(read, &{&1["id"], &1})),
        stopped: stopped |> Map.drop(ids) |> Map.merge(read_stopped)
      )
    else
      socket
    end
  end

  # Reads the open chat's session. A read that fails for the moment keeps what
  # is shown.
  defp load_open(%{assigns: %{view: :chat, chat: %{id: id}}} = socket, reset?) do
    case Agent.status(id) do
      {:ok, status} ->
        socket =
          socket
          |> assign(:status, status)
          |> update(:statuses, &Map.put(&1, id, status))

        case Agent.transcript(id) do
          {:ok, entries} ->
            # The chat is part of each DOM id, so that nothing the page keeps of
            # an element (an opened tool block) passes to another chat's.
            items = entries |> Transcript.items() |> Enum.map(&Map.put(&1, :chat_id, id))
            socket |> put_items(items, reset?) |> settle_pending(id, items, status)

          {:error, _reason} ->
            if reset?, do: put_items(socket, [], true), else: socket
        end

      {:error, :not_found} ->
        socket |> assign(:status, nil) |> put_items([], reset?)

      {:error, _reason} ->
        if reset?, do: put_items(socket, [], true), else: socket
    end
  end

  defp load_open(%{assigns: %{chat: %{id: id}}} = socket, reset?) do
    socket = assign(socket, :status, socket.assigns.statuses[id])
    put_items(socket, [], reset?)
  end

  defp load_open(socket, reset?),
    do: socket |> assign(:status, nil) |> put_items([], reset?)

  # Only new and changed items are sent to the page.
  defp put_items(socket, items, true) do
    socket
    |> assign(:hashes, hashes(items))
    |> stream(:items, items, reset: true)
  end

  defp put_items(socket, items, false) do
    old = socket.assigns.hashes
    new = hashes(items)

    socket =
      Enum.reduce(old, socket, fn {id, _hash}, socket ->
        if is_map_key(new, id),
          do: socket,
          else: stream_delete_by_dom_id(socket, :items, id)
      end)

    items
    |> Enum.with_index()
    |> Enum.reduce(socket, fn {item, at}, socket ->
      id = dom_id(item.chat_id, item.id)

      case old do
        %{^id => hash} ->
          if hash == new[id], do: socket, else: stream_insert(socket, :items, item)

        _ ->
          stream_insert(socket, :items, item, at: at)
      end
    end)
    |> assign(:hashes, new)
  end

  # By DOM id, which is what a removed item is deleted by.
  defp hashes(items),
    do: Map.new(items, &{dom_id(&1.chat_id, &1.id), :erlang.phash2(&1)})

  # A sent input is "queued" until the transcript holds it, or it is gone.
  defp settle_pending(socket, id, items, status) do
    case socket.assigns.pending do
      %{^id => pending} ->
        left =
          if status["state"] == "idle" and status["queued"] == 0 do
            []
          else
            seen = MapSet.new(for %{kind: :user, input_id: input_id} <- items, do: input_id)
            Enum.reject(pending, &MapSet.member?(seen, &1.input_id))
          end

        update(socket, :pending, &Map.put(&1, id, left))

      _ ->
        socket
    end
  end

  defp schedule_reload(socket, id) do
    socket =
      socket
      |> update(:dirty, &MapSet.put(&1, id))
      |> update(:reload_open, &(&1 or open?(socket, id)))

    if socket.assigns.reload_scheduled do
      socket
    else
      Process.send_after(self(), :reload, @reload_ms)
      assign(socket, :reload_scheduled, true)
    end
  end

  # A session that is no chat of this page changes nothing it shows.
  defp changed(socket, id) do
    socket = update(socket, :stopped, &Map.delete(&1, id))

    if MapSet.member?(socket.assigns.subscribed, id),
      do: schedule_reload(socket, id),
      else: socket
  end

  defp open?(%{assigns: %{chat: %{id: id}}}, id), do: true
  defp open?(_socket, _id), do: false

  defp put_rows(socket) do
    rows =
      socket.assigns.chats
      |> Enum.map(&row(&1, socket.assigns.statuses[&1.id]))
      |> Enum.sort_by(& &1.at, {:desc, DateTime})

    assign(socket, :rows, rows)
  end

  defp row(chat, status) do
    %{
      id: chat.id,
      title: chat.title || (status && status["title"]) || "New chat",
      sub: status && status["provider"],
      activity: Transcript.activity(status),
      at: updated_at(status) || chat.updated_at,
      pinned: chat.pinned,
      archived: chat.archived
    }
  end

  defp updated_at(%{"updated_at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, time, _offset} -> time
      {:error, _reason} -> nil
    end
  end

  defp updated_at(_status), do: nil

  defp put_catalog(socket),
    do: assign(socket, :catalog, Commands.catalog(enabled_plugins(socket)))

  defp enabled_plugins(%{assigns: %{plugins: plugins, chat: chat}}) do
    overrides = if chat, do: chat.plugins, else: %{}
    Plugins.enabled(plugins, Chat.plugin_defaults(), overrides)
  end

  # -- composer -------------------------------------------------------------

  defp put_draft(socket, draft) do
    socket
    |> assign(draft: draft, suggestions: Commands.suggest(socket.assigns.catalog, draft))
    |> update(:drafts, &Map.put(&1, socket.assigns.draft_key, draft))
  end

  defp reset_composer(socket) do
    socket
    |> assign(draft: "", suggestions: [])
    |> update(:drafts, &Map.delete(&1, socket.assigns.draft_key))
    |> push_event("composer:reset", %{})
  end

  # The textarea is reused across chats and keeps what was typed into it: on a
  # switch it is told what the chat it now belongs to holds.
  defp restore_draft(%{assigns: %{draft_key: key}} = socket, key), do: socket

  defp restore_draft(socket, key) do
    draft = Map.get(socket.assigns.drafts, key, "")

    socket =
      if socket.assigns.draft_key == :unset,
        do: socket,
        else: push_event(socket, "composer:set", %{content: draft})

    assign(socket, draft_key: key, draft: draft)
  end

  defp known_provider?(socket, name),
    do: Enum.any?(socket.assigns.providers, fn {_label, value} -> value == name end)

  # Only a choice that differs from what is shown is a change.
  defp choose_provider(socket, name) do
    cond do
      name == shown_provider(socket.assigns) or not known_provider?(socket, name) ->
        {:ok, socket}

      socket.assigns.chat == nil ->
        {:ok, assign(socket, :provider, name)}

      name == "default" ->
        {:ok, socket}

      true ->
        result = Agent.set_provider(socket.assigns.chat.id, name, principal: @principal)
        done(socket, "switch provider", result)
    end
  end

  defp send_draft(socket, content) do
    case Commands.parse(content, socket.assigns.catalog) do
      :blank ->
        socket

      {:message, text} ->
        submit(socket, text, content, nil)

      {:invoke, command, args} ->
        case Commands.expand(command, args, enabled_plugins(socket)) do
          # The plugin's instructions are not the operator's words.
          {:ok, expanded} -> submit(socket, expanded, content, String.trim(content))
          {:error, reason} -> put_flash(socket, :error, reason)
        end

      {:unknown, token} ->
        put_flash(socket, :error, "Unknown command /#{token}")

      {:builtin, action, args} ->
        case builtin(socket, action, String.trim(args)) do
          {:ok, socket} -> reset_composer(socket)
          {:error, socket} -> socket
        end
    end
  end

  # Sends `content` to the open chat, or to a new one. `typed` is what the
  # operator wrote, shown while the input is queued; `original` is passed to the
  # engine when `content` is not what was typed.
  defp submit(%{assigns: %{chat: nil}} = socket, content, typed, original) do
    title = Transcript.title(content)

    with {:ok, opts} <- provider_opts(socket.assigns.provider),
         {:ok, id} <- Agent.open_session([owner: @principal, title: title] ++ opts),
         {:ok, _chat} <- Chat.create(id, title: title) do
      socket = subscribe(socket, [id])

      result =
        with :ok <- start_mode(id, socket.assigns.mode), do: deliver(id, content, original)

      # The chat exists now: a refused input is sent again there, not into another.
      socket =
        case result do
          {:ok, input_id} -> sent(socket, id, input_id, typed)
          {:error, reason} -> socket |> failed("send", reason) |> carry_draft(id, typed)
        end

      push_patch(socket, to: ~p"/console/chat/#{id}")
    else
      {:error, reason} -> failed(socket, "send", reason)
    end
  end

  defp submit(%{assigns: %{chat: %{id: id}}} = socket, content, typed, original) do
    case deliver(id, content, original) do
      {:ok, input_id} ->
        socket |> sent(id, input_id, typed) |> load_open(false) |> put_rows()

      {:error, reason} ->
        failed(socket, "send", reason)
    end
  end

  defp deliver(id, content, original),
    do: Agent.submit(id, content, lane: "follow_up", source: @principal, original: original)

  # A refused first message goes with the composer to the chat made for it.
  defp carry_draft(socket, id, typed) do
    socket
    |> assign(draft: "", suggestions: [])
    |> update(:drafts, &(&1 |> Map.delete(nil) |> Map.put(id, typed)))
  end

  defp sent(socket, id, input_id, typed) do
    entry = %{input_id: input_id, text: String.trim(typed)}

    socket
    |> clear_flash()
    |> reset_composer()
    |> update(:pending, fn pending -> Map.update(pending, id, [entry], &(&1 ++ [entry])) end)
  end

  defp provider_opts("default"), do: {:ok, []}

  defp provider_opts(name) do
    with {:ok, module} <- Provider.resolve(name), do: {:ok, [provider: module]}
  end

  defp start_mode(id, "plan"), do: Agent.set_mode(id, "plan", principal: @principal)
  defp start_mode(_id, _execute), do: :ok

  # -- commands and actions -------------------------------------------------

  defp builtin(socket, :new, _args),
    do: {:ok, socket |> clear_flash() |> push_patch(to: ~p"/console/chat")}

  defp builtin(socket, :plugins, _args),
    do: {:ok, socket |> clear_flash() |> push_patch(to: plugins_path(socket.assigns.chat))}

  defp builtin(socket, :help, _args) do
    tokens = Enum.map_join(socket.assigns.catalog, " ", &("/" <> &1.token))
    {:ok, put_flash(socket, :info, "Commands: " <> tokens)}
  end

  defp builtin(socket, mode, _args) when mode in [:plan, :execute],
    do: set_mode(socket, Atom.to_string(mode))

  defp builtin(socket, :provider, name) do
    if known_provider?(socket, name) do
      choose_provider(socket, name)
    else
      names = Enum.map_join(socket.assigns.providers, ", ", &elem(&1, 1))
      {:error, put_flash(socket, :error, "usage: /provider #{names}")}
    end
  end

  defp builtin(%{assigns: %{chat: nil}} = socket, action, _args),
    do: {:error, put_flash(socket, :error, "/#{action} needs an open chat")}

  defp builtin(%{assigns: %{chat: %{id: id}}} = socket, :rename, ""),
    do: {:ok, assign(socket, :renaming, id)}

  defp builtin(socket, :rename, title), do: rename(socket, socket.assigns.chat.id, title)

  defp builtin(socket, action, _args) when action in [:pin, :unpin, :archive],
    do: change_chat(socket, socket.assigns.chat.id, flag(Atom.to_string(action)))

  # The row menu asks in the browser; a typed command has to say so itself.
  defp builtin(socket, :delete, "confirm"), do: delete_chat(socket, socket.assigns.chat.id)

  defp builtin(socket, :delete, _args),
    do: {:error, put_flash(socket, :error, "type /delete confirm to delete this chat")}

  defp builtin(socket, action, _args) when action in [:stop, :retry, :pause, :resume],
    do: session_action(socket, action)

  defp session_action(%{assigns: %{chat: nil}} = socket, _action), do: {:error, socket}

  defp session_action(socket, :stop),
    do: done(socket, "stop", Agent.cancel(socket.assigns.chat.id))

  defp session_action(socket, :retry),
    do: done(socket, "retry", Agent.retry(socket.assigns.chat.id))

  defp session_action(socket, :pause),
    do: done(socket, "pause", Agent.halt(socket.assigns.chat.id))

  # A halted session is let go on; one that is down is taken up again.
  defp session_action(%{assigns: %{chat: %{id: id}, status: status}} = socket, :resume) do
    if status && status["halted"] && status["state"] != "gave_up" do
      done(socket, "resume", Agent.resume(id))
    else
      socket = update(socket, :stopped, &Map.delete(&1, id))
      done(socket, "resume", Warden.revive(id))
    end
  end

  defp set_mode(%{assigns: %{chat: nil}} = socket, mode), do: {:ok, assign(socket, :mode, mode)}

  defp set_mode(socket, mode) do
    result = Agent.set_mode(socket.assigns.chat.id, mode, principal: @principal)
    done(socket, "mode switch", result)
  end

  defp done(socket, what, {:error, reason}),
    do: {:error, socket |> failed(what, reason) |> load_open(false) |> put_rows()}

  defp done(socket, _what, _ok),
    do: {:ok, socket |> clear_flash() |> load_open(false) |> put_rows()}

  defp rename(socket, id, title) do
    title = String.trim(title)
    change_chat(socket, id, title: if(title != "", do: title))
  end

  defp flag("pin"), do: [pinned: true]
  defp flag("unpin"), do: [pinned: false]
  defp flag("archive"), do: [archived: true]
  defp flag("unarchive"), do: [archived: false]

  defp change_chat(socket, id, attrs) do
    case Chat.update(id, attrs) do
      {:ok, _chat} -> {:ok, socket |> clear_flash() |> load_chats()}
      {:error, reason} -> {:error, failed(socket, "update", reason)}
    end
  end

  # The session is halted first, so that it does not go on unseen. Only a chat's:
  # the id comes from the page.
  defp delete_chat(socket, id) do
    with {:ok, _chat} <- Chat.get(id),
         :ok <- stop_work(id),
         :ok <- Chat.delete(id) do
      socket = socket |> clear_flash() |> update(:pending, &Map.delete(&1, id))
      {:ok, load_chats(socket)}
    else
      {:error, reason} -> {:error, failed(socket, "delete", reason)}
    end
  end

  # An idle session is halted too: a background job ending later would start it.
  defp stop_work(id) do
    case Agent.status(id) do
      {:ok, %{"state" => "unreadable"}} -> :ok
      {:ok, _status} -> Agent.halt(id, drop_queued: true)
      {:error, :not_found} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp failed(socket, what, reason),
    do: put_flash(socket, :error, "#{what} failed: #{describe(reason)}")

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)

  defp listed?(status, key, id), do: Enum.any?((status && status[key]) || [], &(&1["id"] == id))

  # -- view -----------------------------------------------------------------

  defp dom_id(chat_id, item_id), do: "item-" <> chat_id <> "-" <> item_id

  defp shown_provider(%{chat: nil, provider: provider}), do: provider

  defp shown_provider(%{status: status, default_provider: default}),
    do: (status && status["provider"]) || default

  defp shown_mode(%{chat: nil, mode: mode}), do: mode
  defp shown_mode(%{status: status}), do: (status && status["mode"]) || "execute"

  defp shown_pending(%{chat: nil}), do: []
  defp shown_pending(%{chat: %{id: id}, pending: pending}), do: Map.get(pending, id, [])

  defp plugins_path(nil), do: ~p"/console/chat/plugins"
  defp plugins_path(%{id: id}), do: ~p"/console/chat/plugins?#{[chat: id]}"

  defp title(:plugins, _chat, _status), do: "Customize"
  defp title(:chat, nil, _status), do: "New chat"
  defp title(:chat, chat, status), do: chat.title || (status && status["title"]) || "New chat"

  defp disabled_reason(nil, _status), do: nil
  defp disabled_reason(_chat, nil), do: "This chat's agent session cannot be read."

  defp disabled_reason(_chat, %{"state" => "gave_up"} = status),
    do: "This session gave up: " <> (status["give_up_reason"] || "unknown reason")

  defp disabled_reason(_chat, %{"state" => "unreadable"}),
    do: "This chat's journal is unreadable."

  defp disabled_reason(_chat, _status), do: nil
end
