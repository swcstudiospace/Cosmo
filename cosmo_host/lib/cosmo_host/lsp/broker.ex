defmodule CosmoHost.Lsp.Broker do
  @moduledoc """
  The LSP broker's facade (Cosmo LSP B1): the one door the tool
  surface walks through. It resolves a file to its server, starts
  that server's session lazily, keeps the server's view of the
  file in sync, routes requests, and reads diagnostics back out of
  the version-keyed cache.

  Warmup is a result, not a wait: while a session's handshake is
  incomplete, requests return
  `%{"status" => "warming_up", "server" => id, ...}` — structured,
  per the design — and only diagnostics waits, bounded, for a
  server that is already up (a server still indexing after
  `didOpen` publishes when it is ready; the cache either gains the
  current version's entry inside the bound or the caller gets
  what the wait produced, stated plainly).

  The sync guard is the file's content: a document whose text
  matches the broker's mirror is not re-sent (a stat match alone
  is not proof — mtime has one-second granularity, so a
  same-second, same-size edit would slip past a stat-only
  guard). A changed file is versioned one higher, and its change
  flushed before any read that depends on it.
  """

  alias CosmoHost.Lsp.{Cache, Servers, Session}

  @default_request_timeout_ms 30_000
  @default_diagnostics_wait_ms 30_000
  @default_settle_ms 2_000
  # Documents larger than this are refused at sync: the mirror
  # holds full text per open document, and multi-megabyte
  # generated files are not a language-server use case.
  @default_max_file_bytes 4_194_304
  @poll_ms 100

  # ---------------------------------------------------------------
  # Workspace resolution

  @doc """
  The workspace root for a file: the explicit root when given
  (validated: it must be an existing directory), else the
  nearest ancestor carrying one of the server's root markers,
  else the file's own directory. Specific markers are searched
  up the whole tree before glob markers are considered at all:
  a glob such as `*.rs` matches in nearly every source
  directory, and letting it win at the file's own directory
  would root the session there instead of at the project root
  a `Cargo.toml` further up names. The search does not climb
  above `ceiling`.
  """
  def resolve_workspace(path, workspace, server, ceiling \\ nil)

  def resolve_workspace(path, nil, server, ceiling) do
    start = Path.dirname(Path.expand(path))
    {:ok, find_root(start, server.root_markers, ceiling) || start}
  end

  def resolve_workspace(_path, workspace, _server, _ceiling) when is_binary(workspace) do
    expanded = Path.expand(workspace)

    if File.dir?(expanded) do
      {:ok, expanded}
    else
      {:error, "lsp: workspace #{expanded} is not an existing directory"}
    end
  end

  defp find_root(dir, markers, ceiling) do
    {specific, glob} = Enum.split_with(markers, &(not String.contains?(&1, "*")))
    walk_up(dir, specific, ceiling) || walk_up(dir, glob, ceiling)
  end

  defp walk_up(_dir, [], _ceiling), do: nil

  defp walk_up(dir, markers, ceiling) do
    cond do
      Enum.any?(markers, &marker_present?(dir, &1)) -> dir
      dir == ceiling or Path.dirname(dir) == dir -> nil
      true -> walk_up(Path.dirname(dir), markers, ceiling)
    end
  end

  defp marker_present?(dir, marker) do
    if String.contains?(marker, "*") do
      dir |> Path.join(marker) |> Path.wildcard() |> Enum.any?()
    else
      File.exists?(Path.join(dir, marker))
    end
  end

  # ---------------------------------------------------------------
  # Sessions

  @doc "The live session pid for a pair, starting it lazily on first use."
  def ensure_session(workspace, %{id: server_id} = server) do
    case Session.whereis(workspace, server_id) do
      nil ->
        case DynamicSupervisor.start_child(
               CosmoHost.Lsp.ServerSupervisor,
               {Session, {workspace, server}}
             ) do
          {:ok, pid} ->
            {:ok, pid}

          {:error, {:already_started, pid}} ->
            {:ok, pid}

          {:error, reason} ->
            {:error, "lsp session for #{server_id} failed to start: #{inspect(reason)}"}
        end

      pid ->
        {:ok, pid}
    end
  end

  # ---------------------------------------------------------------
  # Document sync

  @doc """
  Bring the server's view of `path` current. Returns
  `{:ok, uri, version}` — the version the server now holds (or
  will hold, once a debounced change flushes; reads flush first).
  """
  def sync_file(workspace, server, path) do
    uri = Session.file_uri(Path.expand(path))

    with {:ok, pid} <- ensure_session(workspace, server) do
      mirrored = Cache.document(workspace, server.id, uri)
      stat = file_stat(path)

      cond do
        # The size bound is checked on the stat BEFORE the read:
        # reading first would load the whole file into memory and
        # the bound would bound nothing.
        stat && stat.size > max_file_bytes() ->
          {:error,
           "lsp: #{path} is #{stat.size} bytes, over the broker's " <>
             "#{max_file_bytes()}-byte document limit"}

        true ->
          case File.read(path) do
            {:ok, text} ->
              cond do
                byte_size(text) > max_file_bytes() ->
                  {:error,
                   "lsp: #{path} is #{byte_size(text)} bytes, over the broker's " <>
                     "#{max_file_bytes()}-byte document limit"}

                mirrored && mirrored.text == text ->
                  {:ok, uri, mirrored.version}

                true ->
                  case call_session(pid, &Session.sync_document(&1, uri, text, stat || %{})) do
                    {:ok, version} -> {:ok, uri, version}
                    {:error, reason} -> {:error, reason}
                  end
              end

            {:error, reason} ->
              {:error, "cannot read #{path}: #{:file.format_error(reason)}"}
          end
      end
    end
  end

  defp max_file_bytes,
    do: Application.get_env(:cosmo_host, :lsp_max_file_bytes, @default_max_file_bytes)

  defp file_stat(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime, size: size}} -> %{mtime: mtime, size: size}
      {:error, _reason} -> nil
    end
  end

  # ---------------------------------------------------------------
  # Requests

  @doc """
  One client→server request against the session serving `path`.
  Warmup and a dead server are structured results, not crashes.
  """
  def request(workspace, server, path, method, params, opts \\ []) do
    timeout = Keyword.get(opts, :timeout_ms, @default_request_timeout_ms)

    with {:ok, _uri, _version} <- sync_file(workspace, server, path),
         {:ok, pid} <- ensure_session(workspace, server) do
      :ok = flush(pid, path)

      case call_session(pid, &Session.request(&1, method, params, timeout)) do
        {:ok, result} ->
          {:ok, %{"status" => "ok", "server" => server.id, "result" => result}}

        {:error, :warming_up} ->
          {:ok, warming_up(server)}

        {:error, :unavailable} ->
          {:error,
           "lsp server #{server.id} is unavailable (it cannot start, refused " <>
             "the handshake, or will not stay up)"}

        {:error, :timeout} ->
          {:error, "lsp request #{method} to #{server.id} timed out after #{timeout}ms"}

        {:error, reason} when is_binary(reason) ->
          {:error, reason}

        {:error, other} ->
          {:error, "lsp request #{method} to #{server.id} failed: #{inspect(other)}"}
      end
    end
  end

  @doc """
  Diagnostics for `path` at the version the server currently
  holds: sync, wait (bounded) for the session to finish warming
  up, flush, then wait (bounded) for the cache to gain that
  version's published diagnostics. A session still warming when
  the bound runs out returns the structured `warming_up` result;
  diagnostics is the one read that waits, because a server that
  is still indexing has nothing honest to answer yet.
  """
  def diagnostics(workspace, server, path, opts \\ []) do
    wait_ms =
      Keyword.get(opts, :wait_ms) || server.warmup_timeout_ms ||
        Application.get_env(:cosmo_host, :lsp_diagnostics_wait_ms, @default_diagnostics_wait_ms)

    deadline = System.monotonic_time(:millisecond) + wait_ms

    with {:ok, uri, version} <- sync_file(workspace, server, path),
         {:ok, pid} <- ensure_session(workspace, server) do
      case await_ready(pid, server, deadline) do
        :ready ->
          :ok = flush(pid, path)

          case await_diagnostics(pid, workspace, server.id, uri, version, deadline) do
            {:ok, diagnostics} ->
              {:ok,
               %{
                 "status" => "ok",
                 "server" => server.id,
                 "uri" => uri,
                 "version" => version,
                 "diagnostics" => diagnostics
               }}

            :timeout ->
              {:error,
               "lsp server #{server.id} published no diagnostics for #{Path.basename(path)} version #{version} within #{wait_ms}ms"}
          end

        :warming_up ->
          {:ok, warming_up(server)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # Poll the session until its handshake completes, the server
  # proves unavailable, or the shared deadline runs out.
  defp await_ready(pid, server, deadline) do
    case call_session(pid, &Session.status/1) do
      %{"status" => "ready"} ->
        :ready

      %{"status" => "unavailable"} ->
        {:error,
         "lsp server #{server.id} is unavailable (it cannot start, refused the handshake, or will not stay up)"}

      %{"status" => _warming} ->
        if System.monotonic_time(:millisecond) >= deadline do
          :warming_up
        else
          Process.sleep(@poll_ms)
          await_ready(pid, server, deadline)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp await_diagnostics(pid, workspace, server_id, uri, version, deadline) do
    poll_diagnostics(pid, workspace, server_id, uri, version, deadline)
  end

  defp poll_diagnostics(pid, workspace, server_id, uri, version, deadline) do
    case Cache.diagnostics(workspace, server_id, uri, version) do
      {:ok, diagnostics} ->
        settle_diagnostics(pid, workspace, server_id, uri, version, diagnostics, deadline)

      :none ->
        if System.monotonic_time(:millisecond) >= deadline do
          :timeout
        else
          Process.sleep(@poll_ms)
          poll_diagnostics(pid, workspace, server_id, uri, version, deadline)
        end
    end
  end

  # A server may publish diagnostics for one version several times
  # as its analysis refines — rust-analyzer, for one, publishes an
  # empty set while it is still indexing a project and the real
  # findings for the same version once indexing lands. The first
  # entry is therefore not the answer. Keep the newest entry and
  # answer once the version has settled: the entry unchanged for
  # the settle window AND the server no longer busy (no open
  # workDoneProgress token, not reporting itself unquiescent).
  # Servers that report neither are never busy, so their reads
  # settle on the window alone. At the shared deadline the newest
  # entry is still the best answer and is returned as-is.
  defp settle_diagnostics(pid, workspace, server_id, uri, version, latest, deadline) do
    settle_diagnostics(
      pid,
      workspace,
      server_id,
      uri,
      version,
      latest,
      deadline,
      System.monotonic_time(:millisecond)
    )
  end

  # `last_change` is when the entry last changed or the server was
  # last seen busy; the read answers once it is a settle window old.
  defp settle_diagnostics(pid, workspace, server_id, uri, version, latest, deadline, last_change) do
    settle_ms =
      Application.get_env(:cosmo_host, :lsp_diagnostics_settle_ms, @default_settle_ms)

    now = System.monotonic_time(:millisecond)

    cond do
      now >= deadline ->
        {:ok, latest}

      now - last_change >= settle_ms ->
        {:ok, latest}

      true ->
        Process.sleep(@poll_ms)
        busy = session_busy?(pid)
        now = System.monotonic_time(:millisecond)
        last_change = if busy, do: now, else: last_change

        case Cache.diagnostics(workspace, server_id, uri, version) do
          {:ok, ^latest} ->
            settle_diagnostics(
              pid,
              workspace,
              server_id,
              uri,
              version,
              latest,
              deadline,
              last_change
            )

          {:ok, diagnostics} ->
            settle_diagnostics(
              pid,
              workspace,
              server_id,
              uri,
              version,
              diagnostics,
              deadline,
              now
            )

          :none ->
            settle_diagnostics(
              pid,
              workspace,
              server_id,
              uri,
              version,
              latest,
              deadline,
              last_change
            )
        end
    end
  end

  defp session_busy?(pid) do
    case call_session(pid, &Session.busy?/1) do
      busy when is_boolean(busy) -> busy
      _other -> false
    end
  end

  defp flush(pid, path) do
    uri = Session.file_uri(Path.expand(path))
    call_session(pid, &Session.flush_document(&1, uri))
    :ok
  end

  # ---------------------------------------------------------------
  # Status

  @doc "Registry rows with live session state — the `lsp_status` read."
  def status do
    sessions =
      CosmoHost.Lsp.ServerSupervisor
      |> DynamicSupervisor.which_children()
      |> Enum.map(fn {_id, pid, _type, _modules} ->
        case call_session(pid, &Session.status/1) do
          %{} = status -> status
          _ -> nil
        end
      end)
      |> Enum.reject(&is_nil/1)

    servers =
      Enum.map(Servers.all(), fn server ->
        live = Enum.filter(sessions, &(&1["server"] == server.id))

        %{
          "id" => server.id,
          "command" => server.command,
          "enabled" => server.enabled,
          "executable_found" => Servers.executable_available?(server),
          "file_types" => server.file_types,
          "sessions" => live
        }
      end)

    %{"servers" => servers, "sessions" => length(sessions)}
  end

  # ---------------------------------------------------------------
  # Helpers

  defp warming_up(server) do
    %{
      "status" => "warming_up",
      "server" => server.id,
      "note" =>
        "the #{server.id} session is still completing its initialize handshake; retry shortly — warmup is a state, not a failure"
    }
  end

  # A session can die between lookup and call (its server was
  # killed, its supervisor restarted it). The caller of a broker
  # read should see a structured error, never a call exit.
  defp call_session(pid, fun) do
    fun.(pid)
  catch
    :exit, {:noproc, _} -> {:error, "lsp session is not running"}
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, reason -> {:error, "lsp session call failed: #{inspect(reason)}"}
  end
end
