# Origin: wanda
defmodule CosmoHost.Agent.Journal.File do
  @moduledoc """
  The journal on local disk: one append-only `journal.log` per session, under
  `config :cosmo_host, :agent_journal_dir` (default `~/.omega-host/journal`).

  One append is one CRC-32 framed JSON array of entries, so its entries are all
  there after a crash or none of them is, and it returns only once they are
  durable. An entry replaces an earlier one with its `"seq"`, so a retried
  append is safe.

  The first append of a process takes the session's
  `CosmoHost.Agent.Journal.Lease` and keeps the file open until the process ends
  or calls `close/1`; another live process is refused with `{:error, :locked}`.
  Opening cuts off a last frame that a crash cut short, keeping its bytes in
  `journal.log.torn`. A frame damaged in any other way raises, and nothing is
  changed. Reading needs no lease and changes nothing.
  """

  @behaviour CosmoHost.Agent.Journal

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Journal.Lease
  alias CosmoHost.Native

  require Logger

  @file_name "journal.log"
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

  @impl true
  def sessions do
    root = root()

    case File.ls(root) do
      {:ok, names} ->
        {:ok, Enum.filter(names, &File.regular?(Path.join([root, &1, @file_name])))}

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

    with {:ok, ids} <- sessions() do
      hits =
        for session_id <- ids,
            entry <- searchable(session_id),
            hit <- [Journal.hit(session_id, entry, needle)],
            hit != nil do
          hit
        end

      {:ok, hits |> Enum.sort_by(&{&1["at"], &1["seq"]}, :desc) |> Enum.take(limit)}
    end
  end

  @doc "Gives up the calling process's writer of the session, if it has one."
  @spec close(String.t()) :: :ok
  def close(session_id) do
    with {:ok, dir} <- dir(session_id),
         %{} = writer <- Process.get({__MODULE__, dir}) do
      drop(dir, writer)
    else
      _none -> :ok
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

  defp append_frame(dir, entries) do
    with {:ok, payload} <- encode(entries),
         {:ok, header} <- Native.journal_header(payload),
         {:ok, writer} <- writer(dir) do
      write(dir, writer, [header, payload])
    else
      {:error, :too_large} -> {:error, :entry_too_large}
      {:error, _} = error -> error
    end
  end

  defp encode(entries) do
    with true <- Enum.all?(entries, &(is_map(&1) and is_integer(&1["seq"]))),
         {:ok, payload} <- Jason.encode(entries) do
      {:ok, payload}
    else
      _ -> {:error, :invalid_entry}
    end
  end

  # The raw file can only be used by the process that opened it, which is also
  # the holder of the lease, so both live in that process's dictionary.
  defp writer(dir) do
    case Process.get({__MODULE__, dir}) do
      nil -> open(dir)
      writer -> {:ok, writer}
    end
  end

  defp open(dir) do
    with {:ok, lease} <- Lease.acquire(dir) do
      case recover(dir) do
        {:ok, fd, size} ->
          writer = %{fd: fd, lease: lease, size: size}
          Process.put({__MODULE__, dir}, writer)
          {:ok, writer}

        {:error, reason} ->
          Lease.release(lease)

          case reason do
            {:corrupt, at} -> corrupt!(dir, at)
            _ -> {:error, reason}
          end
      end
    end
  end

  # Opens the log for writing, cut to its whole frames.
  defp recover(dir) do
    file = Path.join(dir, @file_name)

    with {:ok, bytes} <- contents(file),
         {_frames, size, :ok} <- Native.journal_scan(bytes),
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
    with :ok <- cut(fd, dir, file, size, bytes),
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
    with :ok <- keep(torn, tail),
         :ok <- Lease.sync_dir(dir),
         :ok <- truncate(fd, size),
         do: :file.datasync(fd)
  end

  defp keep(file, bytes) do
    with {:ok, fd} <- :file.open(file, [:append, :raw, :binary]) do
      result = with :ok <- :file.write(fd, bytes), do: :file.datasync(fd)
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
        _ = truncate(fd, size)
        error
    end
  end

  defp drop(dir, %{fd: fd, lease: lease}) do
    _ = :file.close(fd)
    Process.delete({__MODULE__, dir})
    Lease.release(lease)
  end

  defp contents(file) do
    case File.read(file) do
      {:error, :enoent} -> {:ok, ""}
      result -> result
    end
  end

  # A last frame that is not all there may be an append in progress: it is left
  # out, and left alone.
  defp read(dir) do
    with {:ok, bytes} <- contents(Path.join(dir, @file_name)) do
      case Native.journal_scan(bytes) do
        {frames, _size, :ok} -> replay(frames, bytes)
        {_frames, _size, {:corrupt, _at} = corrupt} -> {:error, corrupt}
      end
    end
  end

  # A payload that passes its checksum was written whole, so one that is not a
  # list of entries is damage too.
  defp replay(frames, bytes) do
    frames
    |> Enum.reduce_while(%{}, fn payload, by_seq ->
      case Jason.decode(payload) do
        {:ok, entries} when is_list(entries) ->
          {:cont, Enum.reduce(entries, by_seq, &Map.put(&2, &1["seq"], &1))}

        _ ->
          {:halt, {:error, {:corrupt, offset(payload, bytes)}}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      by_seq -> {:ok, by_seq |> Map.values() |> Enum.sort_by(& &1["seq"])}
    end
  end

  # Where the frame of a payload starts.
  defp offset(payload, bytes) do
    {at, _length} = :binary.match(bytes, payload)
    at - 12
  end

  defp searchable(session_id) do
    with {:ok, dir} <- dir(session_id),
         {:ok, entries} <- read(dir) do
      entries
    else
      {:error, reason} ->
        Logger.error("journal of #{session_id} is not searched: #{inspect(reason)}")
        []
    end
  end

  @spec corrupt!(Path.t(), non_neg_integer()) :: no_return()
  defp corrupt!(dir, at) do
    raise "journal #{Path.join(dir, @file_name)} is corrupt at byte #{at}"
  end
end
