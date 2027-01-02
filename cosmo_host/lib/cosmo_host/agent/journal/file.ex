# Origin: wanda
defmodule CosmoHost.Agent.Journal.File do
  @moduledoc """
  The journal on local disk: one append-only `journal.log` per session, under
  `config :cosmo_host, :agent_journal_dir` (default `~/.omega-host/journal`).
  Its directories are 0700 and its files 0600.

  One append is one CRC-32 framed JSON array of entries, so its entries are all
  there after a crash or none of them is, and it returns only once they are
  durable. An entry replaces an earlier one with its `"seq"`, so a retried
  append is safe.

  The first append of a process takes the session's
  `CosmoHost.Agent.Journal.Lease` and keeps the file open until the process ends
  or calls `close/1` (a lease that cannot be released stays with the process, so
  that `close/1` can be tried again); another live process is refused with `{:error, :locked}`.
  Opening cuts off a last frame that a crash cut short, keeping its bytes in
  `journal.log.torn`, which is started over rather than grow past 32 MiB. A frame
  damaged in any other way raises, and nothing is changed. A session directory or
  log that is a symlink, or no directory or regular file, is
  `{:error, :unsafe_path}`. Only `repair/2`, on the operator's word, drops a
  damaged frame.

  Reading needs no lease and changes nothing. While a live process holds the
  lease, a last frame that does not read is taken for one not yet written. Without
  the native library every operation on a journal is
  `{:error, :native_unavailable}`.
  """

  @behaviour CosmoHost.Agent.Journal

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Journal.Lease
  alias CosmoHost.Agent.Reviver
  alias CosmoHost.Native

  require Logger

  @file_name "journal.log"
  # The most bytes that `journal.log.torn` holds.
  @torn_max 32 * 1_048_576
  # A session id names a directory, so it may not lead anywhere else.
  @session_id ~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]{0,200}\z/

  @impl true
  def append(session_id, entries) do
    with {:ok, dir} <- dir(session_id) do
      if entries == [], do: :ok, else: append_frame(dir, entries)
    end
  end

  @impl true
  def load(session_id) do
    with {:ok, dir} <- dir(session_id) do
      case read(dir) do
        {:error, {:corrupt, at}} -> corrupt!(dir, at)
        result -> result
      end
    end
  end

  @doc """
  A window of the session's records, oldest first, without loading any other
  session: `:tail` keeps the last entries, `:offset` skips entries and `:limit`
  bounds the result. See `CosmoHost.Agent.Journal.window/2`.
  """
  @spec load_window(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def load_window(session_id, opts \\ []) do
    with {:ok, records} <- load(session_id),
         do: {:ok, Journal.window(records, opts)}
  end

  @doc "The records of `session_id` visible on `branch`."
  @spec load_branch(String.t(), String.t() | nil) :: {:ok, [map()]} | {:error, term()}
  def load_branch(session_id, branch \\ nil) do
    with {:ok, records} <- load(session_id),
         do: {:ok, Journal.records_on(records, branch)}
  end

  @impl true
  def sessions do
    root = root()

    case File.ls(root) do
      {:ok, names} ->
        {:ok, Enum.filter(names, &journal?/1)}

      {:error, :enoent} ->
        {:ok, []}

      {:error, _} = error ->
        error
    end
  end

  # One damaged journal does not take the search of all the others with it.
  @impl true
  def search(query, limit) do
    needle = String.downcase(query)

    with {:ok, ids} <- sessions(),
         {:ok, hits} <- hits(ids, needle) do
      {:ok, hits |> Enum.sort_by(&{&1["at"], &1["seq"]}, :desc) |> Enum.take(limit)}
    end
  end

  # Entries are split over frames of about this size when a history is imported.
  @import_chunk 8 * 1_048_576
  @ack_file "ledger.ack"

  @doc "Whether the session has a journal on this disk."
  @spec stored?(String.t()) :: boolean()
  def stored?(session_id), do: journal?(session_id)

  @doc """
  The frames from byte `offset` on, each as its entries and the offset behind
  it. `:reset` when `offset` is not (or no longer) the start of a frame.
  """
  @spec frames_after(String.t(), non_neg_integer()) ::
          {:ok, [{[map()], non_neg_integer()}]} | :reset | {:error, term()}
  def frames_after(session_id, offset) do
    with {:ok, dir} <- dir(session_id),
         file = Path.join(dir, @file_name),
         :ok <- confined(dir, file),
         {:ok, bytes} <- tail(file, offset),
         {frames, _size, status} <- native(:journal_scan, [bytes]) do
      case status do
        :ok -> decode_frames(frames, offset)
        {:corrupt, _} when offset > 0 -> :reset
        {:corrupt, at} -> {:error, {:corrupt, at}}
      end
    end
  end

  @doc """
  Writes a history that was kept elsewhere as the session's journal, all of it
  or none, and gives the journal's size. A journal that exists is left alone.
  """
  @spec import_history(String.t(), [map()]) :: {:ok, non_neg_integer()} | {:error, term()}
  def import_history(session_id, entries) do
    with {:ok, dir} <- dir(session_id),
         {:ok, frames} <- history_frames(entries),
         {:ok, lease} <- Lease.acquire(dir) do
      file = Path.join(dir, @file_name)

      result =
        with :ok <- File.chmod(root(), 0o700),
             :ok <- confined(dir, file),
             do: create(dir, file, frames)

      _ = Lease.release(lease)
      result
    end
  end

  @doc "How far the journal has been copied to the ledger."
  @spec ack(String.t()) :: non_neg_integer()
  def ack(session_id) do
    with {:ok, dir} <- dir(session_id),
         {:ok, text} <- File.read(Path.join(dir, @ack_file)),
         {offset, ""} when offset >= 0 <- Integer.parse(text) do
      offset
    else
      # Unknown: copy it all again, which the ledger takes as the same receipts.
      _ -> 0
    end
  end

  @spec put_ack(String.t(), non_neg_integer()) :: :ok | {:error, term()}
  def put_ack(session_id, offset) do
    with {:ok, dir} <- dir(session_id),
         file = Path.join(dir, @ack_file),
         # Its own draft: the audit and a catch-up may mark at the same time.
         draft = "#{file}.new.#{System.pid()}.#{System.unique_integer([:positive])}",
         :ok <- File.write(draft, Integer.to_string(offset), [:exclusive]) do
      result = with :ok <- File.chmod(draft, 0o600), do: File.rename(draft, file)
      if result != :ok, do: File.rm(draft)
      result
    end
  end

  @doc """
  The operator's repair of a damaged journal: keeps the entries before the first
  frame that does not read and drops the rest, after a durable copy of the whole
  log in `journal.log.corrupt.<unix ms>`. `restore` is given the last seq kept
  and returns the later entries known elsewhere; its error leaves the journal as
  it was. The session is left given up, its unfinished turn cancelled, so that
  nothing runs until it is revived and the revival runs no tool of that turn.

  Refused with `{:error, :locked}` under a live writer, `{:error, :not_corrupt}`
  for a journal that reads (a torn tail included) and `{:error,
  :nothing_to_keep}` when no entry would be left.
  """
  @spec repair(String.t(), (non_neg_integer() -> {:ok, [map()]} | {:error, term()})) ::
          {:ok, %{String.t() => term()}} | {:error, term()}
  def repair(session_id, restore \\ fn _seq -> {:ok, []} end) do
    with {:ok, dir} <- dir(session_id),
         true <- journal?(session_id) || {:error, :not_found},
         {:ok, lease} <- Lease.acquire(dir) do
      result = rewrite(dir, restore)
      _ = Lease.release(lease)

      # The log is another one now: the ledger is given it from the start.
      with {:ok, _report} <- result, do: _ = put_ack(session_id, 0)
      result
    end
  end

  defp rewrite(dir, restore) do
    file = Path.join(dir, @file_name)

    with :ok <- confined(dir, file),
         {:ok, bytes} <- File.read(file),
         {frames, _size, status} <- native(:journal_scan, [bytes]),
         {:ok, at, kept} <- damage(frames, status),
         last = last_seq(kept),
         {:ok, found} <- restore.(last),
         restored = Enum.filter(found, &(&1["seq"] > last)),
         [_ | _] = entries <- Enum.sort_by(kept ++ restored, & &1["seq"]),
         {:ok, added} <- history_frames(restored ++ stopped(entries)),
         backup = "#{file}.corrupt.#{System.os_time(:millisecond)}",
         :ok <- durably_new(backup, bytes),
         :ok <- Lease.sync_dir(dir),
         draft = file <> ".repair",
         :ok <- plain(draft, :regular),
         _ = File.rm(draft),
         :ok <- durably_new(draft, [binary_part(bytes, 0, at), added]),
         :ok <- File.rename(draft, file),
         :ok <- Lease.sync_dir(dir) do
      Logger.warning("journal #{file}: repaired at byte #{at}, the original kept in #{backup}")

      {:ok,
       %{
         "kept_entries" => length(kept),
         "dropped_bytes" => byte_size(bytes) - at,
         "backup" => backup,
         "restored" => length(restored)
       }}
    else
      [] -> {:error, :nothing_to_keep}
      {:error, _} = error -> error
    end
  end

  # Where the first frame that does not read starts, and the entries before it.
  defp damage(frames, status) do
    case {replay(frames), status} do
      {{:error, {:corrupt, at}}, _} ->
        {:ok, kept} = replay(frames_before(frames, at))
        {:ok, at, kept}

      {{:ok, kept}, {:corrupt, at}} ->
        {:ok, at, kept}

      {{:ok, _kept}, :ok} ->
        {:error, :not_corrupt}
    end
  end

  defp frames_before(frames, at) do
    frames
    |> Enum.reduce_while({[], 0}, fn payload, {ahead, offset} ->
      if offset < at,
        do: {:cont, {[payload | ahead], offset + 12 + byte_size(payload)}},
        else: {:halt, {ahead, offset}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp last_seq([]), do: 0
  defp last_seq(entries), do: List.last(entries)["seq"]

  # The records that keep a repaired session down: a `cancel` for the turn left
  # open, so that its revival only closes it, and `gave_up`.
  defp stopped(entries) do
    open = if turn = Reviver.open_turn(entries), do: [{"cancel", turn}], else: []
    last = List.last(entries)
    at = DateTime.utc_now() |> DateTime.to_iso8601()

    (open ++ [{"gave_up", last["turn"] || 0}])
    |> Enum.with_index(last["seq"] + 1)
    |> Enum.map(fn {{kind, turn}, seq} ->
      %{"kind" => kind, "turn" => turn, "seq" => seq, "at" => at}
    end)
  end

  defp durably_new(file, bytes) do
    with :ok <- File.write(file, bytes, [:exclusive, :sync]), do: File.chmod(file, 0o600)
  end

  @doc """
  Takes the session's writer for the calling process before it appends, so that
  what it reads next stays so until `close/1`.
  """
  @spec hold(String.t()) :: :ok | {:error, term()}
  def hold(session_id) do
    with {:ok, dir} <- dir(session_id),
         {:ok, _writer} <- writer(dir),
         do: :ok
  end

  @doc "Gives up the calling process's writer of the session, if it has one."
  @spec close(String.t()) :: :ok | {:error, File.posix()}
  def close(session_id) do
    with {:ok, dir} <- dir(session_id),
         %{} = writer <- Process.get({__MODULE__, dir}) do
      drop(dir, writer)
    else
      _none -> :ok
    end
  end

  defp tail(file, offset) do
    case File.open(file, [:read, :raw, :binary]) do
      {:ok, fd} ->
        result =
          case :file.position(fd, :eof) do
            {:ok, size} when size < offset -> :reset
            {:ok, ^offset} -> {:ok, ""}
            {:ok, size} -> read_from(fd, offset, size - offset)
            {:error, _} = error -> error
          end

        _ = File.close(fd)
        result

      {:error, :enoent} when offset == 0 ->
        {:ok, ""}

      {:error, :enoent} ->
        :reset

      {:error, _} = error ->
        error
    end
  end

  # The file may be cut between the look at its size and the read.
  defp read_from(fd, offset, count) do
    case :file.pread(fd, offset, count) do
      :eof -> :reset
      result -> result
    end
  end

  defp decode_frames(frames, offset) do
    frames
    |> Enum.reduce_while({[], offset}, fn payload, {done, at} ->
      next = at + 12 + byte_size(payload)

      case Jason.decode(payload) do
        {:ok, entries} when is_list(entries) -> {:cont, {[{entries, next} | done], next}}
        _ -> {:halt, {:error, {:corrupt, at}}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      {done, _end} -> {:ok, Enum.reverse(done)}
    end
  end

  defp history_frames(entries) do
    entries
    |> Enum.chunk_while(
      {[], 0},
      fn entry, {chunk, size} ->
        more = :erlang.external_size(entry)

        if chunk != [] and size + more > @import_chunk,
          do: {:cont, Enum.reverse(chunk), {[entry], more}},
          else: {:cont, {[entry | chunk], size + more}}
      end,
      fn
        {[], _} -> {:cont, {[], 0}}
        {chunk, _} -> {:cont, Enum.reverse(chunk), {[], 0}}
      end
    )
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, frames} ->
      with {:ok, payload} <- encode(chunk),
           {:ok, header} <- native(:journal_header, [payload]) do
        {:cont, {:ok, [[header, payload] | frames]}}
      else
        {:error, :too_large} -> {:halt, {:error, :entry_too_large}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, frames} -> {:ok, Enum.reverse(frames)}
      error -> error
    end
  end

  # Made beside the log and renamed over its absence: a crash leaves no part of it.
  defp create(dir, file, frames) do
    case File.stat(file) do
      {:ok, %{size: size}} when size > 0 ->
        {:ok, size}

      _ ->
        draft = file <> ".import"

        with :ok <- plain(draft, :regular),
             :ok <- File.write(draft, frames, [:sync]),
             :ok <- File.chmod(draft, 0o600),
             :ok <- File.rename(draft, file),
             :ok <- Lease.sync_dir(dir),
             :ok <- Lease.sync_dir(Path.dirname(dir)),
             do: {:ok, IO.iodata_length(frames)}
    end
  end

  defp root do
    Application.get_env(:cosmo_host, :agent_journal_dir) ||
      Path.expand("~/.omega-host/journal")
  end

  defp dir(session_id) do
    if is_binary(session_id) and Regex.match?(@session_id, session_id),
      do: {:ok, Path.join(root(), session_id)},
      else: {:error, :invalid_session}
  end

  # A session's directory and its log, neither of them a link to somewhere else.
  defp journal?(name) do
    with {:ok, dir} <- dir(name),
         {:ok, %{type: :directory}} <- File.lstat(dir),
         {:ok, %{type: :regular}} <- File.lstat(Path.join(dir, @file_name)) do
      true
    else
      _ -> false
    end
  end

  defp hits(ids, needle) do
    Enum.reduce_while(ids, {:ok, []}, fn session_id, {:ok, hits} ->
      case read(Path.join(root(), session_id)) do
        {:ok, entries} ->
          found =
            for entry <- entries,
                hit <- [Journal.hit(session_id, entry, needle)],
                hit != nil,
                do: hit

          {:cont, {:ok, found ++ hits}}

        {:error, :native_unavailable} = error ->
          {:halt, error}

        {:error, reason} ->
          Logger.error("journal of #{session_id} is not searched: #{inspect(reason)}")
          {:cont, {:ok, hits}}
      end
    end)
  end

  # A library that is missing or older than this code is an error, not a crash.
  defp native(function, args) do
    apply(Application.get_env(:cosmo_host, :agent_journal_native, Native), function, args)
  rescue
    _ -> {:error, :native_unavailable}
  catch
    _, _ -> {:error, :native_unavailable}
  end

  defp append_frame(dir, entries) do
    with {:ok, payload} <- encode(entries),
         {:ok, header} <- native(:journal_header, [payload]),
         {:ok, writer} <- writer(dir) do
      write(dir, writer, [header, payload])
    else
      {:error, :too_large} -> {:error, :entry_too_large}
      {:error, _} = error -> error
    end
  end

  defp entry?(%{"seq" => seq}), do: is_integer(seq)
  defp entry?(_other), do: false

  defp encode(entries) do
    with true <- Enum.all?(entries, &entry?/1),
         {:ok, payload} <- Jason.encode(entries) do
      {:ok, payload}
    else
      _ -> {:error, :invalid_entry}
    end
  end

  # The raw file can only be used by the process that opened it, which is also
  # the holder of the lease, so both live in that process's dictionary. A writer
  # with no file is a lease that could not be released.
  defp writer(dir) do
    case Process.get({__MODULE__, dir}) do
      nil ->
        acquire(dir)

      %{fd: nil, lease: lease} ->
        if Lease.held?(lease), do: open(dir, lease), else: acquire(dir)

      writer ->
        {:ok, writer}
    end
  end

  defp acquire(dir) do
    with {:ok, lease} <- Lease.acquire(dir), do: open(dir, lease)
  end

  defp open(dir, lease) do
    case prepare(dir) do
      {:ok, fd, size} ->
        writer = %{fd: fd, lease: lease, size: size}
        Process.put({__MODULE__, dir}, writer)
        {:ok, writer}

      {:error, reason} ->
        _ = drop(dir, %{fd: nil, lease: lease})

        case reason do
          {:corrupt, at} -> corrupt!(dir, at)
          _ -> {:error, reason}
        end
    end
  end

  defp prepare(dir) do
    with :ok <- File.chmod(root(), 0o700), do: recover(dir)
  end

  # The session's directory and `file` in it are what they should be, or absent.
  # The configured root may itself be a link.
  defp confined(dir, file) do
    with :ok <- plain(dir, :directory), do: plain(file, :regular)
  end

  defp plain(path, type) do
    case File.lstat(path) do
      {:ok, %{type: ^type}} -> :ok
      {:ok, _other} -> {:error, :unsafe_path}
      {:error, :enoent} -> :ok
      {:error, _} = error -> error
    end
  end

  # Opens the log for writing, cut to its whole frames.
  defp recover(dir) do
    file = Path.join(dir, @file_name)

    with :ok <- confined(dir, file),
         {:ok, bytes} <- contents(file),
         {frames, size, :ok} <- native(:journal_scan, [bytes]),
         # Nothing is appended behind entries that a reader would refuse.
         {:ok, _entries} <- replay(frames),
         {:ok, fd} <- :file.open(file, [:read, :write, :raw, :binary]) do
      case ready(fd, dir, file, size, bytes) do
        :ok ->
          {:ok, fd, size}

        {:error, reason} ->
          _ = :file.close(fd)
          {:error, reason}
      end
    else
      {_frames, _size, {:corrupt, _at} = corrupt} -> {:error, corrupt}
      {:error, _} = error -> error
    end
  end

  # An empty log may be new, or left by a process that died before its
  # directory was durable.
  defp ready(fd, dir, file, size, bytes) do
    with :ok <- File.chmod(file, 0o600),
         :ok <- cut(fd, dir, file, size, bytes),
         do: if(size == 0, do: Lease.sync_dir(dir), else: :ok)
  end

  defp cut(_fd, _dir, _file, size, bytes) when byte_size(bytes) == size, do: :ok

  defp cut(fd, dir, file, size, bytes) do
    tail = binary_part(bytes, size, byte_size(bytes) - size)
    torn = file <> ".torn"

    Logger.error(
      "journal #{file}: cutting #{byte_size(tail)} bytes at offset #{size}, kept in #{torn}"
    )

    # The copy is durable before the bytes leave the journal.
    with :ok <- plain(torn, :regular),
         :ok <- keep(torn, tail),
         :ok <- Lease.sync_dir(dir),
         :ok <- truncate(fd, size),
         do: :file.datasync(fd)
  end

  # What no longer fits beside the earlier tails replaces them.
  defp keep(file, bytes) do
    held =
      case File.stat(file) do
        {:ok, %{size: size}} -> size
        {:error, _} -> 0
      end

    mode = if held + byte_size(bytes) > @torn_max, do: :write, else: :append
    bytes = binary_part(bytes, 0, min(byte_size(bytes), @torn_max))

    with {:ok, fd} <- :file.open(file, [mode, :raw, :binary]) do
      result =
        with :ok <- File.chmod(file, 0o600),
             :ok <- :file.write(fd, bytes),
             do: :file.datasync(fd)

      _ = :file.close(fd)
      result
    end
  end

  defp truncate(fd, size) do
    with {:ok, ^size} <- :file.position(fd, size), do: :file.truncate(fd)
  end

  # After a failure the writer is dropped: the next append opens the journal
  # again and looks at what is there.
  defp write(dir, %{fd: fd, size: size} = writer, frame) do
    with :ok <- fenced(writer),
         :ok <- durably(fd, size, frame) do
      Process.put({__MODULE__, dir}, %{writer | size: size + IO.iodata_length(frame)})
      :ok
    else
      {:error, _} = error ->
        drop(dir, writer)
        error
    end
  end

  defp fenced(%{lease: lease, fd: fd, size: size}) do
    cond do
      not Lease.held?(lease) -> {:error, :superseded}
      :file.position(fd, :eof) != {:ok, size} -> {:error, :conflict}
      true -> :ok
    end
  end

  # A frame that could not be made durable is taken back, so that the retry
  # does not build on bytes that may never reach the disk.
  defp durably(fd, size, frame) do
    with :ok <- :file.pwrite(fd, size, frame),
         :ok <- :file.datasync(fd) do
      :ok
    else
      {:error, _} = error ->
        # Synced, so a frame that was never acknowledged cannot come back after a crash.
        _ = with :ok <- truncate(fd, size), do: :file.datasync(fd)
        error
    end
  end

  defp drop(dir, %{fd: fd, lease: lease}) do
    if fd, do: :file.close(fd)

    case Lease.release(lease) do
      :ok ->
        Process.delete({__MODULE__, dir})
        :ok

      {:error, _} = error ->
        Process.put({__MODULE__, dir}, %{fd: nil, lease: lease})
        error
    end
  end

  defp contents(file) do
    case File.read(file) do
      {:error, :enoent} -> {:ok, ""}
      result -> result
    end
  end

  # A last frame that is not all there may be an append in progress: it is left
  # out, and left alone.
  defp read(dir, again? \\ true) do
    file = Path.join(dir, @file_name)

    with :ok <- confined(dir, file),
         {:ok, bytes} <- contents(file),
         {frames, _size, status} <- native(:journal_scan, [bytes]) do
      case status do
        :ok -> replay(frames)
        {:corrupt, at} -> unreadable(dir, bytes, frames, at, again?)
      end
    end
  end

  # Under a live lease, bytes that do not read and have no frame behind them are
  # not yet written. With no live holder they are read once more, as the writer
  # may have finished and left since.
  defp unreadable(dir, bytes, frames, at, again?) do
    cond do
      Lease.live?(dir) ->
        case native(:journal_followed, [bytes, at]) do
          false -> replay(frames)
          true -> {:error, {:corrupt, at}}
          {:error, _} = error -> error
        end

      again? ->
        read(dir, false)

      true ->
        {:error, {:corrupt, at}}
    end
  end

  # A payload that passes its checksum was written whole, so one that is not a
  # list of entries is damage too. The frames lie end to end from the start,
  # each behind its 12-byte header.
  defp replay(frames) do
    frames
    |> Enum.reduce_while({%{}, 0}, fn payload, {by_seq, at} ->
      with {:ok, entries} when is_list(entries) <- Jason.decode(payload),
           true <- Enum.all?(entries, &entry?/1) do
        by_seq = Enum.reduce(entries, by_seq, &Map.put(&2, &1["seq"], &1))
        {:cont, {by_seq, at + 12 + byte_size(payload)}}
      else
        _ ->
          {:halt, {:error, {:corrupt, at}}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      {by_seq, _end} -> {:ok, by_seq |> Map.values() |> Enum.sort_by(& &1["seq"])}
    end
  end

  @spec corrupt!(Path.t(), non_neg_integer()) :: no_return()
  defp corrupt!(dir, at) do
    raise "journal #{Path.join(dir, @file_name)} is corrupt at byte #{at}"
  end
end
