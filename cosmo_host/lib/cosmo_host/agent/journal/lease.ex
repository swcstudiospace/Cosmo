# Origin: wanda
defmodule CosmoHost.Agent.Journal.Lease do
  @moduledoc """
  The writer lease of a journal directory.

  Each holder has an epoch, one higher than the last, and a file `lease.<epoch>`
  that names it. The file is made with a hard link, which fails if it exists, so
  two claimants cannot both get an epoch, and it is never removed, so no epoch is
  given twice. A holder is superseded as soon as a higher epoch exists. A dead holder is told from a live one by its OS process id
  together with that process's start time and the boot it ran in, and within
  this node by its Erlang process. A process that dies without releasing the
  lease loses it for that reason alone. A lease file that cannot be read, or does
  not say who holds it, counts as held: only its release frees it.

  The directory is made private to its owner (0700) and the files in it too
  (0600), whatever the umask.

  All of this is read from `/proc`, and a process id means something only in its
  own PID namespace. Every process that may claim a lease of a directory has to
  run on one Linux machine, in one PID namespace. Without `/proc` no lease is
  given.
  """

  require Logger

  @enforce_keys [:dir, :epoch, :claim]
  defstruct [:dir, :epoch, :claim]

  # `claim` is what this holder wrote into its file, which no other holder writes.
  @type t :: %__MODULE__{dir: Path.t(), epoch: pos_integer(), claim: binary()}

  @doc """
  Takes the lease for the calling process, unless a live process holds it. A
  directory that is a symlink is refused.
  """
  @spec acquire(Path.t(), Path.t()) ::
          {:ok, t()} | {:error, :locked | :no_proc | :unsafe_path | term()}
  def acquire(dir, proc \\ "/proc") do
    with {:ok, self} <- identity(proc),
         :ok <- not_a_link(dir),
         :ok <- mkdir_durable(dir),
         :ok <- File.chmod(dir, 0o700) do
      current = highest(dir)

      if held_by_live?(dir, current, proc, self["boot"]),
        do: {:error, :locked},
        else: claim(dir, current + 1, self)
    end
  end

  @doc "Whether a live process holds the lease of an existing directory."
  @spec live?(Path.t(), Path.t()) :: boolean()
  def live?(dir, proc \\ "/proc") do
    boot = boot_id(proc)
    boot != nil and held_by_live?(dir, highest(dir), proc, boot)
  end

  @doc "Whether the lease was not given up and no one has taken a later one."
  @spec held?(t()) :: boolean()
  # A later epoch need not be the next one: a refused claimant takes its file
  # away again. So the directory is listed.
  def held?(%__MODULE__{dir: dir, epoch: epoch, claim: claim}) do
    File.read(file(dir, epoch)) == {:ok, claim} and
      highest(dir) == epoch and
      not released?(dir, epoch)
  end

  @doc """
  Gives the lease up. The file stays, so that the epoch is never used again. A
  marker that is no regular file is left alone (`{:error, :eexist}`). An
  error means the release is not durable and the lease may still be held.
  """
  @spec release(t()) :: :ok | {:error, File.posix()}
  def release(%__MODULE__{dir: dir, epoch: epoch}) do
    marker = released(dir, epoch)

    with :ok <- create_marker(marker),
         do: sync_dir(dir)
  end

  # Made new or not at all, so that nothing already there is followed or
  # truncated. A marker from an earlier attempt is as good.
  defp create_marker(marker) do
    case File.write(marker, "", [:exclusive, :sync]) do
      :ok ->
        File.chmod(marker, 0o600)

      {:error, :eexist} = error ->
        if match?({:ok, %{type: :regular}}, File.lstat(marker)), do: :ok, else: error

      {:error, _reason} = error ->
        error
    end
  end

  @doc false
  # Makes the names in a directory durable.
  @spec sync_dir(Path.t()) :: :ok | {:error, term()}
  def sync_dir(dir) do
    with {:ok, fd} <- :file.open(dir, [:read, :raw, :directory]) do
      result = :file.sync(fd)
      _ = :file.close(fd)
      result
    end
  end

  # A link would lead the claim, and the chmod, somewhere else.
  defp not_a_link(dir) do
    case File.lstat(dir) do
      {:ok, %{type: :symlink}} -> {:error, :unsafe_path}
      _other -> :ok
    end
  end

  # A directory made here is private. A new one is durable only once its parent is. The parent is synced
  # even when `dir` was there already, as whoever made it may have died before
  # doing so.
  defp mkdir_durable(dir) do
    parent = Path.dirname(dir)

    made =
      with {:error, :enoent} when parent != dir <- File.mkdir(dir),
           :ok <- mkdir_durable(parent),
           do: File.mkdir(dir)

    case made do
      :ok -> with :ok <- File.chmod(dir, 0o700), do: sync_dir(parent)
      {:error, :eexist} -> if File.dir?(dir), do: sync_dir(parent), else: {:error, :enotdir}
      {:error, reason} -> {:error, reason}
    end
  end

  defp held_by_live?(dir, epoch, proc, boot) do
    epoch > 0 and not released?(dir, epoch) and alive?(holder(dir, epoch), proc, boot)
  end

  # What a claim says of the calling process, which others need to tell whether
  # it still lives.
  defp identity(proc) do
    started = start_time(proc, System.pid())
    boot = boot_id(proc)

    if started && boot do
      {:ok,
       %{
         "os_pid" => System.pid(),
         "started" => started,
         "boot" => boot,
         "process" => List.to_string(:erlang.pid_to_list(self()))
       }}
    else
      Logger.error("no lease is given: #{proc} does not say which processes live (Linux only)")
      {:error, :no_proc}
    end
  end

  defp claim(dir, epoch, self) do
    draft = Path.join(dir, "lease.draft.#{System.pid()}.#{System.unique_integer([:positive])}")
    claim = Jason.encode!(self)

    # The lease file is a link to the draft, so it has the draft's mode.
    result =
      with :ok <- File.write(draft, claim, [:sync]),
           :ok <- File.chmod(draft, 0o600),
           do: File.ln(draft, file(dir, epoch))

    _ = File.rm(draft)

    case result do
      :ok -> taken(dir, %__MODULE__{dir: dir, epoch: epoch, claim: claim})
      {:error, :eexist} -> {:error, :locked}
      {:error, reason} -> {:error, reason}
    end
  end

  # The file of a granted epoch is never removed. Should one be gone all the
  # same, a slow claimant may be given its number while a later holder exists:
  # it is not the holder.
  defp taken(dir, %__MODULE__{epoch: epoch} = lease) do
    # The link is durable only once the directory is. A lease that is not is
    # given back.
    with true <- highest(dir) == epoch,
         :ok <- sync_dir(dir) do
      {:ok, lease}
    else
      failed ->
        _ = File.rm(file(dir, epoch))
        lost(failed)
    end
  end

  # `false` is a later holder.
  defp lost(false), do: {:error, :locked}
  defp lost({:error, reason}), do: {:error, reason}

  defp released(dir, epoch), do: file(dir, epoch) <> ".released"
  # Only the marker release/1 writes counts; anything else at that path leaves the lease held.
  defp released?(dir, epoch),
    do: match?({:ok, %{type: :regular}}, File.lstat(released(dir, epoch)))

  defp file(dir, epoch), do: Path.join(dir, "lease.#{epoch}")

  # A directory that cannot be listed holds no lease.
  defp epochs(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for "lease." <> number <- names, {epoch, ""} <- [Integer.parse(number)], do: epoch

      {:error, _reason} ->
        []
    end
  end

  defp highest(dir), do: Enum.max(epochs(dir), fn -> 0 end)

  defp holder(dir, epoch) do
    with {:ok, bytes} <- File.read(file(dir, epoch)),
         {:ok, holder} <- Jason.decode(bytes) do
      holder
    else
      _unreadable -> :unreadable
    end
  end

  defp alive?(
         %{"os_pid" => os_pid, "started" => started, "boot" => boot, "process" => process},
         proc,
         current_boot
       )
       when is_binary(os_pid) and is_binary(process) do
    cond do
      boot != current_boot or start_time(proc, os_pid) != started -> false
      # This BEAM: the holder is one of its processes, which may have died since.
      os_pid == System.pid() -> process_alive?(process)
      true -> true
    end
  end

  # Who holds it cannot be told, so it is not taken.
  defp alive?(_unreadable, _proc, _boot), do: true

  # A name that is no process of this node holds nothing.
  defp process_alive?(process) do
    Process.alive?(:erlang.list_to_pid(String.to_charlist(process)))
  rescue
    ArgumentError -> false
  end

  # The 22nd field of /proc/<pid>/stat, counted after the name, which may hold
  # spaces.
  defp start_time(proc, os_pid) do
    case File.read("#{proc}/#{os_pid}/stat") do
      {:ok, stat} ->
        stat |> String.split(")") |> List.last() |> String.split() |> Enum.at(19)

      {:error, _reason} ->
        nil
    end
  end

  defp boot_id(proc) do
    case File.read("#{proc}/sys/kernel/random/boot_id") do
      {:ok, id} -> String.trim(id)
      {:error, _reason} -> nil
    end
  end
end
