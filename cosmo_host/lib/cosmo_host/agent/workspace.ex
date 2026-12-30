defmodule CosmoHost.Agent.Workspace do
  @moduledoc """
  The one directory the workspace tools work in (`:agent_workspace`).

  Paths are relative to the root and may not climb out of it, pass through a
  symlink or name anything under `.git`. Files are reached only through the
  `fs_*` NIFs of `CosmoHost.Native`, which hold that even while a shell job
  renames things in the same directory. A file is changed only by
  compare-and-swap on the hash the model read, only on lines it was shown
  (decided by the proved kernel's edit check), and through a temporary file that
  is swapped in; a file changed meanwhile is swapped back. A filesystem without
  exchange (renameat2) takes a plain rename, and there what a shell job writes
  between the last comparison and the rename is lost.

  Which lines a session was shown is read from its journal
  (`CosmoHost.Agent.Shown`) and passed to `edit/5` and `write/5`.

  Secrets are masked (`CosmoHost.Agent.Redact`) in what is read and searched,
  and what was masked cannot be replaced. Hashes are those of the real bytes.

  With `CosmoHost.Agent.Guests` configured, the files are those of the session's
  guest (`CosmoHost.Agent.Guests.Files`) instead of the configured directory;
  paths, hashes and shown lines work the same.

  A directory that holds, or lies in, the host's secrets or the session journal
  is refused: there is then no workspace.
  """

  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Redact
  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Verifier
  alias CosmoHost.Agent.Workspaces
  alias CosmoHost.Connections
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Native
  alias CosmoHost.SessionProvider
  alias CosmoHostWeb.Plugs.OperatorAuth

  require Logger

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

  @type result :: {:ok, String.t()} | {:error, String.t()}

  @doc "The configured root, or nil when it is unset, missing, `/` or refused."
  @spec root() :: String.t() | nil
  def root do
    case configured() do
      root when is_binary(root) ->
        case secret_at(root) do
          nil -> root
          secret -> refuse(root, secret)
        end

      nil ->
        case allowed() do
          [%{path: path} | _] -> path
          [] -> nil
        end
    end
  end

  @doc """
  The workspace choices offered to the chat: every legitimate directory of
  `:agent_workspaces`, else the legacy `:agent_workspace`, as
  `%{label: basename, path: absolute path}`. Missing, `/` and secret-holding
  directories are left out, and no path appears twice.
  """
  @spec allowed() :: [%{label: String.t(), path: String.t()}]
  def allowed do
    configured_paths()
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.map(&Path.expand/1)
    |> Enum.filter(&(&1 != "/" and File.dir?(&1)))
    |> Enum.reject(&refused?/1)
    |> Enum.uniq()
    |> Enum.map(&%{label: Path.basename(&1), path: &1})
  end

  @doc "The expanded workspace when it is one of `allowed/0`, else an error."
  @spec resolve_workspace(term()) :: {:ok, String.t()} | {:error, :invalid_workspace}
  def resolve_workspace(path) when is_binary(path) do
    expanded = Path.expand(path)

    if Enum.any?(allowed(), &(&1.path == expanded)),
      do: {:ok, expanded},
      else: {:error, :invalid_workspace}
  end

  def resolve_workspace(_path), do: {:error, :invalid_workspace}

  @doc """
  The workspace a session works in: its recorded one when still allowed,
  else the default root. Guests keep their own files, so this is nil for
  them.
  """
  @spec root_for(String.t() | nil) :: String.t() | nil
  def root_for(session_id) do
    if Guests.enabled?() do
      nil
    else
      case Workspaces.get(session_id) do
        path when is_binary(path) ->
          if Enum.any?(allowed(), &(&1.path == path)), do: path, else: root()

        _none ->
          root()
      end
    end
  end

  @doc "Why the configured directory is refused, or nil when it is not."
  @spec refusal() :: String.t() | nil
  def refusal do
    with root when is_binary(root) <- configured(),
         secret when is_binary(secret) <- secret_at(root),
         do: refusal(root, secret)
  end

  @doc """
  Whether either path is, or is reached through, something in the other: the
  paths as written and every step on the way to them, links followed.
  """
  @spec overlaps?(Path.t(), Path.t()) :: boolean()
  def overlaps?(one, other), do: meet?(route(one), route(other))

  defp configured do
    case Application.get_env(:cosmo_host, :agent_workspace) do
      path when is_binary(path) and path != "" ->
        root = Path.expand(path)
        if root != "/" and File.dir?(root), do: root

      _ ->
        nil
    end
  end

  # `:agent_workspaces` when it names at least one root, else the legacy root.
  defp configured_paths do
    case Application.get_env(:cosmo_host, :agent_workspaces) do
      paths when is_list(paths) and paths != [] ->
        paths

      _other ->
        case Application.get_env(:cosmo_host, :agent_workspace) do
          path when is_binary(path) and path != "" -> [path]
          _other -> []
        end
    end
  end

  # Refused directories are said once, as `root/0` does.
  defp refused?(root) do
    case secret_at(root) do
      nil ->
        false

      secret ->
        refuse(root, secret)
        true
    end
  end

  defp refusal(root, secret) do
    "the agent workspace #{root} is refused, so there are no workspace or shell tools: " <>
      "it contains or lies in #{secret}"
  end

  # Said once for each directory: `root/0` is asked on every file operation.
  defp refuse(root, secret) do
    key = {__MODULE__, :refused, root}

    if not :persistent_term.get(key, false) do
      :persistent_term.put(key, true)
      Logger.error(refusal(root, secret))
    end

    nil
  end

  defp secret_at(root) do
    route = route(root)
    Enum.find(secrets(), &meet?(route, route(&1)))
  end

  # What no tool may read or rewrite. A default left out here lies in one of the
  # first three.
  defp secrets do
    [
      "~/.omega-host",
      "~/.omega-bridge",
      "~/.ssh",
      OperatorAuth.token_path(),
      Application.get_env(:cosmo_host, CosmoHost.ConnectorSurface, [])[:token_path],
      Application.get_env(:cosmo_host, :agent_journal_dir),
      Application.get_env(:cosmo_host, :harness_state_dir),
      Application.get_env(:cosmo_host, :agent_guests)[:env_file],
      Ledger.password_path(),
      SessionProvider.token_path(:muse),
      SessionProvider.token_path(:grokbot),
      Connections.cfg(:substrate_env_file, "/etc/substrate/substrate.env"),
      Connections.cfg(:ultrathink_env_file, "/etc/ultrathink/ultrathink.env")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&Path.expand/1)
  end

  # The steps on the way to a path, and the two places that are the path itself.
  defp route(path) do
    expanded = Path.expand(path)
    walked = follow(path)
    {[expanded | walked], [expanded, hd(walked)]}
  end

  defp meet?({steps, ends}, {other_steps, other_ends}),
    do: reaches?(steps, other_ends) or reaches?(other_steps, ends)

  defp reaches?(steps, dirs),
    do: Enum.any?(steps, fn step -> Enum.any?(dirs, &within?(step, &1)) end)

  defp within?(path, dir), do: path == dir or String.starts_with?(path, dir <> "/")

  # Every path passed on the way to `path`, links followed, the last one first.
  # Past 40 links, where opening fails too, they are no longer followed.
  defp follow(path), do: follow(Path.split(path), ["/"], 0)

  defp follow([], steps, _links), do: steps
  defp follow(["/" | rest], steps, links), do: follow(rest, ["/" | steps], links)
  defp follow(["." | rest], steps, links), do: follow(rest, steps, links)

  defp follow([".." | rest], [at | _] = steps, links),
    do: follow(rest, [Path.dirname(at) | steps], links)

  defp follow([part | rest], [at | _] = steps, links) do
    next = Path.join(at, part)

    case links < 40 && File.read_link(next) do
      # The link is passed through; what it names is relative to where it is.
      {:ok, target} -> follow(Path.split(target) ++ rest, [at, next | steps], links + 1)
      _not_a_link -> follow(rest, [next | steps], links)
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
      lines = lines(Redact.scrub(data))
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
  @spec edit(String.t(), String.t(), String.t(), list(), Shown.t()) :: result()
  def edit(session_id, path, hash, edits, shown) do
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         {:ok, edits} <- parse_edits(edits) do
      abs = absolute(root, rel)

      locked(abs, fn ->
        with {:ok, data, mode} <- load(root, parts),
             :ok <- unchanged(data, hash),
             lines = lines(data),
             :ok <- check_edit(shown, rel, hash, length(lines), edits),
             new = splice(data, lines, edits),
             :ok <- nothing_hidden(data, lines, edits, new),
             :ok <- storable(new),
             :ok <- replace(root, parts, new, mode, data),
             :ok <- verify_written(root, parts, rel, new) do
          {:ok, "edited #{rel}\nsha256: #{hash(new)}\nRead it again before editing further."}
        end
      end)
    end
  end

  @doc """
  Create a file (`hash` is `"absent"`) or replace a whole one, which needs every
  line of it to have been shown.
  """
  @spec write(String.t(), String.t(), String.t(), String.t(), Shown.t()) :: result()
  def write(session_id, path, hash, content, shown) do
    with {:ok, root} <- require_root(session_id),
         {:ok, parts, rel} <- resolve(path),
         :ok <- not_root(rel) do
      abs = absolute(root, rel)

      locked(abs, fn ->
        case hash do
          "absent" -> create(root, parts, rel, content)
          _ -> overwrite(shown, root, parts, rel, hash, content)
        end
      end)
    end
  end

  defp create(root, parts, rel, content) do
    with :ok <- storable(content),
         {:ok, :done} <- fs_create(root, parts, content),
         :ok <- verify_written(root, parts, rel, content) do
      {:ok, "created #{rel}\nsha256: #{hash(content)}"}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, fault} -> {:error, explain("write", fault)}
    end
  end

  defp overwrite(shown, root, parts, rel, hash, content) do
    with :ok <- storable(content),
         {:ok, data, mode} <- load(root, parts),
         :ok <- unchanged(data, hash),
         total = length(lines(data)),
         :ok <- check_edit(shown, rel, hash, total, [{0, total, content}]),
         :ok <- nothing_hidden(data),
         :ok <- replace(root, parts, content, mode, data),
         :ok <- verify_written(root, parts, rel, content) do
      {:ok, "wrote #{rel}\nsha256: #{hash(content)}"}
    end
  end

  # ------------------------------------------------------------------
  # Paths

  # The directory, or the guest of the session.
  defp require_root(session_id) do
    cond do
      not Guests.enabled?() ->
        case root_for(session_id) do
          nil -> {:error, "no workspace is configured"}
          root -> {:ok, root}
        end

      is_binary(session_id) ->
        {:ok, {:guest, session_id}}

      true ->
        {:error, "a call without a session has no guest"}
    end
  end

  defp absolute({:guest, session_id}, rel), do: Path.join(["/guest", session_id, rel])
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
    # A newline in a name could pose as the header of a read (`Shown`).
    with false <- String.contains?(path, [<<0>>, "\n"]),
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

  # The bytes now in the file, read back under the lock of its path, against
  # the bytes that were meant to be there. Detection only: nothing is rolled
  # back, since the bytes found may be another writer's.
  defp verify_written(root, parts, rel, intended) do
    case Verifier.mode() do
      :off -> :ok
      mode -> root |> observe(parts, intended) |> judge(mode, rel)
    end
  end

  defp observe(root, parts, intended) do
    case fs_read(root, parts, @max_file) do
      {:ok, {observed, _mode}} -> Verifier.effect(intended, observed)
      {:error, fault} -> %{verdict: :failed, reason: explain("read", fault), sha256: nil}
    end
  end

  defp judge(%{verdict: :failed, reason: reason}, :enforce, rel) do
    {:error,
     "write verification failed (#{reason}): #{rel} does not hold the intended bytes and " <>
       "was left as found; read it before relying on it"}
  end

  defp judge(%{verdict: :failed, reason: reason}, :record, rel) do
    Logger.warning("write verification failed (#{reason}): #{rel}")
  end

  defp judge(_verdict, _mode, _rel), do: :ok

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

  defp check_edit(shown, rel, hash, total, edits) do
    spans = Enum.map(edits, fn {first, last, _text} -> {first, last} end)

    case Map.fetch(shown, {rel, hash}) do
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

  # A masked byte was never shown to the model, so it is not the model's to
  # replace. Masking keeps the line breaks, so lines pair up one to one.
  defp nothing_hidden(data) do
    if Redact.scrub(data) == data, do: :ok, else: hidden()
  end

  # What masks a secret may be the lines around it (the markers of a key), so
  # the result must also mask every byte that is hidden now.
  defp nothing_hidden(data, lines, edits, new) do
    case Redact.scrub(data) do
      ^data ->
        :ok

      masked ->
        masked_lines = lines(masked)
        differs = Enum.zip_with(lines, masked_lines, &(&1 != &2))

        replaced? =
          Enum.any?(edits, fn {first, last, _text} ->
            differs |> Enum.slice(first, last - first) |> Enum.any?()
          end)

        if replaced? or
             Redact.scrub(new) != Redact.scrub(splice(masked, masked_lines, edits)),
           do: hidden(),
           else: :ok
    end
  end

  defp hidden do
    {:error,
     "refused: this would replace or unmask a secret that was masked when the file " <>
       "was shown; edit only lines away from it"}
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
        if text?(data), do: match_lines(Redact.scrub(data), rel, acc), else: acc

      {:error, {:too_large, _}} ->
        %{acc | skipped: acc.skipped + 1}

      {:error, _} ->
        acc
    end
  end

  defp expired?(acc), do: System.monotonic_time(:millisecond) > acc.deadline

  # The parts of the split are already without their "\n", so they are not
  # joined to it again as `lines/1` does.
  defp match_lines(data, rel, acc),
    do: match_lines(:binary.split(data, "\n", [:global]), 1, rel, acc)

  # What follows the last newline is a line only when it is not empty.
  defp match_lines([""], _number, _rel, acc), do: acc
  defp match_lines([], _number, _rel, acc), do: acc

  defp match_lines([line | rest], number, rel, acc) do
    line = String.trim_trailing(line, "\r")

    cond do
      expired?(acc) ->
        %{acc | capped: true}

      matches?(acc.regex, line) ->
        entry = "#{rel}:#{number}: #{String.slice(line, 0, @max_preview)}"
        size = acc.size + byte_size(entry) + 1

        if acc.count >= @max_matches or size > @max_search_output do
          %{acc | capped: true}
        else
          acc = %{acc | matches: [entry | acc.matches], count: acc.count + 1, size: size}
          match_lines(rest, number + 1, rel, acc)
        end

      true ->
        match_lines(rest, number + 1, rel, acc)
    end
  end
end
