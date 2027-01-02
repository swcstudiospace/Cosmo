defmodule CosmoHost.Agent.SessionRescue do
  @moduledoc """
  Session rescue diversion (A-09).

  ## The verified gap

  A live session journals through `{:persist, entries}` actions. When
  the journal append fails — the store unavailable, or *replaced*
  under the session — the stamped entries stay in the session
  process's memory and nowhere else: the session stalls and retries,
  but if the process dies or the session is revived against the
  replacement store, those pending entries are lost, and the revived
  session numbers its next entries from the replacement store's head,
  reusing their seqs. The verification harness in
  `SessionRescueTest` proves this against a live session: replace the
  store mid-turn and the pending turn records exist in no store.

  ## The diversion

  At the persist-failure point the session diverts the stamped entries
  here, to a per-session JSONL rescue file:

      config :cosmo_host, :agent_rescue_dir, "~/.omega-host/rescue"

  One JSON entry per line, appended under a lock, fsync'd, file mode
  0600 in a 0700 directory; the filename is a hash of the session id,
  so a hostile id cannot escape the directory. Diverting the same
  entries twice writes them once (dedupe by `seq`).

  At session start (`CosmoHost.Agent.Session.load/2`), the rescue file
  is reconciled: pending entries whose `seq` the journal does not hold
  are appended to the journal — appending an existing `seq` replaces
  it, so reconciliation is idempotent — and once the journal holds an
  equivalent entry at every pending `seq`, the rescue file is retired.
  A pending entry whose `seq` the journal holds with *different*
  content (seq reuse after replacement) is a conflict: the file is
  kept, nothing is overwritten or dropped, and `stale/1` surfaces it
  for the operator. A journal that still refuses the entries leaves
  the file in place and the load proceeds with what the journal has;
  the diversion is retried at the next start.

  ## Trust model

  Rescue files are trusted exactly as journal files are: they live
  under the same host user, behind the same filesystem boundary
  (0700 directory, 0600 files), and carry no signature — the journal's
  own files carry none either. A writer who can forge a rescue file
  can already forge the journal it reconciles into; provenance is the
  filesystem, for both.

  ## Retention policy

  A rescue file lives until it reconciles. Reconciled files are
  deleted at reconciliation. Unreconciled files are *never* deleted
  by the host: `stale/1` lists those untouched past
  `:agent_rescue_retention_ms` (default 7 days) so an operator can
  disposition them — the entries in them are, by construction,
  messages no store ever took.
  """

  alias CosmoHost.Agent.Journal

  @default_retention_ms 7 * 24 * 60 * 60 * 1_000

  @doc "The rescue directory."
  @spec dir() :: String.t()
  def dir do
    Application.get_env(:cosmo_host, :agent_rescue_dir) ||
      Path.expand("~/.omega-host/rescue")
  end

  @doc "How long an unreconciled rescue file may sit before `stale/1` names it."
  @spec retention_ms() :: pos_integer()
  def retention_ms do
    case Application.get_env(:cosmo_host, :agent_rescue_retention_ms) do
      n when is_integer(n) and n > 0 -> n
      _other -> @default_retention_ms
    end
  end

  @doc "The rescue file of a session."
  @spec path(String.t()) :: String.t()
  def path(session_id) do
    name =
      :crypto.hash(:sha256, session_id)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    Path.join(dir(), "s-" <> name <> ".jsonl")
  end

  @doc """
  Divert stamped journal entries to the session's rescue file.
  Entries whose `seq` the file already holds are not written again.
  """
  @spec divert(String.t(), [Journal.entry()]) :: :ok | {:error, term()}
  def divert(session_id, entries) do
    entries = Enum.filter(entries, &is_integer(&1["seq"]))

    if entries == [] do
      :ok
    else
      locked(session_id, fn ->
        held = pending_seqs(session_id)

        fresh =
          entries
          |> Enum.reject(&Map.has_key?(held, &1["seq"]))
          |> Enum.uniq_by(& &1["seq"])

        if fresh == [], do: :ok, else: append_lines(session_id, fresh)
      end)
    end
  end

  @doc "The session's rescued entries, oldest first, one per `seq`."
  @spec pending(String.t()) :: {:ok, [Journal.entry()]} | {:error, term()}
  def pending(session_id) do
    case File.read(path(session_id)) do
      {:ok, body} ->
        entries =
          body
          |> String.split("\n", trim: true)
          |> Enum.map(&decode/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq_by(& &1["seq"])
          |> Enum.sort_by(& &1["seq"])

        {:ok, entries}

      {:error, :enoent} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Reconcile a session's rescue file into `journal`, whose current
  records are `records`: pending entries the journal does not hold
  are appended, and when the journal then holds them all, the rescue
  file is retired. Returns the journal's records with the reconciled
  entries merged in, oldest first. A journal that refuses the append
  leaves the file in place and the given records are returned
  unchanged — reconciliation never fails a load.
  """
  @spec reconcile(String.t(), module(), [Journal.entry()]) :: {:ok, [Journal.entry()]}
  def reconcile(session_id, journal, records) do
    case pending(session_id) do
      {:ok, []} ->
        {:ok, records}

      {:ok, rescued} ->
        held = Map.new(records, &{&1["seq"], &1})

        # A rescued entry is held only when the journal holds an
        # equivalent entry at its seq. Seq presence alone is not
        # equivalence: after a store replacement seqs are reused, and
        # retiring over a divergent entry would drop it silently.
        {missing, conflict?} =
          Enum.reduce(rescued, {[], false}, fn entry, {missing, conflict?} ->
            case Map.fetch(held, entry["seq"]) do
              :error -> {[entry | missing], conflict?}
              {:ok, held_entry} -> {missing, conflict? or not equivalent?(held_entry, entry)}
            end
          end)

        missing = Enum.reverse(missing)

        cond do
          missing == [] and not conflict? ->
            _ = retire(session_id)
            {:ok, records}

          missing == [] ->
            # Divergent entries stay in the file for operator
            # disposition (stale/1 surfaces them); nothing is dropped.
            {:ok, records}

          true ->
            case journal.append(session_id, missing) do
              :ok ->
                # The file journal leases its writer: an out-of-session
                # append releases it, or the session that starts next is
                # refused with :locked (the Checkpoints pattern).
                if journal in [Journal.File, Journal.Tee],
                  do: Journal.File.close(session_id)

                merged = Enum.sort_by(records ++ missing, & &1["seq"])

                if conflict?,
                  do: {:ok, merged},
                  else:
                    (
                      retire(session_id)
                      {:ok, merged}
                    )

              {:error, _reason} ->
                {:ok, records}
            end
        end

      {:error, _reason} ->
        {:ok, records}
    end
  end

  @doc "Remove a session's rescue file, reconciled or not."
  @spec retire(String.t()) :: :ok
  def retire(session_id) do
    case File.rm(path(session_id)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, _reason} -> :ok
    end
  end

  @doc "Whether a session has an unreconciled rescue file."
  @spec rescued?(String.t()) :: boolean()
  def rescued?(session_id), do: File.regular?(path(session_id))

  @doc """
  The rescue files untouched past the retention window, oldest first:
  `%{"path" => _, "mtime" => _, "entries" => n, "stale" => true}`.
  Listing only — this never deletes.
  """
  @spec stale(keyword()) :: [map()]
  def stale(opts \\ []) do
    retention = Keyword.get(opts, :retention_ms, retention_ms())
    now = Keyword.get(opts, :now, System.system_time(:millisecond))
    cutoff = now - retention

    case File.ls(dir()) do
      {:ok, names} ->
        names
        |> Enum.filter(&String.ends_with?(&1, ".jsonl"))
        |> Enum.map(fn name ->
          file = Path.join(dir(), name)

          case File.stat(file, time: :posix) do
            {:ok, %{mtime: mtime}} ->
              %{
                "path" => file,
                "mtime" => mtime * 1_000,
                "entries" => count_entries(file),
                "stale" => mtime * 1_000 <= cutoff
              }

            _other ->
              nil
          end
        end)
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(& &1["stale"])
        |> Enum.sort_by(& &1["mtime"])

      {:error, _reason} ->
        []
    end
  end

  defp count_entries(file) do
    case File.read(file) do
      {:ok, body} -> body |> String.split("\n", trim: true) |> length()
      _other -> 0
    end
  end

  # Equivalence for reconciliation: the stamp's volatile handles
  # (the generated entry id, the wall-clock stamp) may differ between
  # a diverted write and its accepted retry; the payload may not.
  defp equivalent?(held, rescued) do
    volatile = ["id", "at"]
    Map.drop(held, volatile) == Map.drop(rescued, volatile)
  end

  defp pending_seqs(session_id) do
    case pending(session_id) do
      {:ok, entries} -> Map.new(entries, &{&1["seq"], true})
      {:error, _reason} -> %{}
    end
  end

  defp append_lines(session_id, entries) do
    file = path(session_id)
    dir = Path.dirname(file)
    body = Enum.map_join(entries, "\n", &Jason.encode!/1) <> "\n"

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700),
         :ok <- ensure_private_file(file),
         :ok <- append_sync(file, body),
         :ok <- File.chmod(file, 0o600) do
      :ok
    end
  end

  # The file carries its private mode before any journal content is
  # written to it: an empty 0600 file exposes nothing, where a body
  # written under the umask and chmod'd afterwards would sit
  # world-readable for the window between write and chmod.
  defp ensure_private_file(file) do
    if File.regular?(file) do
      File.chmod(file, 0o600)
    else
      with :ok <- File.write(file, ""), do: File.chmod(file, 0o600)
    end
  end

  defp append_sync(file, body) do
    case :file.open(file, [:append, :raw]) do
      {:ok, fd} ->
        result =
          with :ok <- :file.write(fd, body), do: :file.sync(fd)

        _ = :file.close(fd)
        result

      {:error, _} = error ->
        error
    end
  end

  # A line counts as a rescued entry only in journal-entry shape:
  # an integer seq and a string kind. Anything else in the file is
  # ignored rather than journalled.
  defp decode(line) do
    case Jason.decode(line) do
      {:ok, %{"seq" => seq, "kind" => kind} = entry}
      when is_integer(seq) and is_binary(kind) ->
        entry

      _other ->
        nil
    end
  end

  defp locked(session_id, fun),
    do: :global.trans({{__MODULE__, :rescue, session_id}, self()}, fun, [node()])
end
