defmodule CosmoHost.Agent.Workspace do
  @moduledoc """
  The one directory the workspace tools work in (`:agent_workspace`), and the
  lines of its files each session has been shown.

  Paths are relative to the root and may not climb out of it, pass through a
  symlink or name anything under `.git`. Files are reached only through the
  `fs_*` NIFs of `CosmoHost.Native`, which hold that even while a shell job
  renames things in the same directory. A file is changed only by
  compare-and-swap on the hash the model read, only on lines it was shown
  (decided by the proved kernel's edit check), and through a temporary file that
  is swapped in; a file changed meanwhile is swapped back. A filesystem without
  exchange (renameat2) takes a plain rename, and there what a shell job writes
  between the last comparison and the rename is lost.

  Shown lines live in this process and die with the session process: after a
  restart the model reads again.

  With `CosmoHost.Agent.Guests` configured, the files are those of the session's
  guest (`CosmoHost.Agent.Guests.Files`) instead of the configured directory;
  paths, hashes and shown lines work the same.
  """

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Guests
  alias CosmoHost.Native

  @max_file 262_144
  @default_lines 2_000
  # Leaves room for the header within the engine's 64 KiB tool result cap.
  @max_output 60_000
  @max_entries 1_000
  # `fs_list` gives more than this many only when the directory holds more.
  @max_listed 100_000
  @max_matches 200
  @max_search_output 48_000
  @max_search_file 1_048_576
  @max_search_bytes 67_108_864
  @max_search_files 20_000
  @max_preview 300
  # Bytes of a search pattern or glob, the backtracking one match may take, and
  # the time a whole search may take.
  @max_pattern 1_000
  @match_limit 100_000
  @search_ms 20_000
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
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         {:ok, data, _mode} <- load(root, parts) do
      abs = absolute(root, rel)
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
  @spec list(String.t(), String.t() | nil) :: result()
  def list(path, session_id \\ nil) do
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, _rel} <- resolve(path) do
      case fs_list(root, parts) do
        {:ok, found} ->
          {shown, rest} = found |> Enum.sort() |> Enum.split(@max_entries)

          entries =
            Enum.map(shown, fn
              {name, :directory, _size} -> printable(name) <> "/"
              {name, :symlink, _size} -> printable(name) <> "@"
              {name, _kind, size} -> "#{printable(name)} (#{size} bytes)"
            end)

          at_least = if length(found) > @max_listed, do: "at least "

          more =
            if rest == [],
              do: [],
              else: ["[#{at_least}#{length(rest)} more entries not shown]"]

          {:ok, Enum.join(entries ++ more, "\n")}

        {:error, fault} ->
          {:error, explain("list", fault)}
      end
    end
  end

  @doc "Lines matching a regular expression, in text files under `path`."
  @spec search(String.t(), String.t(), String.t() | nil, String.t() | nil) :: result()
  def search(pattern, path, glob, session_id \\ nil) do
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         {:ok, regex} <- compile(pattern),
         {:ok, filter} <- glob_filter(glob) do
      acc = %{
        root: root,
        regex: regex,
        filter: filter,
        deadline: System.monotonic_time(:millisecond) + @search_ms,
        matches: [],
        count: 0,
        size: 0,
        files: 0,
        bytes: 0,
        skipped: 0,
        capped: false,
        truncated: false
      }

      search_from(parts, rel, acc)
    end
  end

  defp search_from(parts, rel, acc) do
    case fs_list(acc.root, parts) do
      {:ok, entries} -> {:ok, report(walk_listing(entries, parts, rel, acc))}
      {:error, :not_directory} -> {:ok, report(visit(parts, rel, 0, acc))}
      {:error, fault} -> {:error, explain("search", fault)}
    end
  catch
    :throw, :costly -> {:error, "the pattern or glob is too costly to match; simplify it"}
  end

  defp report(acc) do
    notes =
      [
        (acc.capped or acc.truncated) &&
          "[search stopped at a limit; narrow the path, glob or pattern]",
        acc.skipped > 0 && "[#{acc.skipped} large files skipped]",
        acc.count == 0 && "no matches"
      ]
      |> Enum.filter(& &1)

    Enum.join(Enum.reverse(acc.matches) ++ notes, "\n")
  end

  @doc """
  Replace runs of shown lines. Each edit is `[start, end, text]` with 1-based,
  inclusive line numbers; `end = start - 1` inserts before line `start`.
  """
  @spec edit(String.t(), String.t(), String.t(), list()) :: result()
  def edit(session_id, path, hash, edits) do
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         {:ok, edits} <- parse_edits(edits) do
      abs = absolute(root, rel)

      locked(abs, fn ->
        with {:ok, data, mode} <- load(root, parts),
             :ok <- unchanged(data, hash),
             lines = lines(data),
             :ok <- check_edit(session_id, abs, hash, length(lines), edits),
             new = splice(data, lines, edits),
             :ok <- storable(new),
             :ok <- replace(root, parts, new, mode, data) do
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
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         :ok <- not_root(rel) do
      abs = absolute(root, rel)

      locked(abs, fn ->
        case hash do
          "absent" -> create(root, parts, rel, content)
          _ -> overwrite(session_id, root, parts, rel, hash, content)
        end
      end)
    end
  end

  defp create(root, parts, rel, content) do
    with :ok <- storable(content),
         {:ok, :done} <- fs_create(root, parts, content) do
      {:ok, "created #{rel}\nsha256: #{hash(content)}"}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, fault} -> {:error, explain("write", fault)}
    end
  end

  defp overwrite(session_id, root, parts, rel, hash, content) do
    with :ok <- storable(content),
         {:ok, data, mode} <- load(root, parts),
         :ok <- unchanged(data, hash),
         total = length(lines(data)),
         abs = absolute(root, rel),
         :ok <- check_edit(session_id, abs, hash, total, [{0, total, content}]),
         :ok <- replace(root, parts, content, mode, data) do
      {:ok, "wrote #{rel}\nsha256: #{hash(content)}"}
    end
  end

  # ------------------------------------------------------------------
  # Paths

  # The directory, or the guest of the session.
  defp require_root(session_id) do
    cond do
      not Guests.enabled?() ->
        case root() do
          nil -> {:error, "no workspace is configured"}
          root -> {:ok, root}
        end

      is_binary(session_id) ->
        {:ok, {:guest, session_id}}

      true ->
        {:error, "a call without a session has no guest"}
    end
  end

  defp absolute({:guest, session_id}, rel),
    do: Path.join(["/guest", Guests.key(session_id), rel])

  defp absolute(root, rel), do: Path.join(root, rel)

  defp fs_list({:guest, session_id}, parts), do: Guests.Files.list(session_id, parts)
  defp fs_list(root, parts), do: Native.fs_list(root, parts)

  defp fs_read({:guest, session_id}, parts, max), do: Guests.Files.read(session_id, parts, max)
  defp fs_read(root, parts, max), do: Native.fs_read(root, parts, max)

  defp fs_create({:guest, session_id}, parts, content),
    do: Guests.Files.create(session_id, parts, content)

  defp fs_create(root, parts, content), do: Native.fs_create(root, parts, content, 0o644)

  defp fs_replace({:guest, session_id}, parts, content, _mode, expected),
    do: Guests.Files.replace(session_id, parts, content, expected)

  defp fs_replace(root, parts, content, mode, expected),
    do: Native.fs_replace(root, parts, content, mode, expected)

  # The names of a path under the root, and the root-relative path they spell.
  # Symlinks are refused where the file is opened, not here.
  defp resolve(path) when is_binary(path) do
    with false <- String.contains?(path, <<0>>),
         :relative <- Path.type(path),
         parts = path |> Path.split() |> Enum.reject(&(&1 == ".")),
         false <- ".." in parts,
         false <- Enum.any?(parts, &git?/1) do
      {:ok, parts, Enum.join(parts, "/")}
    else
      _ ->
        {:error, "refused: the path must be relative, stay inside the workspace and outside .git"}
    end
  end

  defp resolve(_path), do: {:error, "path must be a string"}

  defp git?(name), do: String.downcase(name) == ".git"

  defp not_root(""), do: {:error, "path must name a file"}
  defp not_root(_rel), do: :ok

  # ------------------------------------------------------------------
  # Files

  defp load(root, parts) do
    case fs_read(root, parts, @max_file) do
      {:ok, {data, mode}} ->
        if text?(data), do: {:ok, data, mode}, else: {:error, "not a UTF-8 text file"}

      {:error, fault} ->
        {:error, explain("read", fault)}
    end
  end

  defp replace(root, parts, content, mode, expected) do
    case fs_replace(root, parts, content, mode, expected) do
      {:ok, :done} -> :ok
      {:error, fault} -> {:error, explain("write", fault)}
    end
  end

  # A larger file, or one that is not text, could never be read, and so never
  # changed, again.
  defp storable(data) when byte_size(data) > @max_file,
    do: {:error, explain("write", {:too_large, byte_size(data)})}

  defp storable(data) do
    if text?(data),
      do: :ok,
      else: {:error, "refused: the content must be UTF-8 text without NUL"}
  end

  defp explain(_action, :symlink), do: "refused: the path goes through a symlink"
  defp explain(action, :not_directory), do: "cannot #{action}: not a directory"
  defp explain(_action, :not_regular), do: "not a regular file"
  defp explain(_action, :exists), do: "the file exists; read it and pass its hash"
  defp explain(_action, :changed), do: "the file changed since that hash; read it again"

  defp explain(_action, {:too_large, size}),
    do: "the file is #{size} bytes; the limit is #{@max_file}"

  defp explain(action, {:io, message}), do: "cannot #{action}: #{message}"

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
      else: {:error, explain("read", :changed)}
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
    eol = if :binary.match(data, "\r\n") == :nomatch, do: "\n", else: "\r\n"

    {parts, rest, _at} =
      Enum.reduce(edits, {[], lines, 0}, fn {first, last, text}, {parts, rest, at} ->
        {before, rest} = Enum.split(rest, first - at)
        rest = Enum.drop(rest, last - first)
        {[replacement(text, eol), before | parts], rest, last}
      end)

    chunks =
      [rest | parts]
      |> Enum.reverse()
      |> Enum.concat()
      |> Enum.reject(&(&1 == ""))

    out = chunks |> end_lines(eol) |> IO.iodata_to_binary()

    # A file without a final newline stays without one.
    if data != "" and not String.ends_with?(data, "\n"),
      do: out |> String.replace_suffix("\r\n", "\n") |> String.replace_suffix("\n", ""),
      else: out
  end

  defp replacement("", _eol), do: [""]

  defp replacement(text, eol) do
    text = if String.ends_with?(text, "\n"), do: text, else: text <> "\n"

    if eol == "\r\n",
      do: [text |> String.replace("\r\n", "\n") |> String.replace("\n", eol)],
      else: [text]
  end

  # Every chunk that another follows must end its line.
  defp end_lines([], _eol), do: []
  defp end_lines([last], _eol), do: [last]

  defp end_lines([chunk | rest], eol) do
    chunk = if String.ends_with?(chunk, "\n"), do: chunk, else: chunk <> eol
    [chunk | end_lines(rest, eol)]
  end

  # One change to a file at a time on this node.
  defp locked(abs, fun), do: :global.trans({{__MODULE__, abs}, self()}, fun, [node()])

  defp printable(name), do: String.replace_invalid(name)

  # ------------------------------------------------------------------
  # Search

  defp compile(pattern)
       when is_binary(pattern) and pattern != "" and byte_size(pattern) <= @max_pattern do
    case :re.compile(pattern, [:unicode, :ucp]) do
      {:ok, regex} -> {:ok, regex}
      {:error, {reason, at}} -> {:error, "bad pattern: #{reason} at #{at}"}
    end
  end

  defp compile(_pattern),
    do: {:error, "pattern must be a non-empty string of at most #{@max_pattern} bytes"}

  # Backtracking is bounded, so a hostile expression fails instead of spinning.
  defp matches?(regex, subject) do
    case :re.run(subject, regex, [:report_errors, capture: :none, match_limit: @match_limit]) do
      :match -> true
      :nomatch -> false
      {:error, _} -> throw(:costly)
    end
  end

  defp glob_filter(nil), do: {:ok, fn _rel -> true end}

  defp glob_filter(glob)
       when is_binary(glob) and glob != "" and byte_size(glob) <= @max_pattern do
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

    case :re.compile("\\A" <> source <> "\\z", [:unicode, :ucp]) do
      {:ok, regex} ->
        # A glob without a slash names files in any directory.
        if String.contains?(glob, "/"),
          do: {:ok, &matches?(regex, &1)},
          else: {:ok, &matches?(regex, Path.basename(&1))}

      {:error, _} ->
        {:error, "bad glob"}
    end
  end

  defp glob_filter(_glob),
    do: {:error, "glob must be a non-empty string of at most #{@max_pattern} bytes"}

  defp alternatives(rest) do
    choices = rest |> String.trim_trailing("}") |> String.split(",")
    "(?:" <> Enum.map_join(choices, "|", &Regex.escape/1) <> ")"
  end

  # A directory too large to list whole is searched as far as it was listed.
  defp walk_listing(entries, parts, rel, acc) do
    acc = %{acc | truncated: acc.truncated or length(entries) > @max_listed}
    walk(entries, parts, rel, acc)
  end

  defp walk(entries, parts, rel, acc) do
    entries
    |> Enum.reject(fn {name, _, _} -> String.valid?(name) and git?(name) end)
    |> Enum.sort()
    |> Enum.reduce_while(acc, fn {name, kind, size}, acc ->
      acc = if expired?(acc), do: %{acc | capped: true}, else: acc

      if acc.capped do
        {:halt, acc}
      else
        child = if rel == "", do: name, else: rel <> "/" <> name
        {:cont, enter(kind, parts ++ [name], child, size, acc)}
      end
    end)
  end

  defp enter(:directory, parts, rel, _size, acc) do
    case fs_list(acc.root, parts) do
      {:ok, entries} -> walk_listing(entries, parts, rel, acc)
      {:error, _} -> acc
    end
  end

  defp enter(:regular, parts, rel, size, acc), do: visit(parts, rel, size, acc)
  defp enter(_symlink_or_special, _parts, _rel, _size, acc), do: acc

  defp visit(parts, rel, size, acc) do
    cond do
      not (String.valid?(rel) and acc.filter.(rel)) ->
        acc

      size > @max_search_file ->
        %{acc | skipped: acc.skipped + 1}

      acc.files >= @max_search_files or acc.bytes + size > @max_search_bytes ->
        %{acc | capped: true}

      true ->
        scan(parts, rel, acc)
    end
  end

  defp scan(parts, rel, acc) do
    case fs_read(acc.root, parts, @max_search_file) do
      {:ok, {data, _mode}} ->
        acc = %{acc | files: acc.files + 1, bytes: acc.bytes + byte_size(data)}
        if text?(data), do: match_lines(data, rel, acc), else: acc

      {:error, {:too_large, _}} ->
        %{acc | skipped: acc.skipped + 1}

      {:error, _} ->
        acc
    end
  end

  defp expired?(acc), do: System.monotonic_time(:millisecond) > acc.deadline

  defp match_lines(data, rel, acc) do
    data
    |> lines()
    |> Enum.with_index(1)
    |> Enum.reduce_while(acc, fn {line, number}, acc ->
      line = chomp(line)

      cond do
        expired?(acc) ->
          {:halt, %{acc | capped: true}}

        matches?(acc.regex, line) ->
          entry = "#{rel}:#{number}: #{String.slice(line, 0, @max_preview)}"
          size = acc.size + byte_size(entry) + 1

          if acc.count >= @max_matches or size > @max_search_output,
            do: {:halt, %{acc | capped: true}},
            else:
              {:cont, %{acc | matches: [entry | acc.matches], count: acc.count + 1, size: size}}

        true ->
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

    # One entry per file: runs shown for an earlier hash of it are of no further use.
    runs =
      case files do
        %{^abs => {^hash, runs}} -> runs
        _ -> []
      end

    files =
      if map_size(files) >= @max_files_per_session and not is_map_key(files, abs),
        do: %{},
        else: files

    files = Map.put(files, abs, {hash, merge(runs, run)})
    {:reply, :ok, put_in(state.sessions[session_id], files)}
  end

  def handle_call({:shown, session_id, abs, hash}, _from, state) do
    case state.sessions do
      %{^session_id => %{^abs => {^hash, runs}}} -> {:reply, {:ok, runs}, state}
      _ -> {:reply, :error, state}
    end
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
