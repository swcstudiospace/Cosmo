defmodule CosmoHost.Agent.Workspace do
  @moduledoc """
  The one directory the workspace tools work in (`:agent_workspace`), and the
  lines of its files each session has been shown.

  Paths are relative to the root and may not climb out of it or pass through a
  symlink. A file is changed only by compare-and-swap on the hash the model
  read, only on lines it was shown (decided by the proved kernel's edit check),
  and through a temporary file that is renamed over it. Writes under `.git` are
  refused.

  Shown lines live in this process and die with the session process: after a
  restart the model reads again.
  """

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Native

  import Bitwise

  @max_file 262_144
  @default_lines 2_000
  # Leaves room for the header within the engine's 64 KiB tool result cap.
  @max_output 60_000
  @max_entries 1_000
  @max_matches 200
  @max_search_output 48_000
  @max_search_file 1_048_576
  @max_search_bytes 67_108_864
  @max_search_files 20_000
  @max_preview 300
  @max_edits 256
  @max_files_per_session 256

  @type result :: {:ok, String.t()} | {:error, String.t()}

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @doc "The configured root, or nil when it is unset, missing or `/`."
  @spec root() :: String.t() | nil
  def root do
    case Application.get_env(:cosmo_host, :agent_workspace) do
      path when is_binary(path) and path != "" ->
        root = Path.expand(path)
        if root != "/" and File.dir?(root), do: root

      _ ->
        nil
    end
  end

  # ------------------------------------------------------------------
  # Operations

  @doc "Numbered lines of a file with the hash of the whole file."
  @spec read(String.t(), String.t(), pos_integer(), pos_integer() | nil) :: result()
  def read(session_id, path, offset, limit) do
    with {:ok, root} <- require_root(),
         {:ok, abs, rel} <- resolve(root, path),
         {:ok, data, _mode} <- load(abs) do
      lines = lines(data)
      total = length(lines)

      if offset > max(total, 1) do
        {:error, "offset #{offset} is past the end of the file (#{total} lines)"}
      else
        {text, shown} =
          lines
          |> Enum.drop(offset - 1)
          |> Enum.take(limit || @default_lines)
          |> render(offset)

        hash = hash(data)
        record(session_id, abs, hash, {offset - 1, offset - 1 + shown})

        range =
          cond do
            total == 0 -> "empty file"
            shown == 0 -> "no whole line of #{total} shown"
            true -> "lines #{offset}-#{offset + shown - 1} of #{total}"
          end

        {:ok, "path: #{rel}\nsha256: #{hash}\n#{range}\n#{text}"}
      end
    end
  end

  @doc "The entries of one directory: `name/` for a directory, `name@` for a symlink."
  @spec list(String.t()) :: result()
  def list(path) do
    with {:ok, root} <- require_root(),
         {:ok, abs, _rel} <- resolve(root, path),
         {:ok, names} <- File.ls(abs) do
      {shown, rest} = names |> Enum.sort() |> Enum.split(@max_entries)

      entries =
        Enum.map(shown, fn name ->
          case File.lstat(Path.join(abs, name)) do
            {:ok, %{type: :directory}} -> printable(name) <> "/"
            {:ok, %{type: :symlink}} -> printable(name) <> "@"
            {:ok, %{size: size}} -> "#{printable(name)} (#{size} bytes)"
            {:error, _} -> printable(name)
          end
        end)

      more = if rest == [], do: [], else: ["[#{length(rest)} more entries not shown]"]
      {:ok, Enum.join(entries ++ more, "\n")}
    else
      {:error, reason} when is_atom(reason) -> {:error, "cannot list: #{posix(reason)}"}
      error -> error
    end
  end

  @doc "Lines matching a regular expression, in text files under `path`."
  @spec search(String.t(), String.t(), String.t() | nil) :: result()
  def search(pattern, path, glob) do
    with {:ok, root} <- require_root(),
         {:ok, abs, rel} <- resolve(root, path),
         {:ok, regex} <- compile(pattern),
         {:ok, filter} <- glob_filter(glob) do
      acc = %{matches: [], count: 0, size: 0, files: 0, bytes: 0, skipped: 0, capped: false}
      acc = walk(abs, rel, regex, filter, acc)

      notes =
        [
          acc.capped && "[search stopped at a limit; narrow the path, glob or pattern]",
          acc.skipped > 0 && "[#{acc.skipped} large files skipped]",
          acc.count == 0 && "no matches"
        ]
        |> Enum.filter(& &1)

      {:ok, Enum.join(Enum.reverse(acc.matches) ++ notes, "\n")}
    end
  end

  @doc """
  Replace runs of shown lines. Each edit is `[start, end, text]` with 1-based,
  inclusive line numbers; `end = start - 1` inserts before line `start`.
  """
  @spec edit(String.t(), String.t(), String.t(), list()) :: result()
  def edit(session_id, path, hash, edits) do
    with {:ok, root} <- require_root(),
         {:ok, abs, rel} <- resolve(root, path),
         :ok <- writable(rel),
         {:ok, edits} <- parse_edits(edits) do
      locked(abs, fn ->
        with {:ok, data, mode} <- load(abs),
             :ok <- unchanged(data, hash),
             lines = lines(data),
             :ok <- check_edit(session_id, abs, hash, length(lines), edits),
             new = splice(data, lines, edits),
             :ok <- replace(abs, new, mode, hash) do
          {:ok, "edited #{rel}\nsha256: #{hash(new)}\nRead it again before editing further."}
        end
      end)
    end
  end

  @doc """
  Create a file (`hash` is `"absent"`) or replace a whole one, which needs every
  line of it to have been shown.
  """
  @spec write(String.t(), String.t(), String.t(), String.t()) :: result()
  def write(session_id, path, hash, content) do
    with {:ok, root} <- require_root(),
         {:ok, abs, rel} <- resolve(root, path),
         :ok <- writable(rel),
         :ok <- not_root(rel) do
      locked(abs, fn -> do_write(session_id, abs, rel, hash, content) end)
    end
  end

  defp do_write(_session_id, abs, rel, "absent", content) do
    with :ok <- make_parents(abs),
         :ok <- create(abs, content) do
      {:ok, "created #{rel}\nsha256: #{hash(content)}"}
    end
  end

  defp do_write(session_id, abs, rel, hash, content) do
    with {:ok, data, mode} <- load(abs),
         :ok <- unchanged(data, hash),
         total = length(lines(data)),
         :ok <- check_edit(session_id, abs, hash, total, [{0, total, content}]),
         :ok <- replace(abs, content, mode, hash) do
      {:ok, "wrote #{rel}\nsha256: #{hash(content)}"}
    end
  end

  # ------------------------------------------------------------------
  # Paths

  defp require_root do
    case root() do
      nil -> {:error, "no workspace is configured"}
      root -> {:ok, root}
    end
  end

  @doc "The absolute and root-relative forms of a path confined to `root`."
  @spec resolve(String.t(), term()) :: {:ok, String.t(), String.t()} | {:error, String.t()}
  def resolve(root, path) when is_binary(path) do
    with false <- String.contains?(path, <<0>>),
         :relative <- Path.type(path),
         false <- ".." in Path.split(path),
         {:ok, safe} <- Path.safe_relative(path, root),
         parts = safe |> Path.split() |> Enum.reject(&(&1 == ".")),
         :ok <- no_symlink(root, parts) do
      {:ok, Path.join([root | parts]), Enum.join(parts, "/")}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, "refused: the path must be relative and stay inside the workspace"}
    end
  end

  def resolve(_root, _path), do: {:error, "path must be a string"}

  defp no_symlink(_at, []), do: :ok

  defp no_symlink(at, [part | rest]) do
    at = Path.join(at, part)

    case File.lstat(at) do
      {:ok, %{type: :symlink}} -> {:error, "refused: the path goes through a symlink"}
      {:ok, _} -> no_symlink(at, rest)
      {:error, reason} when reason in [:enoent, :enotdir] -> :ok
      {:error, reason} -> {:error, "cannot inspect the path: #{posix(reason)}"}
    end
  end

  defp writable(rel) do
    if rel |> Path.split() |> Enum.any?(&(String.downcase(&1) == ".git")),
      do: {:error, "refused: writes under .git are not allowed"},
      else: :ok
  end

  defp not_root(""), do: {:error, "path must name a file"}
  defp not_root(_rel), do: :ok

  # ------------------------------------------------------------------
  # Files

  defp load(abs) do
    case File.lstat(abs) do
      {:ok, %{type: :regular, size: size, mode: mode}} when size <= @max_file ->
        case File.read(abs) do
          {:ok, data} ->
            if text?(data),
              do: {:ok, data, mode},
              else: {:error, "not a UTF-8 text file"}

          {:error, reason} ->
            {:error, "cannot read: #{posix(reason)}"}
        end

      {:ok, %{type: :regular, size: size}} ->
        {:error, "the file is #{size} bytes; the limit is #{@max_file}"}

      {:ok, _} ->
        {:error, "not a regular file"}

      {:error, reason} ->
        {:error, "cannot read: #{posix(reason)}"}
    end
  end

  defp text?(data), do: :binary.match(data, <<0>>) == :nomatch and String.valid?(data)

  # Lines keep their terminator; only the last one can lack it.
  defp lines(data) do
    {whole, [last]} = data |> :binary.split("\n", [:global]) |> Enum.split(-1)
    Enum.map(whole, &(&1 <> "\n")) ++ if(last == "", do: [], else: [last])
  end

  defp hash(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp unchanged(data, hash) do
    if hash(data) == hash,
      do: :ok,
      else: {:error, "the file changed since that hash; read it again"}
  end

  # The numbered text and how many lines of it are whole, hence shown.
  defp render(lines, offset) do
    {out, _size, shown} =
      Enum.reduce_while(lines, {[], 0, 0}, fn line, {out, size, shown} ->
        text = "#{offset + shown}|#{chomp(line)}\n"
        size = size + byte_size(text)

        cond do
          size <= @max_output ->
            {:cont, {[out, text], size, shown + 1}}

          shown == 0 ->
            cut = String.slice(text, 0, 2_000)
            {:halt, {[cut, "\n[line too long to show; it cannot be edited]\n"], size, 0}}

          true ->
            {:halt, {[out, "[output limit reached; continue with offset]\n"], size, shown}}
        end
      end)

    {IO.iodata_to_binary(out), shown}
  end

  defp chomp(line), do: line |> String.trim_trailing("\n") |> String.trim_trailing("\r")

  defp parse_edits(edits)
       when is_list(edits) and edits != [] and length(edits) <= @max_edits do
    parsed =
      Enum.map(edits, fn
        [first, last, text]
        when is_integer(first) and is_integer(last) and is_binary(text) and first >= 1 and
               last >= first - 1 and last < 1_000_000_000 ->
          {first - 1, last, text}

        _ ->
          nil
      end)

    if Enum.any?(parsed, &is_nil/1), do: bad_edits(), else: {:ok, parsed}
  end

  defp parse_edits(_edits), do: bad_edits()

  defp bad_edits do
    {:error,
     "edits must be 1 to #{@max_edits} items [start, end, text] with 1-based inclusive " <>
       "line numbers (end = start - 1 inserts before start)"}
  end

  defp check_edit(session_id, abs, hash, total, edits) do
    spans = Enum.map(edits, fn {first, last, _text} -> {first, last} end)

    case shown(session_id, abs, hash) do
      {:ok, runs} ->
        case Native.edit_check(total, relevant(runs, spans), spans) do
          {:ok, :accepted} ->
            :ok

          {:error, {reason, edit, line}} ->
            {:error,
             "refused by the edit check: #{reason} (edit #{edit + 1}, line #{line + 1}). " <>
               "Only lines shown by workspace_read for this hash can be changed."}
        end

      :error ->
        {:error, "read the file with workspace_read before changing it"}
    end
  end

  # The kernel takes at most 4096 runs; a part is in one run or in none, so only
  # the runs holding each part's first line (or the line before an insertion) count.
  defp relevant(runs, spans) do
    anchors =
      Enum.map(spans, fn
        {first, last} when first < last -> first
        {first, _last} -> max(first - 1, 0)
      end)

    Enum.filter(runs, fn {first, last} -> Enum.any?(anchors, &(&1 >= first and &1 < last)) end)
  end

  defp splice(data, lines, edits) do
    crlf? = :binary.match(data, "\r\n") != :nomatch

    {parts, rest, _at} =
      Enum.reduce(edits, {[], lines, 0}, fn {first, last, text}, {parts, rest, at} ->
        {before, rest} = Enum.split(rest, first - at)
        rest = Enum.drop(rest, last - first)
        {[replacement(text, crlf?), before | parts], rest, last}
      end)

    chunks =
      [rest | parts]
      |> Enum.reverse()
      |> Enum.concat()
      |> Enum.reject(&(&1 == ""))

    out = chunks |> terminate() |> IO.iodata_to_binary()

    # A file without a final newline stays without one.
    if data != "" and not String.ends_with?(data, "\n"),
      do: out |> String.trim_trailing("\n") |> String.trim_trailing("\r"),
      else: out
  end

  defp replacement("", _crlf?), do: [""]

  defp replacement(text, crlf?) do
    text = if String.ends_with?(text, "\n"), do: text, else: text <> "\n"

    if crlf?,
      do: [text |> String.replace("\r\n", "\n") |> String.replace("\n", "\r\n")],
      else: [text]
  end

  # Every chunk that another follows must end its line.
  defp terminate([]), do: []
  defp terminate([last]), do: [last]

  defp terminate([chunk | rest]) do
    chunk = if String.ends_with?(chunk, "\n"), do: chunk, else: chunk <> "\n"
    [chunk | terminate(rest)]
  end

  # One change to a file at a time on this node.
  defp locked(abs, fun), do: :global.trans({{__MODULE__, abs}, self()}, fun, [node()])

  defp make_parents(abs) do
    case File.mkdir_p(Path.dirname(abs)) do
      :ok -> :ok
      {:error, reason} -> {:error, "cannot create the directory: #{posix(reason)}"}
    end
  end

  # A hard link fails when the name exists, so creating never overwrites.
  defp create(abs, content) do
    with_temp(abs, content, 0o644, fn temp ->
      case :file.make_link(temp, abs) do
        :ok -> :ok
        {:error, :eexist} -> {:error, "the file exists; read it and pass its hash"}
        {:error, reason} -> {:error, "cannot write: #{posix(reason)}"}
      end
    end)
  end

  defp replace(abs, content, mode, expected) do
    with_temp(abs, content, mode &&& 0o7777, fn temp ->
      # Again, as late as possible, for changes made outside this process.
      with {:ok, data, _mode} <- load(abs),
           :ok <- unchanged(data, expected) do
        case File.rename(temp, abs) do
          :ok -> :ok
          {:error, reason} -> {:error, "cannot write: #{posix(reason)}"}
        end
      end
    end)
  end

  defp with_temp(abs, content, mode, fun) do
    name = ".cosmo-tmp-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    temp = Path.join(Path.dirname(abs), name)

    try do
      with :ok <- File.write(temp, content, [:exclusive]),
           :ok <- File.chmod(temp, mode) do
        fun.(temp)
      else
        {:error, reason} -> {:error, "cannot write: #{posix(reason)}"}
      end
    after
      _ = File.rm(temp)
    end
  end

  defp posix(reason), do: reason |> :file.format_error() |> to_string()

  defp printable(name), do: String.replace_invalid(name)

  # ------------------------------------------------------------------
  # Search

  defp compile(pattern) when is_binary(pattern) and pattern != "" do
    case Regex.compile(pattern, "u") do
      {:ok, regex} -> {:ok, regex}
      {:error, {reason, at}} -> {:error, "bad pattern: #{reason} at #{at}"}
    end
  end

  defp compile(_pattern), do: {:error, "pattern must be a non-empty string"}

  defp glob_filter(nil), do: {:ok, fn _rel -> true end}

  defp glob_filter(glob) when is_binary(glob) and glob != "" do
    source =
      ~r/\*\*\/|\*\*|\*|\?|\{[^{}]*\}|[^*?{]+|\{/
      |> Regex.scan(glob)
      |> Enum.map_join(fn
        ["**/"] -> "(?:.*/)?"
        ["**"] -> ".*"
        ["*"] -> "[^/]*"
        ["?"] -> "[^/]"
        ["{"] -> "\\{"
        ["{" <> rest] -> alternatives(rest)
        [literal] -> Regex.escape(literal)
      end)

    case Regex.compile("\\A" <> source <> "\\z", "u") do
      {:ok, regex} ->
        # A glob without a slash names files in any directory.
        if String.contains?(glob, "/"),
          do: {:ok, &Regex.match?(regex, &1)},
          else: {:ok, &Regex.match?(regex, Path.basename(&1))}

      {:error, _} ->
        {:error, "bad glob"}
    end
  end

  defp glob_filter(_glob), do: {:error, "glob must be a non-empty string"}

  defp alternatives(rest) do
    choices = rest |> String.trim_trailing("}") |> String.split(",")
    "(?:" <> Enum.map_join(choices, "|", &Regex.escape/1) <> ")"
  end

  defp walk(_abs, _rel, _regex, _filter, %{capped: true} = acc), do: acc

  defp walk(abs, rel, regex, filter, acc) do
    case File.lstat(abs) do
      {:ok, %{type: :directory}} ->
        case File.ls(abs) do
          {:ok, names} ->
            names
            |> Enum.sort()
            |> Enum.reject(&(String.downcase(&1) == ".git"))
            |> Enum.reduce(acc, fn name, acc ->
              child = if rel == "", do: name, else: rel <> "/" <> name
              walk(Path.join(abs, name), child, regex, filter, acc)
            end)

          {:error, _} ->
            acc
        end

      {:ok, %{type: :regular, size: size}} ->
        cond do
          not (String.valid?(rel) and filter.(rel)) -> acc
          size > @max_search_file -> %{acc | skipped: acc.skipped + 1}
          true -> scan(abs, rel, size, regex, acc)
        end

      _symlink_or_special ->
        acc
    end
  end

  defp scan(abs, rel, size, regex, acc) do
    acc = %{acc | files: acc.files + 1, bytes: acc.bytes + size}

    cond do
      acc.files > @max_search_files or acc.bytes > @max_search_bytes ->
        %{acc | capped: true}

      true ->
        case File.read(abs) do
          {:ok, data} -> if text?(data), do: match_lines(data, rel, regex, acc), else: acc
          {:error, _} -> acc
        end
    end
  end

  defp match_lines(data, rel, regex, acc) do
    data
    |> lines()
    |> Enum.with_index(1)
    |> Enum.reduce_while(acc, fn {line, number}, acc ->
      line = chomp(line)

      if Regex.match?(regex, line) do
        entry = "#{rel}:#{number}: #{String.slice(line, 0, @max_preview)}"
        size = acc.size + byte_size(entry) + 1

        if acc.count >= @max_matches or size > @max_search_output,
          do: {:halt, %{acc | capped: true}},
          else: {:cont, %{acc | matches: [entry | acc.matches], count: acc.count + 1, size: size}}
      else
        {:cont, acc}
      end
    end)
  end

  # ------------------------------------------------------------------
  # Shown lines

  defp record(session_id, abs, hash, run) do
    pid = Agent.whereis(session_id)
    GenServer.call(__MODULE__, {:record, session_id, pid, abs, hash, run})
  end

  defp shown(session_id, abs, hash),
    do: GenServer.call(__MODULE__, {:shown, session_id, abs, hash})

  @impl true
  def init(_arg), do: {:ok, %{sessions: %{}, monitors: %{}}}

  @impl true
  def handle_call({:record, session_id, pid, abs, hash, run}, _from, state) do
    state = monitor(state, session_id, pid)
    files = Map.get(state.sessions, session_id, %{})
    files = if map_size(files) >= @max_files_per_session, do: %{}, else: files
    files = Map.update(files, {abs, hash}, merge([], run), &merge(&1, run))
    {:reply, :ok, put_in(state.sessions[session_id], files)}
  end

  def handle_call({:shown, session_id, abs, hash}, _from, state) do
    {:reply, Map.fetch(Map.get(state.sessions, session_id, %{}), {abs, hash}), state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    {session_id, monitors} = Map.pop(state.monitors, ref)
    {:noreply, %{state | monitors: monitors, sessions: Map.delete(state.sessions, session_id)}}
  end

  defp monitor(state, _session_id, nil), do: state

  defp monitor(state, session_id, pid) do
    if session_id in Map.values(state.monitors),
      do: state,
      else: put_in(state.monitors[Process.monitor(pid)], session_id)
  end

  # Sorted runs that neither overlap nor touch, as the kernel expects.
  defp merge(runs, {first, first}), do: runs

  defp merge(runs, run) do
    [run | runs]
    |> Enum.sort()
    |> Enum.reduce([], fn
      {first, last}, [{from, to} | done] when first <= to -> [{from, max(to, last)} | done]
      next, done -> [next | done]
    end)
    |> Enum.reverse()
  end
end
