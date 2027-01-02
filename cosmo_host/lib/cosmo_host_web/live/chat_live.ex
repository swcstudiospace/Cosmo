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
  alias CosmoHost.Agent.{Goals, Provider, Warden, Workspace}
  alias CosmoHost.Chat

  alias CosmoHost.Chat.{
    Commands,
    Highlight,
    Import,
    MuseImport,
    Plugins,
    Search,
    Tasks,
    Transcript
  }

  @principal "operator"
  @tick_ms 15_000
  # Events of one turn come in bursts: they are read once.
  @reload_ms 30
  @busy_states ~w(running planning awaiting_approval held)
  @stream_cap 65_536
  @max_attachments 5
  @max_files 300
  @mention_limit 12
  @attachment_lines 400
  @panel_lines 2_000
  @skip_dirs [".git", "_build", "deps", "node_modules", ".elixir_ls", "tmp", "cover"]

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
    workspaces = workspace_choices()

    socket =
      socket
      |> stream_configure(:items, dom_id: &dom_id(&1.chat_id, &1.id))
      |> stream(:items, [])
      |> assign(
        page_title: "Chat · Cosmo",
        view: :chat,
        chats: [],
        scanning: false,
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
        effort: "auto",
        workspaces: workspaces,
        workspace: first_workspace(workspaces),
        branch: nil,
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
        # Items by DOM id, and the current item of each tool call id.
        items: %{},
        call_ids: %{},
        stream_chat: nil,
        file_workspace: nil,
        attachments: [],
        attach_picker: nil,
        file_panel: nil,
        file_index: nil,
        goal: nil,
        snippets: %{},
        match_ids: nil,
        reload_scheduled: false,
        reload_open: false,
        task_seats: Tasks.seats(),
        tasks: [],
        tasks_error: nil,
        task_error: nil,
        task: nil,
        task_prompt: nil,
        task_events: [],
        task_transitions: [],
        task_hitl: [],
        task_steering: [],
        task_pending: false,
        continuum: []
      )

    socket =
      if connected?(socket) do
        {running, stopped} = running_statuses()

        socket =
          socket
          |> assign(
            chats: merge_chats(Chat.list(), running),
            statuses: Map.new(running, &{&1["id"], &1}),
            stopped: stopped
          )
          |> put_rows()

        if socket.assigns.live_action not in [:tasks, :task] do
          Process.send_after(self(), :scan_chats, 0)
          assign(socket, :scanning, true)
        else
          socket
        end
      else
        load_chats(socket)
      end

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case {socket.assigns.live_action, params} do
      {:new, _params} ->
        {:noreply, socket |> assign(:mode, "execute") |> open(nil, :chat)}

      {:automations, _params} ->
        {:noreply, open(socket, nil, :automations)}

      {:tasks, _params} ->
        {:noreply, socket |> open(nil, :tasks) |> load_tasks()}

      {:task, %{"task_id" => id}} ->
        load_task(socket, id)

      {:show, %{"id" => id}} ->
        case Chat.get(id) do
          {:ok, chat} ->
            {:noreply, open(socket, chat, :chat)}

          {:error, _reason} ->
            case Agent.status(id) do
              {:ok, status} ->
                {:noreply, open(socket, synthesized_chat(status), :chat)}

              {:error, _reason} ->
                {:noreply,
                 socket
                 |> put_flash(:error, "chat not found")
                 |> push_patch(to: ~p"/console/chat")}
            end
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

    socket =
      if socket.assigns.view == :chat and socket.assigns.chat do
        assign(socket, :continuum, continuum_for(socket.assigns.chat.id))
      else
        socket
      end

    {:noreply, put_rows(socket)}
  end

  # Every write of the chat store ends here, a plugin toggle of any tab included.
  def handle_info({:chats_changed}, socket) do
    socket =
      if socket.assigns.scanning or socket.assigns.view in [:tasks, :task] do
        socket |> assign(:chats, Chat.list()) |> put_rows()
      else
        load_chats(socket)
      end

    socket =
      if socket.assigns.view in [:tasks, :task] do
        socket
      else
        refresh_commands(socket)
      end

    if socket.assigns.view == :plugins do
      chat = socket.assigns.chat

      send_update(CosmoHostWeb.ChatPluginsComponent, id: "cc-plugins", chat_id: chat && chat.id)
    end

    {:noreply, socket}
  end

  # Lists the agent sessions in a task so the sidebar answers before the scan ends.
  def handle_info(:scan_chats, socket) do
    me = self()
    stopped = socket.assigns.stopped

    case Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
           send(me, {:scan_done, CosmoHost.Agent.list_cached(stopped)})
         end) do
      {:ok, _pid} ->
        {:noreply, socket}

      {:error, _reason} ->
        {:noreply, scan_result(socket, {[], socket.assigns.stopped, "scan failed"})}
    end
  end

  def handle_info({:scan_done, result}, socket), do: {:noreply, scan_result(socket, result)}

  # Only a session at work changes without an event or a write to tell of it.
  def handle_info(
        {:tool_chunk, %{session_id: id, call_id: call_id, stream: stream, text: text}},
        socket
      )
      when stream in [:stdout, :stderr] and is_binary(call_id) and is_binary(text) do
    if open_chat?(socket, id) do
      live =
        socket.assigns.streams
        |> Map.get(call_id, default_live())
        |> append_chunk(stream, text)

      socket = put_live(socket, call_id, live)

      case running_item(socket, call_id) do
        nil ->
          {:noreply, socket}

        {dom, item} ->
          item = Map.put(item, :live, live)

          socket =
            socket
            |> assign(:items, Map.put(socket.assigns.items, dom, item))
            |> stream_insert(:items, item)

          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_ms)
    %{chats: chats, statuses: statuses} = socket.assigns

    ids =
      for %{id: id} <- chats,
          Agent.whereis(id) != nil or statuses[id]["state"] in @busy_states,
          do: id

    socket = assign(socket, :now, DateTime.utc_now())
    socket = socket |> refresh_statuses(ids) |> put_rows()

    socket =
      case socket.assigns.view do
        :tasks ->
          load_tasks(socket)

        :task ->
          case socket.assigns.task do
            %{"id" => id} ->
              case Tasks.get(id) do
                {:ok, detail} -> assign_task_detail(socket, detail)
                {:error, _reason} -> socket
              end

            _other ->
              socket
          end

        _other ->
          socket
      end

    {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", params, socket) when is_map(params) do
    query = if is_binary(params["q"]), do: params["q"], else: ""
    {:noreply, socket |> assign(:query, query) |> put_rows()}
  end

  def handle_event("compose", %{"content" => content} = params, socket)
      when is_binary(content) do
    # Typing and form recovery carry the select's value too: only a change of
    # the select itself is a choice.
    socket =
      if params["_target"] == ["provider"],
        do: elem(choose_provider(socket, params["provider"]), 1),
        else: socket

    socket =
      if Map.has_key?(params, "effort"),
        do: assign(socket, :effort, effort_choice(params["effort"])),
        else: socket

    socket =
      case params["workspace"] do
        ws when is_binary(ws) ->
          if allowed_workspace?(socket, ws), do: assign(socket, :workspace, ws), else: socket

        _other ->
          socket
      end

    {:noreply, put_draft(socket, content)}
  end

  def handle_event("send", %{"content" => content} = params, socket) when is_binary(content) do
    case socket |> put_draft(content) |> choose_provider(params["provider"]) do
      {:ok, socket} -> {:noreply, send_draft(socket, content, send_opts(socket, params))}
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

  def handle_event("set_mode", %{"mode" => mode}, socket) when mode in ["plan", "execute"] do
    {_result, socket} = set_mode(socket, mode)
    {:noreply, socket}
  end

  def handle_event("withdraw", %{"input_id" => input_id}, socket) when is_binary(input_id) do
    case socket.assigns.chat do
      %{id: id} ->
        result = Agent.withdraw(id, input_id)

        socket =
          if result == :ok do
            socket =
              update(socket, :pending, fn pending ->
                Map.update(
                  pending,
                  id,
                  [],
                  &Enum.reject(&1, fn entry -> entry.input_id == input_id end)
                )
              end)

            {_result, socket} = done(socket, "withdraw", :ok)
            socket
          else
            {_result, socket} = done(socket, "withdraw", result)
            socket
          end

        {:noreply, socket}

      _other ->
        {:noreply, socket}
    end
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

  def handle_event("attach_toggle", _params, socket) do
    case socket.assigns.attach_picker do
      nil ->
        root = current_workspace(socket)
        {socket, files} = file_index(socket, root)
        {:noreply, assign(socket, :attach_picker, Enum.map(files, &%{path: &1}))}

      _open ->
        {:noreply, assign(socket, :attach_picker, nil)}
    end
  end

  def handle_event("attach_add", %{"path" => path}, socket) when is_binary(path) do
    root = current_workspace(socket)
    {socket, files} = file_index(socket, root)
    attachments = socket.assigns.attachments

    if path in files and length(attachments) < @max_attachments and
         not Enum.any?(attachments, &(&1.path == path)) do
      {:noreply, assign(socket, :attachments, attachments ++ [%{path: path}])}
    else
      {:noreply, socket}
    end
  end

  def handle_event("attach_remove", %{"path" => path}, socket) when is_binary(path) do
    {:noreply, update(socket, :attachments, &Enum.reject(&1, fn entry -> entry.path == path end))}
  end

  def handle_event("mention", params, socket) when is_map(params) do
    query = if is_binary(params["query"]), do: params["query"], else: ""
    root = current_workspace(socket)
    {socket, files} = file_index(socket, root)
    items = Enum.map(matched_files(files, query), &%{path: &1})
    {:noreply, push_event(socket, "mention:results", %{query: query, items: items})}
  end

  def handle_event("open_file", %{"path" => path}, socket) when is_binary(path) do
    if safe_relative_path?(path) do
      id = socket.assigns.chat && socket.assigns.chat.id
      result = read_file(id, path, 1, @panel_lines)

      case result do
        {:ok, text} ->
          panel = %{
            path: path,
            content: strip_numbered(text),
            language: Highlight.language_for_path(path)
          }

          {:noreply, assign(socket, :file_panel, panel)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "open file failed: #{describe(reason)}")}
      end
    else
      {:noreply, put_flash(socket, :error, "open file failed: invalid path")}
    end
  end

  def handle_event("close_file", _params, socket),
    do: {:noreply, assign(socket, :file_panel, nil)}

  def handle_event("clear_goal", _params, socket) do
    socket =
      case socket.assigns.chat do
        %{id: id} ->
          result =
            try do
              Goals.clear(id)
            rescue
              _error -> {:error, :unavailable}
            catch
              :exit, _reason -> {:error, :unavailable}
            end

          case result do
            :ok -> socket |> clear_flash() |> assign(:goal, nil)
            {:error, :not_found} -> assign(socket, :goal, nil)
            {:error, reason} -> failed(socket, "clear goal", reason)
          end

        _other ->
          socket
      end

    {:noreply, socket}
  end

  def handle_event("import_claude", _params, socket) do
    result =
      try do
        Import.claude()
      rescue
        _error -> {:error, :import_failed}
      catch
        _kind, _reason -> {:error, :import_failed}
      end

    case result do
      {:ok, %{imported: n, skipped: s}} when n > 0 ->
        message =
          if s > 0,
            do: "Imported #{n}, skipped #{s}",
            else: "Imported #{n} Claude Code conversation(s)"

        {:noreply, socket |> load_chats() |> put_flash(:info, message)}

      {:ok, %{imported: 0}} ->
        {:noreply, put_flash(socket, :info, "No new Claude Code conversations to import")}

      {:ok, _result} ->
        {:noreply, put_flash(socket, :info, "No new Claude Code conversations to import")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "import failed: #{describe(reason)}")}
    end
  end

  def handle_event("import_muse", _params, socket) do
    result =
      try do
        MuseImport.muse()
      rescue
        _error -> {:error, :import_failed}
      catch
        _kind, _reason -> {:error, :import_failed}
      end

    case result do
      {:ok, %{imported: n, skipped: s}} when n > 0 ->
        message =
          if s > 0,
            do: "Imported #{n}, skipped #{s}",
            else: "Imported #{n} Muse conversation(s)"

        {:noreply, socket |> load_chats() |> put_flash(:info, message)}

      {:ok, _result} ->
        {:noreply, put_flash(socket, :info, "No new Muse conversations to import")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "import failed: #{describe(reason)}")}
    end
  end

  def handle_event("originate_task", %{"task" => text, "seat" => seat}, socket)
      when is_binary(text) and is_binary(seat) do
    text = String.trim(text)

    if text == "" do
      {:noreply, assign(socket, :task_error, "Write what Muse should do first.")}
    else
      socket = assign(socket, task_error: nil, task_pending: true)
      {:noreply, start_async(socket, :originate_task, fn -> Tasks.originate(seat, text) end)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:originate_task, {:ok, {:ok, receipt}}, socket) do
    socket =
      socket
      |> assign(task_pending: false, task_error: nil)
      |> put_flash(:info, "Task #{receipt["dispatch_id"]} → Muse (#{receipt["status"]})")
      |> load_tasks()

    {:noreply, socket}
  end

  def handle_async(:originate_task, {:ok, {:error, reason}}, socket) do
    socket =
      socket
      |> assign(task_pending: false, task_error: "could not start task: " <> describe(reason))
      |> load_tasks()

    {:noreply, socket}
  end

  def handle_async(:originate_task, {:exit, _reason}, socket) do
    if connected?(socket) do
      {:noreply, assign(socket, task_pending: false, task_error: "task dispatch failed")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    activity = Transcript.activity(assigns.status)

    assigns =
      assign(assigns,
        activity: activity,
        running: activity in [:running, :planning, :awaiting_approval],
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
    <main class={[
      "cc-main",
      @empty && @view == :chat && "cc-main-empty",
      @file_panel && "cc-has-file",
      @view == :automations && "cc-main-plugins",
      @view in [:tasks, :task] && "cc-main-tasks"
    ]}>
      <.topbar
        title={title(@view, @chat, @status)}
        activity={if @view == :chat, do: @activity, else: :new}
        links={(@view == :chat && @status && @status["links"]) || []}
        usage={(@view == :chat && @status && @status["usage"]) || nil}
        effort={(@view == :chat && @status && @status["effort"]) || nil}
      />
      <%= if @view == :plugins do %>
        <.live_component
          module={CosmoHostWeb.ChatPluginsComponent}
          id="cc-plugins"
          chat_id={@chat && @chat.id}
          plugins={@plugins}
        />
      <% else %>
        <%= if @view == :automations do %>
          <.live_component
            module={CosmoHostWeb.ChatAutomationsComponent}
            id="cc-automations"
            chats={@chats}
          />
        <% else %>
          <%= if @view == :tasks do %>
            <.tasks_index
              tasks={@tasks}
              tasks_error={@tasks_error}
              seats={@task_seats}
              task_error={@task_error}
              task_pending={@task_pending}
              now={@now}
            />
          <% else %>
            <%= if @view == :task do %>
              <.task_detail
                task={@task}
                prompt={@task_prompt}
                events={@task_events}
                transitions={@task_transitions}
                hitl={@task_hitl}
                steering={@task_steering}
                now={@now}
              />
            <% else %>
              <.continuum_panel :if={@continuum != []} transitions={@continuum} />
              <div id="cc-transcript" class="cc-transcript" phx-hook="CcScroll">
                <div id="cc-items" class="cc-items" phx-update="stream">
                  <.item
                    :for={{dom_id, item} <- @streams.items}
                    id={dom_id}
                    item={item}
                    live={Map.get(@streams, item.call_id)}
                  />
                </div>
                <.pending pending={@shown_pending} />
                <.plan plan={@status && @status["plan"]} />
                <.approvals approvals={@status && @status["pending_approvals"]} />
                <.questions questions={@status && @status["questions"]} />
                <.thinking activity={@activity} reason={@status && @status["held_reason"]} />
              </div>
              <h2 :if={@empty} class="cc-greeting">What should we build?</h2>
              <div :if={@goal} class="cc-goal">
                <span class="cc-goal-label">Goal</span>
                <p class="cc-goal-text">{goal_text(@goal)}</p>
                <button type="button" class="cc-btn" phx-click="clear_goal">Clear</button>
              </div>
              <div :if={@status && @status["state"] == "gave_up"} class="cc-composer-wrap cc-actions">
                <button type="button" class="cc-btn cc-btn-primary" phx-click="resume">Resume</button>
              </div>
              <.composer
                draft={@draft}
                suggestions={@suggestions}
                running={@running}
                provider={@shown_provider}
                providers={@providers}
                effort={@effort}
                mode={@shown_mode}
                workspaces={@workspaces}
                workspace={@workspace}
                branch={@branch}
                new_chat={@chat == nil}
                attachments={@attachments}
                attach_picker={@attach_picker}
                plugins_path={@plugins_path}
                disabled_reason={disabled_reason(@chat, @status)}
              />
              <.empty_pills :if={@empty} plugins_path={@plugins_path} />
            <% end %>
          <% end %>
        <% end %>
      <% end %>
      <.file_panel panel={@file_panel} />
    </main>
    """
  end

  # -- loading --------------------------------------------------------------

  defp load_tasks(socket) do
    case Tasks.list() do
      {:ok, tasks} ->
        assign(socket, tasks: tasks, tasks_error: nil)

      {:error, reason} ->
        assign(socket, tasks: [], tasks_error: "tasks unavailable: " <> describe(reason))
    end
  end

  defp load_task(socket, id) do
    case Tasks.get(id) do
      {:ok, detail} ->
        {:noreply, socket |> open(nil, :task) |> assign_task_detail(detail)}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "task not found: " <> describe(reason))
         |> push_patch(to: ~p"/console/chat/tasks")}
    end
  end

  defp assign_task_detail(socket, detail) do
    assign(socket,
      task: detail["dispatch"],
      task_prompt: detail["prompt"],
      task_events: detail["events"],
      task_transitions: detail["transitions"],
      task_hitl: detail["hitl"],
      task_steering: detail["steering"],
      task_error: nil
    )
  end

  defp continuum_for(id) do
    case Tasks.chat_continuum(id) do
      {:ok, list} when is_list(list) -> list
      _other -> []
    end
  end

  defp open(socket, chat, view) do
    id = chat && chat.id
    workspace = (chat && Map.get(chat, :workspace)) || Workspace.root()

    socket =
      socket
      |> assign(
        chat: chat,
        view: view,
        status: nil,
        renaming: nil,
        suggestions: [],
        goal: load_goal(id),
        branch: chat && git_branch(Map.get(chat, :workspace)),
        workspace: workspace,
        file_panel: nil,
        attach_picker: nil,
        attachments: [],
        continuum: if(chat && view == :chat, do: continuum_for(chat.id), else: [])
      )
      |> reset_streams(id)
      |> assign(:plugins, Plugins.list())
      |> restore_draft(id)
      |> subscribe(if(chat, do: [id], else: []))
      |> put_catalog()

    socket |> load_open(true) |> put_rows()
  end

  defp running_statuses do
    ids = Registry.select(CosmoHost.Agent.Registry, [{{:"$1", :_, :_}, [], [:"$1"]}])
    Agent.statuses_cached(ids, %{})
  end

  defp merge_chats(stored, statuses) do
    stored_ids = MapSet.new(stored, & &1.id)
    hidden = Chat.hidden()

    Enum.reduce(statuses, stored, fn status, acc ->
      id = status["id"]

      if MapSet.member?(stored_ids, id) or MapSet.member?(hidden, id),
        do: acc,
        else: [synthesized_chat(status) | acc]
    end)
  end

  defp load_chats(socket) do
    known = MapSet.new(socket.assigns.chats, & &1.id)
    stored = Chat.list()

    socket =
      if connected?(socket) do
        {statuses, stopped, _error} = Agent.list_cached(socket.assigns.stopped)
        chats = merge_chats(stored, statuses)

        socket
        |> assign(chats: chats, statuses: Map.new(statuses, &{&1["id"], &1}), stopped: stopped)
        |> subscribe(Enum.map(chats, & &1.id))
      else
        added = for %{id: id} <- stored, not MapSet.member?(known, id), do: id

        socket
        |> assign(:chats, stored)
        |> subscribe(Enum.map(stored, & &1.id))
        |> refresh_statuses(added)
      end

    case socket.assigns.chat do
      nil ->
        put_rows(socket)

      %{id: id} ->
        case Enum.find(socket.assigns.chats, &(&1.id == id)) do
          nil ->
            socket |> assign(:chat, nil) |> put_rows() |> push_patch(to: ~p"/console/chat")

          chat ->
            socket |> assign(:chat, chat) |> put_rows()
        end
    end
  end

  defp synthesized_chat(status) do
    time = synthesized_time(status["updated_at"])

    %{
      id: status["id"],
      title: status["title"],
      project: nil,
      workspace: status["workspace"],
      pinned: false,
      archived: false,
      plugins: %{},
      created_at: time,
      updated_at: time
    }
  end

  defp synthesized_time(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, time, _offset} -> time
      {:error, _reason} -> DateTime.utc_now()
    end
  end

  defp synthesized_time(_at), do: DateTime.utc_now()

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
          |> assign(:goal, load_goal(id))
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
        socket |> assign(:status, nil) |> assign(:goal, nil) |> put_items([], reset?)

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
  defp put_items(socket, items, reset?) do
    new = hashes(items)
    dom = fn item -> dom_id(item.chat_id, item.id) end

    call_ids =
      Enum.reduce(items, %{}, fn
        %{kind: :tool, call_id: call_id} = item, acc when is_binary(call_id) ->
          Map.put(acc, call_id, dom.(item))

        _item, acc ->
          acc
      end)

    running =
      for %{kind: :tool, status: "running", call_id: call_id} <- items,
          is_binary(call_id),
          into: MapSet.new(),
          do: call_id

    socket = sync_live(socket, running)
    streams = socket.assigns.streams

    shaped =
      Enum.map(items, fn
        %{kind: :tool, status: "running", call_id: call_id} = item ->
          Map.put(item, :live, normalize_live(Map.get(streams, call_id)))

        %{kind: :tool} = item ->
          item

        item ->
          # The template reads `item.call_id` for every item's live stream.
          Map.put_new(item, :call_id, nil)
      end)

    socket =
      socket
      |> assign(:items, Map.new(shaped, &{dom.(&1), &1}))
      |> assign(:call_ids, call_ids)

    if reset? do
      socket
      |> assign(:hashes, new)
      |> stream(:items, shaped, reset: true)
    else
      old = socket.assigns.hashes

      socket =
        Enum.reduce(old, socket, fn {id, _hash}, socket ->
          if is_map_key(new, id),
            do: socket,
            else: stream_delete_by_dom_id(socket, :items, id)
        end)

      socket =
        shaped
        |> Enum.with_index()
        |> Enum.reduce(socket, fn {item, at}, socket ->
          id = dom.(item)

          case old do
            %{^id => hash} ->
              if hash == new[id], do: socket, else: stream_insert(socket, :items, item)

            _ ->
              stream_insert(socket, :items, item, at: at)
          end
        end)

      assign(socket, :hashes, new)
    end
  end

  # Live output of running calls is kept in the streams map under the call id,
  # where the component finds it by `Map.get(@streams, call_id)`.
  defp sync_live(socket, running) do
    streams = socket.assigns.streams

    before =
      for {key, value} <- streams, is_binary(key), into: %{}, do: {key, value}

    after_map =
      Map.new(running, fn call_id ->
        {call_id, normalize_live(Map.get(before, call_id))}
      end)

    update(socket, :streams, fn current ->
      current
      |> Map.filter(fn {key, _value} -> not is_binary(key) end)
      |> Map.merge(after_map)
    end)
  end

  defp put_live(socket, call_id, live),
    do: update(socket, :streams, &Map.put(&1, call_id, live))

  defp normalize_live(%{stdout: out, stderr: err, truncated: cut})
       when is_binary(out) and is_binary(err) and is_boolean(cut),
       do: %{stdout: out, stderr: err, truncated: cut}

  defp normalize_live(_live), do: default_live()

  defp default_live, do: %{stdout: "", stderr: "", truncated: false}

  defp append_chunk(live, stream, text) do
    combined = Map.get(live, stream, "") <> text

    if byte_size(combined) > @stream_cap do
      cut = binary_part(combined, byte_size(combined) - @stream_cap, @stream_cap)
      live |> Map.put(stream, cut) |> Map.put(:truncated, true)
    else
      Map.put(live, stream, combined)
    end
  end

  defp running_item(socket, call_id) do
    with dom when is_binary(dom) <- Map.get(socket.assigns.call_ids, call_id),
         %{kind: :tool, status: "running"} = item <- Map.get(socket.assigns.items, dom) do
      {dom, item}
    else
      _other -> nil
    end
  end

  defp open_chat?(socket, id) do
    case socket.assigns.chat do
      %{id: ^id} -> true
      _other -> false
    end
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

  defp scan_result(socket, {statuses, stopped, _error}) do
    chats = merge_chats(Chat.list(), statuses)

    socket =
      socket
      |> assign(
        chats: chats,
        statuses: Map.new(statuses, &{&1["id"], &1}),
        stopped: stopped,
        scanning: false
      )
      |> subscribe(Enum.map(chats, & &1.id))

    socket =
      case socket.assigns.chat do
        chat when is_map(chat) ->
          id = Map.get(chat, :id) || Map.get(chat, "id")

          if is_nil(id) do
            socket
          else
            case Enum.find(chats, &(&1.id == id)) do
              nil -> socket
              found -> assign(socket, :chat, found)
            end
          end

        _other ->
          socket
      end

    socket |> put_rows()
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
    %{chats: chats, statuses: statuses, query: query} = socket.assigns

    {ids, snippets} =
      if is_binary(query) and String.trim(query) != "" do
        %{ids: ids, snippets: snippets} = Search.search(chats, statuses, query)
        {ids, snippets}
      else
        {nil, %{}}
      end

    visible =
      case ids do
        nil -> chats
        %MapSet{} -> Enum.filter(chats, &MapSet.member?(ids, &1.id))
      end

    rows =
      visible
      |> Enum.map(&row(&1, statuses[&1.id], snippets[&1.id]))
      |> Enum.sort_by(& &1.at, {:desc, DateTime})

    assign(socket, rows: rows, snippets: snippets, match_ids: ids)
  end

  defp row(chat, status, snippet) do
    project = Map.get(chat, :project)

    %{
      id: chat.id,
      title: chat.title || (status && status["title"]) || "New chat",
      sub: project || (status && status["provider"]),
      snippet: snippet,
      project: project,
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

  # A plugin toggle can change what the open draft suggests.
  defp refresh_commands(socket) do
    socket = put_catalog(socket)
    assign(socket, :suggestions, Commands.suggest(socket.assigns.catalog, socket.assigns.draft))
  end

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

  defp send_draft(socket, content, opts) do
    if socket.assigns.attachments != [] do
      # An attachment envelope is not a command: what was typed goes verbatim.
      submit(
        socket,
        {:with_attachments, content, socket.assigns.attachments},
        content,
        content,
        opts
      )
    else
      case Commands.parse(content, socket.assigns.catalog) do
        :blank ->
          socket

        {:message, text} ->
          submit(socket, text, content, nil, opts)

        {:invoke, command, args} ->
          case Commands.expand(command, args, enabled_plugins(socket)) do
            # The plugin's instructions are not the operator's words.
            {:ok, expanded} -> submit(socket, expanded, content, String.trim(content), opts)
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
  end

  # Sends `content` to the open chat, or to a new one. `typed` is what the
  # operator wrote, shown while the input is queued; `original` is passed to the
  # engine when `content` is not what was typed.
  defp submit(%{assigns: %{chat: nil}} = socket, content, typed, original, opts) do
    title = Transcript.title(title_source(content))

    with {:ok, provider_opt} <- provider_opts(socket.assigns.provider),
         workspace = chosen_workspace(socket, opts.workspace),
         {:ok, id} <-
           Agent.open_session(
             [owner: @principal, title: title] ++ provider_opt ++ workspace_opts(workspace)
           ),
         {:ok, _chat} <-
           Chat.create(id,
             title: title,
             project: workspace_label(socket, workspace),
             workspace: workspace
           ) do
      socket = subscribe(socket, [id])
      {content, original} = materialize(content, id, original)

      result =
        with :ok <- start_mode(id, socket.assigns.mode),
             do: deliver(id, content, original, opts)

      # The chat exists now: a refused input is sent again there, not into another.
      socket =
        case result do
          {:ok, input_id} -> socket |> clear_attachments() |> sent(id, input_id, typed)
          {:error, reason} -> socket |> failed("send", reason) |> carry_draft(id, typed)
        end

      push_patch(socket, to: ~p"/console/chat/#{id}")
    else
      {:error, reason} -> failed(socket, "send", reason)
    end
  end

  defp submit(%{assigns: %{chat: %{id: id}}} = socket, content, typed, original, opts) do
    {content, original} = materialize(content, id, original)

    case deliver(id, content, original, opts) do
      {:ok, input_id} ->
        socket
        |> clear_attachments()
        |> sent(id, input_id, typed)
        |> load_open(false)
        |> put_rows()

      {:error, reason} ->
        failed(socket, "send", reason)
    end
  end

  defp deliver(id, content, original, opts) do
    Agent.submit(id, content,
      lane: Map.get(opts, :lane) || "follow_up",
      source: @principal,
      original: original,
      effort: Map.get(opts, :effort)
    )
  end

  defp send_opts(socket, params) do
    %{
      effort: normalize_effort(params["effort"] || socket.assigns.effort),
      lane: lane_choice(params["lane"]),
      workspace: params["workspace"]
    }
  end

  defp normalize_effort(effort) when effort in ["low", "medium", "high"], do: effort
  defp normalize_effort(_effort), do: nil

  defp effort_choice(effort) when effort in ["low", "medium", "high"], do: effort
  defp effort_choice(_effort), do: "auto"

  defp lane_choice(lane) when lane in ["steering", "follow_up"], do: lane
  defp lane_choice(_lane), do: "follow_up"

  defp title_source({:with_attachments, typed, _attachments}), do: typed
  defp title_source(content), do: content

  defp materialize({:with_attachments, typed, attachments}, id, _original) do
    {attachments_envelope(id, attachments) <> typed, typed}
  end

  defp materialize(content, _id, original), do: {content, original}

  defp attachments_envelope(id, attachments) do
    blocks =
      attachments
      |> Enum.map(fn %{path: path} ->
        content = attachment_content(id, path)
        ~s(<attachment path="#{escape_attr(path)}">\n#{content}\n</attachment>)
      end)
      |> Enum.join("\n")

    "<cosmo_attachments>\n" <> blocks <> "\n</cosmo_attachments>\n\n"
  end

  defp attachment_content(id, path) do
    case read_file(id, path, 1, @attachment_lines) do
      {:ok, text} -> strip_numbered(text)
      {:error, reason} -> "(unavailable: #{describe(reason)})"
    end
  end

  defp escape_attr(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace("\"", "&quot;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp clear_attachments(socket),
    do: assign(socket, attachments: [], attach_picker: nil)

  defp chosen_workspace(socket, requested) do
    current = socket.assigns.workspace

    cond do
      allowed_workspace?(socket, requested) -> requested
      allowed_workspace?(socket, current) -> current
      true -> nil
    end
  end

  defp workspace_opts(nil), do: []
  defp workspace_opts(path), do: [workspace: path]

  defp workspace_label(_socket, nil), do: nil

  defp workspace_label(socket, path) do
    case Enum.find(socket.assigns.workspaces, &(&1.path == path)) do
      %{label: label} when is_binary(label) and label != "" -> label
      _other -> Path.basename(path)
    end
  end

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
      {:ok, _chat} ->
        {:ok, socket |> clear_flash() |> load_chats()}

      {:error, :not_found} ->
        case Agent.status(id) do
          {:ok, status} ->
            with {:ok, _chat} <- Chat.create(id, title: status["title"] || "Task"),
                 {:ok, _chat} <- Chat.update(id, attrs) do
              {:ok, socket |> clear_flash() |> load_chats()}
            else
              {:error, reason} -> {:error, failed(socket, "update", reason)}
            end

          {:error, reason} ->
            {:error, failed(socket, "update", reason)}
        end

      {:error, reason} ->
        {:error, failed(socket, "update", reason)}
    end
  end

  # The session is halted first, so that it does not go on unseen. Only a chat's:
  # the id comes from the page.
  defp delete_chat(socket, id) do
    with :ok <- stop_work(id),
         :ok <- delete_record(id),
         :ok <- Chat.hide(id) do
      socket = socket |> clear_flash() |> update(:pending, &Map.delete(&1, id))
      {:ok, load_chats(socket)}
    else
      {:error, reason} -> {:error, failed(socket, "delete", reason)}
    end
  end

  defp delete_record(id) do
    case Chat.delete(id) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, _reason} = error -> error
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

  # -- workspaces, files and goals ------------------------------------------

  defp workspace_choices do
    Workspace.allowed()
    |> Enum.map(fn %{label: label, path: path} ->
      %{label: label, path: path, branch: git_branch(path)}
    end)
  rescue
    _error -> []
  catch
    :exit, _reason -> []
  end

  defp first_workspace([%{path: path} | _rest]), do: path
  defp first_workspace(_workspaces), do: nil

  defp allowed_workspace?(socket, path) when is_binary(path) do
    Enum.any?(socket.assigns.workspaces, fn %{path: allowed} -> allowed == path end)
  end

  defp allowed_workspace?(_socket, _path), do: false

  defp git_branch(nil), do: nil

  defp git_branch(path) when is_binary(path) do
    case File.read(Path.join(path, ".git/HEAD")) do
      {:ok, raw} ->
        head = String.trim(raw)

        cond do
          String.starts_with?(head, "ref: refs/heads/") ->
            String.replace_prefix(head, "ref: refs/heads/", "")

          Regex.match?(~r/\A[0-9a-fA-F]{7,40}\z/, head) ->
            String.slice(head, 0, 7)

          true ->
            nil
        end

      {:error, _reason} ->
        nil
    end
  rescue
    _error -> nil
  catch
    :exit, _reason -> nil
  end

  defp git_branch(_path), do: nil

  defp current_workspace(socket) do
    chat = socket.assigns.chat
    status = socket.assigns.status
    chat_workspace = chat && Map.get(chat, :workspace)
    status_workspace = status && status["workspace"]
    chat_workspace || status_workspace || socket.assigns.workspace || Workspace.root()
  end

  defp file_index(socket, root) when is_binary(root) do
    case socket.assigns.file_index do
      %{root: ^root, files: files} ->
        {socket, files}

      _other ->
        files = workspace_file_list(root)
        {assign(socket, :file_index, %{root: root, files: files}), files}
    end
  end

  defp file_index(socket, _root), do: {socket, []}

  defp workspace_file_list(root) when is_binary(root) do
    root = Path.expand(root)

    if File.dir?(root) do
      {files, _count} = walk_files(root, "", [], 0)
      files |> Enum.reverse() |> Enum.sort()
    else
      []
    end
  rescue
    _error -> []
  catch
    :exit, _reason -> []
  end

  defp walk_files(_dir, _rel, acc, count) when count >= @max_files, do: {acc, count}

  defp walk_files(dir, rel, acc, count) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.reduce_while({acc, count}, fn name, {acc, count} ->
          if count >= @max_files do
            {:halt, {acc, count}}
          else
            relative = if rel == "", do: name, else: Path.join(rel, name)
            full = Path.join(dir, name)

            case File.lstat(full) do
              {:ok, %File.Stat{type: :directory}} ->
                if skip_dir?(name, relative) do
                  {:cont, {acc, count}}
                else
                  {:cont, walk_files(full, relative, acc, count)}
                end

              {:ok, %File.Stat{type: :regular}} ->
                {:cont, {[relative | acc], count + 1}}

              _other ->
                {:cont, {acc, count}}
            end
          end
        end)

      {:error, _reason} ->
        {acc, count}
    end
  rescue
    _error -> {acc, count}
  catch
    :exit, _reason -> {acc, count}
  end

  defp skip_dir?(name, relative),
    do: name in @skip_dirs or relative == "priv/static"

  defp matched_files(files, query) do
    needle = query |> to_string() |> String.trim() |> String.downcase()

    if needle == "" do
      Enum.take(files, @mention_limit)
    else
      files
      |> Enum.filter(&String.contains?(String.downcase(&1), needle))
      |> Enum.sort_by(fn path ->
        down = String.downcase(path)
        base = String.downcase(Path.basename(path))

        cond do
          String.starts_with?(base, needle) -> 0
          String.starts_with?(down, needle) -> 1
          true -> 2
        end
      end)
      |> Enum.take(@mention_limit)
    end
  end

  defp safe_relative_path?(path) when is_binary(path) do
    path != "" and not String.starts_with?(path, "/") and
      not String.contains?(path, "\0") and
      not Enum.any?(Path.split(path), &(&1 == ".."))
  end

  defp read_file(id, path, offset, limit) do
    Workspace.read(id, path, offset, limit)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  # The read header and the `N|` line prefixes are for the model; the view
  # shows the file as it is.
  defp strip_numbered(text) when is_binary(text) do
    lines = String.split(text, "\n")

    lines =
      case lines do
        [path, sha, range | rest] ->
          if String.starts_with?(path, "path: ") and String.starts_with?(sha, "sha256: ") and
               (String.starts_with?(range, "lines ") or range == "empty file" or
                  String.starts_with?(range, "no whole line")) do
            rest
          else
            lines
          end

        _other ->
          lines
      end

    lines
    |> Enum.map(&Regex.replace(~r/^\s*\d+\| ?/, &1, ""))
    |> Enum.join("\n")
    |> String.trim_trailing("\n")
  end

  defp load_goal(nil), do: nil

  defp load_goal(id) when is_binary(id) do
    case Goals.get(id) do
      {:ok, goal} when is_map(goal) -> goal
      _other -> nil
    end
  rescue
    _error -> nil
  catch
    :exit, _reason -> nil
  end

  defp load_goal(_id), do: nil

  defp goal_text(goal) when is_map(goal) do
    case Map.get(goal, "goal") || Map.get(goal, :goal) || Map.get(goal, "text") ||
           Map.get(goal, :text) do
      text when is_binary(text) -> text
      _other -> ""
    end
  end

  defp goal_text(_goal), do: ""

  defp reset_streams(socket, id) do
    previous = socket.assigns.stream_chat

    if connected?(socket) and previous != id do
      if previous, do: Phoenix.PubSub.unsubscribe(CosmoHost.PubSub, "tool_stream:" <> previous)
      if id, do: Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:" <> id)
    end

    socket
    |> assign(stream_chat: id, items: %{}, call_ids: %{})
    |> update(:streams, fn streams ->
      Map.filter(streams, fn {key, _value} -> not is_binary(key) end)
    end)
  end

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
  defp title(:automations, _chat, _status), do: "Automations"
  defp title(:tasks, _chat, _status), do: "Tasks"
  defp title(:task, _chat, _status), do: "Task"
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
