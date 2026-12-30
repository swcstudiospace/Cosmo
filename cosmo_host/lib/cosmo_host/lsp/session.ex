defmodule CosmoHost.Lsp.Session do
  @moduledoc """
  One language-server session (Cosmo LSP B1): a GenServer per
  (workspace, server) pair, under `CosmoHost.Lsp.ServerSupervisor`,
  running the server as an OS process over an Erlang Port and
  speaking Content-Length-framed JSON-RPC.

  A server runs the project's own code (build scripts, macros), so
  it runs in the jail of the shell tools (`CosmoHost.Agent.Jobs`):
  the workspace writable but for its `.git`; the `:lsp_roots` entry
  holding it (sibling path dependencies), `:lsp_ro_binds` and the
  directory a linked server executable really lives in readable; no network, and only `:lsp_env` (default: the
  toolchain variables) plus the row's own `env` of the host's
  environment. Without a jail it is unavailable
  (`:lsp_sandbox` false is for the tests' fixture server).

  The behaviours the design turns on:

    * **Lazy start, warmup gating.** The process starts on the
      first request for its pair. Until the `initialize` handshake
      completes the session is not ready and client requests are
      refused `{:error, :warming_up}` — the broker surfaces that as
      a structured `warming_up` result, never a hang.

    * **Server→client requests are answered.** A broker that only
      forwards client→server traffic hangs pyright-class servers:
      they ask `workspace/configuration` during initialisation and
      wait forever. This session answers every server→client
      request — configuration with one null per asked item,
      capability registration and progress creation with a null
      result, anything unknown with a -32601 error — so no server
      ever waits on us.

    * **Crash → restart + open-set replay.** When the OS process
      dies, parked callers are failed, the server is respawned, the
      handshake reruns, and every document in the broker's mirror
      (see `CosmoHost.Lsp.Cache`) is re-opened at its mirrored
      version. The session GenServer itself is restarted by its
      supervisor on its own crash, and its init adopts the same
      mirror, so the replay set survives both kinds of death.

    * **Write path.** `didOpen` is sent at once; `didChange` is
      full-content, carries the next monotonic version, and is
      debounced (~250 ms, coalescing bursts) with an explicit
      flush the read path performs before it waits on results.

    * **Idle timeout.** A session with no activity for the idle
      window (600 s by default) shuts its server down and stops.
  """

  use GenServer

  alias CosmoHost.Agent.Jobs
  alias CosmoHost.Lsp
  alias CosmoHost.Lsp.Cache

  require Logger

  @default_idle_timeout_ms 600_000
  @default_debounce_ms 250
  @respawn_delay_ms 200
  @max_respawn_delay_ms 30_000
  @max_respawns 8
  @stable_ms 60_000
  # What of the host's environment a toolchain needs.
  @host_env ~w(PATH RUSTUP_HOME CARGO_HOME MIX_HOME HEX_HOME)

  @language_ids %{
    ".rs" => "rust",
    ".ts" => "typescript",
    ".tsx" => "typescriptreact",
    ".js" => "javascript",
    ".jsx" => "javascriptreact",
    ".mjs" => "javascript",
    ".cjs" => "javascript",
    ".py" => "python",
    ".pyi" => "python",
    ".ex" => "elixir",
    ".exs" => "elixir",
    ".heex" => "heex",
    ".eex" => "eex",
    ".erl" => "erlang",
    ".hrl" => "erlang",
    ".rt" => "rattle",
    ".antt" => "antt",
    ".php" => "php",
    ".cs" => "csharp"
  }

  # ---------------------------------------------------------------
  # Client API

  def start_link({workspace, %{} = server}) do
    name = {:via, Registry, {CosmoHost.Lsp.ProcessRegistry, {workspace, server.id}}}
    GenServer.start_link(__MODULE__, {workspace, server}, name: name)
  end

  def child_spec({workspace, %{} = server} = arg) do
    %{
      id: {__MODULE__, workspace, server.id},
      start: {__MODULE__, :start_link, [arg]},
      # :transient, not :permanent: a crash restarts the session,
      # but the idle timeout's :normal stop must stay stopped —
      # under :permanent the supervisor would respawn the server
      # the session just idled out, forever.
      restart: :transient,
      shutdown: 5_000
    }
  end

  @doc "The session pid for a (workspace, server) pair, or nil."
  def whereis(workspace, server_id) do
    case Registry.lookup(CosmoHost.Lsp.ProcessRegistry, {workspace, server_id}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc "Session state: status, os pid, open documents, server and workspace."
  def status(pid), do: GenServer.call(pid, :status)

  @doc """
  Whether the server is still working — a workDoneProgress token
  is open, or the server last reported itself not quiescent.
  Servers that report neither are never busy. Diagnostics reads
  settle only while the server is not busy: a server may publish
  an early, incomplete diagnostics set for a version (rust-analyzer
  publishes an empty set while indexing) and the complete set for
  the same version once its work lands.
  """
  def busy?(pid), do: GenServer.call(pid, :busy)

  @doc """
  A client→server request. `{:error, :warming_up}` until the
  handshake completes; `{:error, :unavailable}` when the server
  will not run; `{:error, :timeout}` past the bound; otherwise
  the server's `{:ok, result}` or `{:error, message}`.
  """
  def request(pid, method, params, timeout_ms) do
    GenServer.call(pid, {:request, method, params, timeout_ms}, timeout_ms + 10_000)
  end

  @doc """
  Sync one document's content toward the server. Returns the
  document's current monotonic version. First sight opens at once;
  a change is debounced until `flush_document/2` or the debounce
  fires.
  """
  def sync_document(pid, uri, text, stat \\ %{}),
    do: GenServer.call(pid, {:sync_document, uri, text, stat})

  @doc "Apply any debounced change for this document now."
  def flush_document(pid, uri), do: GenServer.call(pid, {:flush_document, uri})

  # ---------------------------------------------------------------
  # GenServer

  @impl true
  def init({workspace, server}) do
    state = %{
      workspace: workspace,
      server: server,
      port: nil,
      buffer: "",
      status: :starting,
      next_id: 1,
      initialize_id: nil,
      pending: %{},
      pending_changes: %{},
      progress: MapSet.new(),
      quiescent: nil,
      sent_versions: %{},
      respawns: 0,
      spawned_at: nil,
      idle_ref: nil,
      started_at: System.monotonic_time(:millisecond)
    }

    {:ok, state, {:continue, :spawn}}
  end

  @impl true
  def handle_continue(:spawn, state), do: {:noreply, spawn_server(state)}

  @impl true
  def handle_call(:status, _from, state) do
    {:reply, session_status(state), state}
  end

  def handle_call(:busy, _from, state) do
    {:reply, server_busy?(state), state}
  end

  def handle_call({:request, _method, _params, _timeout}, _from, %{status: :unavailable} = state) do
    {:reply, {:error, :unavailable}, state}
  end

  def handle_call({:request, _method, _params, _timeout}, _from, %{status: status} = state)
      when status != :ready do
    {:reply, {:error, :warming_up}, state}
  end

  def handle_call({:request, method, params, timeout_ms}, from, state) do
    id = state.next_id
    send_rpc(state, %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params})
    timer = Process.send_after(self(), {:request_timeout, id}, timeout_ms)
    pending = Map.put(state.pending, id, {from, timer})
    {:noreply, touch(%{state | next_id: id + 1, pending: pending})}
  end

  def handle_call({:sync_document, uri, text, stat}, _from, state) do
    {version, state} = do_sync_document(state, uri, text, stat)
    {:reply, {:ok, version}, touch(state)}
  end

  def handle_call({:flush_document, uri}, _from, state) do
    {:reply, :ok, flush_change(state, uri)}
  end

  @impl true
  def handle_info({port, {:data, chunk}}, %{port: port} = state) do
    {messages, buffer} = drain_frames(state.buffer <> chunk)
    state = %{state | buffer: buffer}
    {:noreply, Enum.reduce(messages, state, &handle_message/2) |> touch()}
  end

  def handle_info({port, {:exit_status, code}}, %{port: port} = state) do
    Logger.warning(
      "lsp session: #{state.server.id} for #{state.workspace} exited (status #{code}); restarting with open-set replay"
    )

    {:noreply, server_died(state, "exited (status #{code})")}
  end

  def handle_info(:respawn, state), do: {:noreply, spawn_server(state)}

  def handle_info({:request_timeout, id}, state) do
    case Map.pop(state.pending, id) do
      {nil, _pending} ->
        {:noreply, state}

      {{from, _timer}, pending} ->
        GenServer.reply(from, {:error, :timeout})
        {:noreply, %{state | pending: pending}}
    end
  end

  def handle_info({:debounced_change, uri}, state) do
    {:noreply, flush_change(state, uri)}
  end

  def handle_info(:idle_timeout, state) do
    shutdown_server(state)
    {:stop, :normal, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    shutdown_server(state)
    :ok
  end

  # ---------------------------------------------------------------
  # Server lifecycle

  defp spawn_server(state) do
    server = state.server

    case System.find_executable(server.command) do
      nil ->
        Logger.warning("lsp session: executable #{server.command} not found for #{server.id}")
        %{state | status: :unavailable, port: nil}

      exe ->
        case open_port(exe, state) do
          :no_jail ->
            Logger.warning("lsp session: no sandbox for #{server.id} in #{state.workspace}")
            %{state | status: :unavailable, port: nil}

          {:error, reason} ->
            Logger.warning("lsp session: spawn of #{server.id} failed: #{reason}")
            server_died(state, "spawn failed (#{reason})")

          {:ok, port} ->
            continue_spawn(state, port)
        end
    end
  end

  # Making the command and Port.open can raise (the workspace removed
  # between validation and spawn, a bad env value): a raise here is a
  # failed spawn, not a session crash.
  defp open_port(exe, state) do
    with {:ok, argv} <- command(exe, state) do
      {:ok,
       Port.open({:spawn_executable, "/usr/bin/env"}, [
         :binary,
         :exit_status,
         args: ["-i" | argv],
         cd: String.to_charlist(state.workspace)
       ])}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  # The arguments for `env -i`: nothing of the host's environment but what is
  # named here reaches the server, or the jail around it.
  defp command(exe, %{workspace: workspace, server: server}) do
    host =
      Application.get_env(:cosmo_host, :lsp_env) || Map.take(System.get_env(), @host_env)

    env = Map.merge(host, server.env)

    if Application.get_env(:cosmo_host, :lsp_sandbox, true) do
      # A symlinked `.git` cannot be mounted read-only.
      with false <- match?({:ok, %{type: :symlink}}, File.lstat(Path.join(workspace, ".git"))),
           {:ok, bwrap} <- Jobs.host_jail(workspace) do
        ro_binds = Application.get_env(:cosmo_host, :lsp_ro_binds, [])
        {env, install} = mix_install(server.id, env)

        # All of these go in before the writable workspace bind.
        binds =
          List.wrap(Lsp.root_for(workspace)) ++ ro_binds ++ exe_binds(exe, ro_binds) ++ install

        {:ok, Jobs.jailed(bwrap, workspace, [exe | server.args], binds, env)}
      else
        _ -> :no_jail
      end
    else
      env = Map.merge(%{"HOME" => "/tmp", "LANG" => "C.UTF-8"}, env)
      {:ok, Enum.map(env, fn {key, value} -> "#{key}=#{value}" end) ++ [exe | server.args]}
    end
  end

  # The executable may be a link out of everything the jail binds. Then its real
  # directory is bound too, and for one in a `bin` the directory above, which
  # holds what it loads — unless that is `/`, the home or a toolchain's parent.
  defp exe_binds(exe, ro_binds) do
    real = Lsp.canonical(exe)

    if is_nil(real) or Enum.any?(["/usr" | ro_binds], &Lsp.within?(real, &1)) do
      []
    else
      dir = Path.dirname(real)
      above = Path.dirname(dir)

      wide? =
        above in ["/", System.user_home()] or Enum.any?(ro_binds, &Lsp.within?(&1, above))

      if Path.basename(dir) == "bin" and not wide?, do: [above], else: [dir]
    end
  end

  # ElixirLS loads itself with `Mix.install`, from a build made beforehand under
  # the home the jail hides. It only reads it.
  defp mix_install("elixirls", env) do
    dir =
      env["MIX_INSTALL_DIR"] || System.get_env("MIX_INSTALL_DIR") ||
        Path.join(System.user_home!(), ".cache/mix/installs")

    {Map.put(env, "MIX_INSTALL_DIR", dir), [dir]}
  end

  defp mix_install(_server_id, env), do: {env, []}

  defp continue_spawn(state, port) do
    id = state.next_id

    params = %{
      "processId" => nil,
      "rootUri" => file_uri(state.workspace),
      "rootPath" => state.workspace,
      "capabilities" => %{
        "textDocument" => %{
          "synchronization" => %{"didSave" => false},
          "publishDiagnostics" => %{"relatedInformation" => true},
          "hover" => %{"contentFormat" => ["markdown", "plaintext"]},
          "definition" => %{"linkSupport" => true},
          "references" => %{},
          "documentSymbol" => %{"hierarchicalDocumentSymbolSupport" => true}
        },
        "workspace" => %{"configuration" => true, "workspaceFolders" => true},
        "window" => %{"workDoneProgress" => true},
        "experimental" => %{"serverStatusNotification" => true}
      },
      "workspaceFolders" => [
        %{"uri" => file_uri(state.workspace), "name" => Path.basename(state.workspace)}
      ]
    }

    state = %{
      state
      | port: port,
        status: :initializing,
        next_id: id + 1,
        initialize_id: id,
        spawned_at: System.monotonic_time(:millisecond)
    }

    send_rpc(state, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "method" => "initialize",
      "params" => params
    })

    touch(state)
  end

  defp shutdown_server(%{port: nil}), do: :ok

  defp shutdown_server(%{port: port} = state) do
    if Port.info(port) do
      send_rpc(state, %{"jsonrpc" => "2.0", "id" => 0, "method" => "shutdown", "params" => nil})
      send_rpc(state, %{"jsonrpc" => "2.0", "method" => "exit"})
      Port.close(port)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp session_status(state) do
    %{
      "server" => state.server.id,
      "workspace" => state.workspace,
      "status" => Atom.to_string(state.status),
      "busy" => server_busy?(state),
      "progress" => MapSet.size(state.progress),
      "quiescent" => state.quiescent,
      "os_pid" => os_pid(state.port),
      "documents" => length(Cache.documents(state.workspace, state.server.id)),
      "uptime_ms" => System.monotonic_time(:millisecond) - state.started_at
    }
  end

  defp os_pid(nil), do: nil

  defp os_pid(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} -> pid
      _ -> nil
    end
  end

  # ---------------------------------------------------------------
  # Documents

  # The session is the single writer of the document mirror:
  # the write happens here, inside the serialized sync, carrying
  # the stat the broker took of the same read — a second writer
  # outside the session could land a stale mirror over a newer
  # one under concurrent syncs.
  defp do_sync_document(state, uri, text, stat) do
    server_id = state.server.id
    record = %{text: text, mtime: Map.get(stat, :mtime), size: Map.get(stat, :size)}

    case Cache.document(state.workspace, server_id, uri) do
      nil ->
        Cache.put_document(state.workspace, server_id, uri, Map.put(record, :version, 1))

        state =
          if state.status == :ready,
            do: send_did_open(state, uri, text, 1),
            else: state

        {1, state}

      %{text: ^text, version: version} ->
        {version, state}

      %{version: version} ->
        next = version + 1
        Cache.put_document(state.workspace, server_id, uri, Map.put(record, :version, next))

        state =
          if state.status == :ready do
            schedule_change(state, uri)
          else
            state
          end

        {next, state}
    end
  end

  defp schedule_change(state, uri) do
    state = cancel_change_timer(state, uri)
    ref = Process.send_after(self(), {:debounced_change, uri}, debounce_ms())
    %{state | pending_changes: Map.put(state.pending_changes, uri, ref)}
  end

  defp cancel_change_timer(state, uri) do
    case Map.pop(state.pending_changes, uri) do
      {nil, _} ->
        state

      {ref, rest} ->
        Process.cancel_timer(ref)
        %{state | pending_changes: rest}
    end
  end

  defp flush_change(state, uri) do
    if Map.has_key?(state.pending_changes, uri) do
      state = cancel_change_timer(state, uri)

      case Cache.document(state.workspace, state.server.id, uri) do
        %{text: text, version: version} -> send_did_change(state, uri, text, version)
        nil -> state
      end
    else
      state
    end
  end

  defp replay_open_documents(state) do
    Enum.reduce(Cache.documents(state.workspace, state.server.id), state, fn {uri, doc}, acc ->
      send_did_open(acc, uri, doc.text, doc.version)
    end)
  end

  defp send_did_open(state, uri, text, version) do
    send_rpc(state, %{
      "jsonrpc" => "2.0",
      "method" => "textDocument/didOpen",
      "params" => %{
        "textDocument" => %{
          "uri" => uri,
          "languageId" => language_id(uri),
          "version" => version,
          "text" => text
        }
      }
    })

    %{state | sent_versions: Map.put(state.sent_versions, uri, version)}
  end

  defp send_did_change(state, uri, text, version) do
    send_rpc(state, %{
      "jsonrpc" => "2.0",
      "method" => "textDocument/didChange",
      "params" => %{
        "textDocument" => %{"uri" => uri, "version" => version},
        "contentChanges" => [%{"text" => text}]
      }
    })

    %{state | sent_versions: Map.put(state.sent_versions, uri, version)}
  end

  defp language_id(uri) do
    ext = uri |> String.split("/") |> List.last() |> Path.extname() |> String.downcase()
    Map.get(@language_ids, ext, "plaintext")
  end

  # ---------------------------------------------------------------
  # JSON-RPC plumbing

  defp send_rpc(%{port: nil}, _message), do: :ok

  defp send_rpc(%{port: port}, message) do
    body = Jason.encode!(message)
    Port.command(port, "Content-Length: #{byte_size(body)}\r\n\r\n" <> body)
    :ok
  end

  defp drain_frames(buffer), do: drain_frames(buffer, [])

  defp drain_frames(buffer, acc) do
    case :binary.split(buffer, "\r\n\r\n") do
      [headers, rest] ->
        case content_length(headers) do
          {:ok, length} when byte_size(rest) >= length ->
            <<body::binary-size(^length), tail::binary>> = rest

            case Jason.decode(body) do
              {:ok, message} -> drain_frames(tail, [message | acc])
              {:error, _} -> drain_frames(tail, acc)
            end

          _ ->
            {Enum.reverse(acc), buffer}
        end

      [_incomplete] ->
        {Enum.reverse(acc), buffer}
    end
  end

  defp content_length(headers) do
    headers
    |> String.split("\r\n")
    |> Enum.find_value(:error, fn line ->
      case String.split(line, ":", parts: 2) do
        [name, value] ->
          if String.downcase(String.trim(name)) == "content-length" do
            case Integer.parse(String.trim(value)) do
              {length, _} -> {:ok, length}
              :error -> :error
            end
          end

        _ ->
          nil
      end
    end)
  end

  defp handle_message(%{"id" => id, "method" => method} = message, state) do
    # A server→client request. Answering these is the broker's
    # reason to exist; an unanswered one hangs the server.
    frame =
      case server_request_result(method, message["params"]) do
        {:result, result} -> %{"jsonrpc" => "2.0", "id" => id, "result" => result}
        {:error, error} -> %{"jsonrpc" => "2.0", "id" => id, "error" => error}
      end

    send_rpc(state, frame)
    state
  end

  defp handle_message(%{"method" => "textDocument/publishDiagnostics", "params" => params}, state) do
    uri = params["uri"]
    diagnostics = params["diagnostics"] || []

    # A server may omit the version; attribute the publish to the
    # version this session last SENT for the document, never to
    # the mirror's newest — a debounced sync may already have
    # bumped the mirror past the content these diagnostics judge.
    # A version-less publish is attributed to the last version
    # SENT for the document. Residual race, named: a publish the
    # server emitted for v1 can still arrive after didChange v2
    # was sent, and would then be filed under v2 — with no version
    # on the wire there is no exact attribution. Every server in
    # the B1 production set (rust-analyzer, typescript-language-
    # server, pyright) sends versions, so this path is a fallback
    # for registry rows outside that set.
    version = params["version"] || Map.get(state.sent_versions, uri)

    if is_integer(version) do
      Cache.put_diagnostics(state.workspace, state.server.id, uri, version, diagnostics)
    end

    state
  end

  defp handle_message(%{"method" => "$/progress", "params" => params}, state) do
    token = params["token"]

    progress =
      case params["value"]["kind"] do
        "begin" -> MapSet.put(state.progress, token)
        "end" -> MapSet.delete(state.progress, token)
        _report -> state.progress
      end

    %{state | progress: progress}
  end

  defp handle_message(%{"method" => "experimental/serverStatus", "params" => params}, state) do
    %{state | quiescent: params["quiescent"]}
  end

  defp handle_message(%{"method" => _other}, state), do: state

  defp handle_message(%{"id" => id} = message, state) do
    cond do
      id == state.initialize_id and Map.has_key?(message, "result") ->
        send_rpc(state, %{"jsonrpc" => "2.0", "method" => "initialized", "params" => %{}})
        state = %{state | status: :ready, initialize_id: nil}
        replay_open_documents(state)

      id == state.initialize_id ->
        Logger.error(
          "lsp session: #{state.server.id} initialize failed: #{inspect(message["error"])}"
        )

        close_port_quietly(state.port)
        server_died(%{state | port: nil}, "refused the initialize handshake")

      true ->
        case Map.pop(state.pending, id) do
          {nil, _pending} ->
            state

          {{from, timer}, pending} ->
            Process.cancel_timer(timer)

            reply =
              cond do
                Map.has_key?(message, "result") -> {:ok, message["result"]}
                Map.has_key?(message, "error") -> {:error, rpc_error_text(message["error"])}
                true -> {:error, "lsp response carried neither result nor error"}
              end

            GenServer.reply(from, reply)
            %{state | pending: pending}
        end
    end
  end

  defp handle_message(_other, state), do: state

  defp server_request_result("workspace/configuration", %{"items" => items})
       when is_list(items) do
    {:result, Enum.map(items, fn _ -> nil end)}
  end

  defp server_request_result("workspace/configuration", _params), do: {:result, [nil]}
  defp server_request_result("client/registerCapability", _params), do: {:result, nil}
  defp server_request_result("client/unregisterCapability", _params), do: {:result, nil}
  defp server_request_result("window/workDoneProgress/create", _params), do: {:result, nil}
  defp server_request_result("workspace/workspaceFolders", _params), do: {:result, nil}

  defp server_request_result(method, _params) do
    # Unknown server→client request: answer with an error rather
    # than leaving the server waiting.
    {:error, %{"code" => -32601, "message" => "broker does not implement #{method}"}}
  end

  defp rpc_error_text(%{"message" => message} = error) do
    case error["code"] do
      code when is_integer(code) -> "lsp error #{code}: #{message}"
      _ -> "lsp error: #{message}"
    end
  end

  defp rpc_error_text(other), do: "lsp error: #{inspect(other)}"

  defp fail_pending(state, reason) do
    Enum.each(state.pending, fn {_id, {from, timer}} ->
      Process.cancel_timer(timer)
      GenServer.reply(from, {:error, reason})
    end)

    %{state | pending: %{}}
  end

  # The OS server is gone — it exited, or it refused the
  # handshake. Parked callers are failed and the server respawns
  # with backoff: the base delay doubling to a 30 s ceiling, at
  # most a capped number of consecutive fast deaths, after which
  # the session reports :unavailable instead of churning forever
  # (a server that exits on startup would otherwise respawn
  # endlessly, and every spawn would push the idle stop out).
  # A server that stayed up for the stable window earns a fresh
  # budget.
  defp server_died(state, how) do
    state = fail_pending(state, "lsp server #{how}")

    # Debounced changes belong to the dead server's generation:
    # the respawn replays the open set from the mirror, so a
    # leftover debounce firing afterwards would send a didChange
    # for a version the new server already holds.
    Enum.each(state.pending_changes, fn {_uri, ref} -> Process.cancel_timer(ref) end)

    lived_ms =
      case state.spawned_at do
        nil -> 0
        at -> System.monotonic_time(:millisecond) - at
      end

    respawns = if lived_ms >= @stable_ms, do: 0, else: state.respawns

    state = %{
      state
      | port: nil,
        status: :starting,
        buffer: "",
        progress: MapSet.new(),
        quiescent: nil,
        sent_versions: %{},
        pending_changes: %{},
        initialize_id: nil,
        spawned_at: nil,
        respawns: respawns
    }

    if respawns >= respawn_cap() do
      Logger.error(
        "lsp session: #{state.server.id} for #{state.workspace} died #{respawns} times in a row (last: #{how}); marking unavailable"
      )

      %{state | status: :unavailable}
    else
      delay = min(respawn_base_ms() * Integer.pow(2, respawns), @max_respawn_delay_ms)
      Process.send_after(self(), :respawn, delay)
      %{state | respawns: respawns + 1}
    end
  end

  defp close_port_quietly(nil), do: :ok

  defp close_port_quietly(port) do
    if Port.info(port), do: Port.close(port)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp respawn_base_ms,
    do: Application.get_env(:cosmo_host, :lsp_respawn_base_ms, @respawn_delay_ms)

  defp respawn_cap, do: Application.get_env(:cosmo_host, :lsp_respawn_cap, @max_respawns)

  # ---------------------------------------------------------------
  # Helpers

  defp server_busy?(state) do
    MapSet.size(state.progress) > 0 or state.quiescent == false
  end

  defp touch(state) do
    if state.idle_ref, do: Process.cancel_timer(state.idle_ref)
    %{state | idle_ref: Process.send_after(self(), :idle_timeout, idle_timeout_ms())}
  end

  defp idle_timeout_ms,
    do: Application.get_env(:cosmo_host, :lsp_idle_timeout_ms, @default_idle_timeout_ms)

  defp debounce_ms, do: Application.get_env(:cosmo_host, :lsp_debounce_ms, @default_debounce_ms)

  @doc "The file:// URI for an absolute path."
  def file_uri(path) do
    encoded =
      path
      |> Path.split()
      |> Enum.map_join("/", fn
        "/" -> ""
        segment -> URI.encode(segment, &URI.char_unreserved?/1)
      end)

    "file://" <> encoded
  end
end
