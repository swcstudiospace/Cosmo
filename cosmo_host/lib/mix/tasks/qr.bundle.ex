defmodule Mix.Tasks.Qr.Bundle do
  @shortdoc "Generates the quantum-rainforest skill pack from a 000_foundations tree"

  @moduledoc """
  Generates the `quantum-rainforest` skills pack from the supercompute
  `000_foundations` tree.

      mix qr.bundle --source <000_foundations> --commit <sha> [--out priv/skills/quantum-rainforest]

  One skill is written per `<out>/<name>/SKILL.json`: `qr-foundations`
  (`FRAMEWORK.json`), `qr-cognitiveos`, `qr-etd`, `qr-tag-registry`
  (the `meta/` files of the same name) and `qr-level-NN-<slug>` for each
  of the 21 `levels/NN-<slug>/LEVEL.json`. Every other JSON file under a
  level directory is a companion of that level's skill;
  `meta/julia-disposition.json` and `meta/provenance.json` are companions
  of `qr-foundations`. Companions are copied byte-identical, keeping
  their layout relative to the level (or, for `meta/`, to the source).

  Body sections come from the source's `body` object when it has one,
  otherwise from its top-level keys. Markdown links that would not
  resolve inside the generated skill are de-linked in the body; the
  companion copies are never altered.

  `<out>/BUNDLE-MANIFEST.json` lists every generated file with its sha256
  and size, sorted by path. The output is deterministic. All sources are
  read, checked (no symlinks, no escaping or duplicate output paths)
  before anything is written, and the pack is staged in a sibling temp
  directory and swapped into place, so a failed run leaves any previous
  pack untouched and a successful run drops stale files with the old pack.

  Afterwards run `mix skills.build --force` to record the new skills in
  the carry manifest.
  """

  use Mix.Task

  @pack "quantum-rainforest"
  @default_out "priv/skills/quantum-rainforest"
  @manifest "BUNDLE-MANIFEST.json"
  @level_count 21
  @foundation_companions ["meta/julia-disposition.json", "meta/provenance.json"]
  @single_skills [
    {"qr-foundations", "FRAMEWORK.json", @foundation_companions},
    {"qr-cognitiveos", "meta/cognitiveos.json", []},
    {"qr-etd", "meta/etd.json", []},
    {"qr-tag-registry", "meta/tag-registry.json", []}
  ]

  @impl Mix.Task
  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args, strict: [source: :string, out: :string, commit: :string])

    if rest != [] or invalid != [] do
      Mix.raise("qr.bundle: unexpected arguments #{inspect(rest ++ invalid)}")
    end

    source = Path.expand(required!(opts, :source))
    commit = required!(opts, :commit)

    out_raw = Keyword.get(opts, :out, @default_out)

    if not is_binary(out_raw) or out_raw == "" do
      Mix.raise("qr.bundle: --out is required and must not be empty")
    end

    out = Path.expand(out_raw)
    cwd = Path.expand(File.cwd!())

    within? = fn path, dir ->
      prefix = if dir == "/", do: "/", else: dir <> "/"
      path == dir or String.starts_with?(path, prefix)
    end

    # Refuse before any write: write_bundle/2 renames <out> aside and
    # recursively deletes the backup, so an empty (expands to the cwd),
    # cwd/root, or source-overlapping <out> would destroy that tree.
    cond do
      out == "/" ->
        Mix.raise("qr.bundle: --out must not be the filesystem root")

      within?.(cwd, out) ->
        Mix.raise("qr.bundle: --out must not be the current directory or an ancestor of it: #{out}")

      within?.(out, source) or within?.(source, out) ->
        Mix.raise("qr.bundle: --out must not overlap the source tree #{source}: #{out}")

      true ->
        :ok
    end

    files =
      (@single_skills ++ level_skills(source))
      |> Enum.flat_map(&skill_files(source, commit, &1))
      |> Enum.sort_by(&elem(&1, 0))

    validate_output_paths!(files)
    write_bundle(out, files)
    Mix.shell().info("qr.bundle: wrote #{length(files)} files and #{@manifest} to #{out}")
  end

  defp required!(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" -> value
      _ -> Mix.raise("qr.bundle: --#{key} is required")
    end
  end

  # Symlinks are refused everywhere in the source walk: a loop would
  # recurse forever and a link could copy files from outside the tree.
  defp lstat!(path, rel) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} ->
        Mix.raise("qr.bundle: source path #{rel} is a symlink; refusing to follow it")

      {:ok, stat} ->
        stat

      {:error, reason} ->
        Mix.raise("qr.bundle: cannot stat #{rel}: #{:file.format_error(reason)}")
    end
  end

  defp list_dir!(dir, rel) do
    case File.ls(dir) do
      {:ok, names} -> Enum.sort(names)
      {:error, reason} -> Mix.raise("qr.bundle: cannot list #{rel}: #{:file.format_error(reason)}")
    end
  end

  # {skill name, source file, companion files}, all paths relative to source.
  defp level_skills(source) do
    levels_dir = Path.join(source, "levels")

    dirs =
      levels_dir
      |> list_dir!("levels")
      |> Enum.map(fn name ->
        rel = "levels/" <> name

        case lstat!(Path.join(source, rel), rel).type do
          :directory -> name
          type -> Mix.raise("qr.bundle: stray non-directory entry #{rel} (#{type}) under levels/; refusing")
        end
      end)

    levels =
      Enum.map(dirs, fn dir ->
        case Regex.run(~r/\A(\d{2})-[a-z0-9]+(?:-[a-z0-9]+)*\z/, dir) do
          [_, number] -> {String.to_integer(number), dir}
          nil -> Mix.raise("qr.bundle: level directory #{inspect(dir)} is not NN-slug")
        end
      end)

    levels = Enum.sort_by(levels, &elem(&1, 0))
    numbers = Enum.map(levels, &elem(&1, 0))

    if numbers != Enum.to_list(1..@level_count) do
      Mix.raise(
        "qr.bundle: expected level directories 01..#{@level_count} under #{levels_dir}, " <>
          "found level directories #{inspect(dirs)} (numbers #{inspect(numbers)})"
      )
    end

    Enum.map(levels, fn {_number, dir} ->
      level = "levels/" <> dir <> "/LEVEL.json"
      {companions, _visited} = json_files(source, "levels/" <> dir, MapSet.new())
      {"qr-level-" <> dir, level, companions -- [level]}
    end)
  end

  # Thread visited through every sibling subtree (by inode when
  # available, so bind-mount/hardlink aliases of one directory via
  # different paths are also caught), not just down each ancestor chain.
  defp json_files(source, rel_dir, visited) do
    abs = Path.expand(Path.join(source, rel_dir))
    dir_stat = lstat!(abs, rel_dir)
    key = if is_integer(dir_stat.inode), do: {:inode, dir_stat.inode}, else: {:path, abs}
    if MapSet.member?(visited, key), do: Mix.raise("qr.bundle: directory cycle at #{rel_dir}")
    visited = MapSet.put(visited, key)

    {nested, visited} =
      abs
      |> list_dir!(rel_dir)
      |> Enum.map_reduce(visited, fn name, acc ->
        rel = rel_dir <> "/" <> name
        stat = lstat!(Path.join(source, rel), rel)

        cond do
          stat.type == :directory -> json_files(source, rel, acc)
          stat.type == :regular and String.ends_with?(name, ".json") -> {[rel], acc}
          stat.type == :regular -> {[], acc}
          true -> Mix.raise("qr.bundle: refusing non-regular entry #{rel} (#{stat.type}) in level directory")
        end
      end)

    {List.flatten(nested), visited}
  end

  # The {output relative path, bytes} pairs of one skill.
  defp skill_files(source, commit, {name, source_rel, companion_rels}) do
    raw = read_source!(source, source_rel)

    doc =
      case Jason.decode(raw) do
        {:ok, decoded} -> decoded
        {:error, _} -> Mix.raise("qr.bundle: #{source_rel} is not valid JSON")
      end

    base = if String.starts_with?(source_rel, "levels/"), do: Path.dirname(source_rel), else: "."

    companions =
      Enum.map(companion_rels, fn rel ->
        out_rel = Path.relative_to(rel, base)
        validate_rel!(out_rel, rel)
        {out_rel, read_source!(source, rel)}
      end)

    paths = Enum.map(companions, &elem(&1, 0))

    skill = %{
      "schema_version" => "1.0.0",
      "id" => @pack <> "/" <> name,
      "name" => name,
      "pack" => @pack,
      "description" => description(doc, name, source_rel),
      "body" => body(doc, source_rel, MapSet.new(paths)),
      "referenced_files" => Enum.map(paths, &%{"path" => &1}),
      "provenance" => %{"source" => source_rel, "sha256" => sha256(raw), "commit" => commit}
    }

    [
      {name <> "/SKILL.json", encode(skill)}
      | Enum.map(companions, fn {path, bytes} -> {name <> "/" <> path, bytes} end)
    ]
  end

  # Refuse a symlinked intermediate component too: lstat on the
  # final component and a lexical containment check miss a
  # symlinked source/meta or levels/NN dir that Path.join would
  # follow out of the tree.
  defp assert_no_symlink_components!(source, rel) do
    expanded = Path.expand(source)

    Enum.reduce(String.split(rel, "/"), expanded, fn part, acc ->
      next = Path.join(acc, part)
      lstat!(next, Path.relative_to(next, expanded))
      next
    end)

    :ok
  end

  defp read_source!(source, rel) do
    assert_no_symlink_components!(source, rel)
    path = Path.join(source, rel)
    stat = lstat!(path, rel)

    unless stat.type == :regular do
      Mix.raise("qr.bundle: missing source file #{rel}: not a regular file")
    end

    expanded = Path.expand(path)
    unless String.starts_with?(expanded, Path.expand(source) <> "/") do
      Mix.raise("qr.bundle: source path #{rel} escapes the source tree")
    end

    case File.read(path) do
      {:ok, bytes} -> bytes
      {:error, reason} -> Mix.raise("qr.bundle: missing source file #{rel}: #{:file.format_error(reason)}")
    end
  end

  # Every generated path must stay inside <out> (mirrors the old
  # previous-manifest guard, now applied to writes too) and be unique.
  defp validate_rel!(rel, context) do
    parts = if is_binary(rel), do: String.split(rel, "/"), else: []

    unsafe? =
      not is_binary(rel) or rel == "" or Path.type(rel) != :relative or
        String.contains?(rel, "\\") or String.contains?(rel, <<0>>) or
        Regex.match?(~r/\A[A-Za-z]:/, rel) or "" in parts or ".." in parts or "." in parts

    if unsafe? do
      Mix.raise("qr.bundle: unsafe generated path #{inspect(rel)} from #{context}")
    end

    rel
  end

  defp validate_output_paths!(files) do
    Enum.each(files, fn {rel, _} -> validate_rel!(rel, "output") end)
    # Compare normalized forms (backslash/"./"/"../" lexical) so URL-form
    # and filesystem-form spellings of one path still collide.
    paths = Enum.map(files, fn {rel, _} -> rel |> String.replace("\\", "/") |> normalize_path() end)

    if length(paths) != length(Enum.uniq(paths)) do
      Mix.raise("qr.bundle: duplicate generated paths #{inspect(paths -- Enum.uniq(paths))}")
    end
  end

  defp description(doc, name, source_rel) do
    found =
      if is_map(doc) do
        Enum.find_value(["description", "purpose", "summary", "title", "name"], fn key ->
          case doc[key] do
            text when is_binary(text) and text != "" -> text
            _ -> nil
          end
        end)
      end

    found || "Quantum Rainforest skill #{name}, generated from #{source_rel}."
  end

  defp body(doc, source_rel, companions) do
    sections =
      case doc do
        %{"body" => body} when is_map(body) and map_size(body) > 0 -> body
        map when is_map(map) and map_size(map) > 0 -> map
        list when is_list(list) and list != [] -> %{"content" => list}
        _ -> Mix.raise("qr.bundle: #{source_rel} has no content for body sections")
      end

    tags = Enum.map(Map.keys(sections), &tag_name/1)

    if length(tags) != length(Enum.uniq(tags)) do
      Mix.raise(
        "qr.bundle: #{source_rel} has keys #{inspect(Map.keys(sections))} that collide as XML tag names #{inspect(tags)}"
      )
    end

    body =
      Map.new(sections, fn {key, value} ->
        tag = tag_name(key)
        {tag, wrap(tag, section_text(value, companions))}
      end)

    body
  end

  defp tag_name(key) do
    tag = String.replace(key, ~r/[^A-Za-z0-9._-]/, "-")
    if Regex.match?(~r/\A[A-Za-z_]/, tag), do: tag, else: "_" <> tag
  end

  defp section_text(value, companions) when is_binary(value), do: delink(value, companions)

  defp section_text(value, companions),
    do: value |> ordered() |> Jason.encode!(pretty: true) |> delink(companions)

  defp wrap(tag, text) do
    open = "<" <> tag <> ">"
    close = "</" <> tag <> ">"

    cond do
      String.starts_with?(text, open) and String.ends_with?(text, close) ->
        text

      # Already wrapped with attributes ("<tag attr=...>"): re-wrap
      # the inner text in the plain tag skills.build requires,
      # instead of double-wrapping.
      true ->
        case Regex.run(~r/\A<#{Regex.escape(tag)}(?:\s[^>]*)?>(.*)<\/#{Regex.escape(tag)}>\z/s, text) do
          [_, inner] -> open <> inner <> close
          nil -> open <> "\n" <> text <> "\n" <> close
        end
    end
  end

  # `mix skills.build` refuses body links that do not resolve on disk.
  # Mirror its normalization (percent-decoding, backslashes, ?/# suffix,
  # optional title, <target>, ./ and ../ forms) so every form it would
  # check is either a kept companion or de-linked here.
  defp delink(text, companions) do
    normalized = MapSet.new(companions, &normalize_path/1)

    text =
      Regex.replace(~r/\]\((<[^>\s]+>|[^\s)]+)(\s+(?:"[^"]*"|'[^']*'))?\s*\)/, text, fn _link, target, title ->
        title = title || ""
        if dangling?(target, normalized), do: "] (" <> bare(target) <> title <> ")", else: "](" <> target <> title <> ")"
      end)

    text = delink_reference_links(text, normalized)
    text = delink_html_links(text, normalized)

    text =
      Regex.replace(~r/`([^`\s]+)`/, text, fn quoted, target ->
        if dangling?(target, normalized), do: "'" <> target <> "'", else: quoted
      end)

    delink_bare_paths(text, normalized)
  end

  # file=/path=/href=/src= attributes naming non-companions are
  # de-linked: downstream consumers resolve those forms. Bare prose
  # mentions are NOT links skills.build resolves, so they are carried
  # verbatim (the bundled pack's prose paths stay untouched).
  defp delink_bare_paths(text, normalized) do
    text =
      Regex.replace(~r/\b(file|path|href|src)(\s*=\s*")([^"]*)(")/, text, fn whole, attr, pre, target, post ->
        if dangling?(target, normalized), do: attr <> pre <> post, else: whole
      end)

    Regex.replace(~r/\b(file|path|href|src)(\s*=\s*')([^']*)(')/, text, fn whole, attr, pre, target, post ->
      if dangling?(target, normalized), do: attr <> pre <> post, else: whole
    end)
  end

  # Reference-style links: `[text][ref]` + `[ref]: target`. Renderers
  # resolve these even though skills.build only scans inline forms.
  defp delink_reference_links(text, normalized) do
    dangling_refs =
      ~r/^\s{0,3}\[([^\]]+)\]:\s*(<[^>\s]+>|[^\s]+)/m
      |> Regex.scan(text)
      |> Enum.filter(fn [_, _ref, target] -> dangling?(target, normalized) end)
      |> MapSet.new(fn [_, ref, _target] -> ref_key(ref) end)

    text =
      Regex.replace(~r/^(\s{0,3})\[([^\]]+)\]:[^\n]*(\n|$)/m, text, fn whole, _indent, ref, _nl ->
        if MapSet.member?(dangling_refs, ref_key(ref)), do: "", else: whole
      end)

    Regex.replace(~r/\[([^\]]+)\]\[([^\]]+)\]/, text, fn whole, label, ref ->
      if MapSet.member?(dangling_refs, ref_key(ref)), do: label, else: whole
    end)
  end

  defp ref_key(ref), do: ref |> String.trim() |> String.replace(~r/\s+/, " ") |> String.downcase()

  # HTML anchors resolve in renderers too; keep the link text.
  defp delink_html_links(text, normalized) do
    Regex.replace(~r/<a\b[^>]*\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)<\/a\s*>/is, text, fn whole, dq, sq, inner ->
      target = Enum.find([dq, sq], &(&1 not in [nil, ""])) || ""
      if dangling?(target, normalized), do: inner, else: whole
    end)
  end

  defp bare("<" <> inner), do: String.trim_suffix(inner, ">")
  defp bare(target), do: target

  defp dangling?(target, companions) do
    raw = bare(target)
    # External only when the *raw* target is a scheme URL. Checking
    # after decoding would treat "%3A%2F%2F" as external and keep a
    # disguised local traversal; decoding (3 passes, mirroring
    # skills.build) then catches %252e%252e%252f forms.
    external? = Regex.match?(~r/\A[A-Za-z][A-Za-z0-9+.-]*:/, raw)
    # Percent-decoding can yield invalid UTF-8 (e.g. %FF); scrub it
    # so the String operations below never raise ArgumentError and
    # the target simply fails to name a companion (de-linked).
    decoded = raw |> String.replace("\\", "/") |> percent_decode_all() |> String.replace_invalid("?")

    path =
      decoded
      |> String.split(["#", "?"])
      |> hd()
      |> normalize_path()

    cond do
      external? -> false
      # A decoded NUL (%00) can never name a companion; delink it
      # rather than letting it flow into a filesystem path.
      String.contains?(decoded, <<0>>) -> true
      String.starts_with?(decoded, "/") -> String.ends_with?(String.downcase(path), [".md", ".json"])
      not String.ends_with?(String.downcase(path), [".md", ".json"]) -> false
      true -> not MapSet.member?(companions, path)
    end
  end

  # Lexically resolve "." and ".." (keeping leading ".."), so
  # ./concepts/a.json, concepts/../concepts/a.json and %2e%2e forms
  # compare equal to the companion paths they name.
  defp normalize_path(path) do
    path
    |> String.split("/")
    |> Enum.reduce([], fn
      "", acc -> acc
      ".", acc -> acc
      "..", [prev | rest] when prev != ".." -> rest
      "..", acc -> [".." | acc]
      part, acc -> [part | acc]
    end)
    |> Enum.reverse()
    |> Enum.join("/")
  end

  defp percent_decode_all(text), do: Enum.reduce(1..3, text, fn _, acc -> decode_percent(acc) end)

  defp decode_percent(text) do
    Regex.replace(~r/%([0-9A-Fa-f]{2})/, text, fn _, hex -> <<String.to_integer(hex, 16)>> end)
  end

  # Stage the whole pack beside <out> and swap it in with renames, so a
  # failure mid-write never leaves a truncated/mixed pack (or a manifest
  # claiming hashes for files that were not written) at <out>.
  defp write_bundle(out, files) do
    # Strong-random suffix: unique across separate BEAM VMs/invocations,
    # unlike System.unique_integer/1 which restarts from the same sequence.
    uniq = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    staging = out <> ".tmp-" <> uniq
    backup = out <> ".bak-" <> uniq
    lock = out <> ".lock"

    # An atomic mkdir lock serialises concurrent runs to the same
    # <out>, so one run's backup can never be another's staging or
    # be deleted by the other's cleanup.
    refuse_symlinked_ancestors!(out)
    File.mkdir_p!(Path.dirname(out))
    refuse_symlinked_ancestors!(out)
    token = acquire_lock(lock)

    try do
      refuse_symlinked_ancestors!(out)
      refuse_symlink!(out)
      # Under the lock no live run owns a sibling, so orphans from a
      # killed run can be recovered/swept before staging (F-35). A
      # crash between out -> backup and staging -> out left <out>
      # missing with the previous pack in a .bak-* sibling: restore
      # it first so a failure in this run still leaves it intact.
      recover_orphaned_backup(out)
      sweep_orphaned_siblings(out, [staging, backup])
      File.mkdir!(staging)

      Enum.each(files, fn {rel, bytes} ->
        path = Path.join(staging, rel)
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, bytes)
      end)

      entries =
        Enum.map(files, fn {rel, bytes} ->
          %{"path" => rel, "sha256" => sha256(bytes), "bytes" => byte_size(bytes)}
        end)

      File.write!(Path.join(staging, @manifest), encode(%{"files" => entries}))

      # Re-verify ancestors immediately before each rename: the check
      # at try-entry cannot cover a symlink swapped in while the
      # (potentially long) staging write ran. Each rename is preceded
      # by its own refusal, so a swapped-in ancestor is caught before
      # the swap follows it; the backup removal re-checks too.
      if lexists?(out) do
        refuse_symlinked_ancestors!(out)
        refuse_symlink!(out)
        File.rename!(out, backup)

        try do
          refuse_symlinked_ancestors!(out)
          refuse_symlink!(staging)
          File.rename!(staging, out)
        rescue
          e ->
            safe_rename(backup, out)
            reraise e, __STACKTRACE__
        end

        refuse_symlinked_ancestors!(out)
        refuse_symlinked_ancestors!(backup)
        safe_rm_rf!(backup, out)
      else
        refuse_symlinked_ancestors!(out)
        refuse_symlink!(staging)
        File.rename!(staging, out)
      end
    rescue
      e ->
        safe_rm_rf(staging, out)
        # If the swap was interrupted after out -> backup, restore
        # the previous pack; never mask the original error. Only
        # this run's own uniquely-suffixed backup is ever touched.
        if owned_sibling?(backup, out) and lexists?(backup) and not lexists?(out),
          do: safe_rename(backup, out)

        if owned_sibling?(backup, out) and lexists?(backup) and lexists?(out),
          do: safe_rm_rf(backup, out)

        reraise e, __STACKTRACE__
    after
      release_lock(lock, token)
    end
  end

  # Sibling trees named <out>.tmp-<uniq>/<out>.bak-<uniq> left by a
  # killed run (crash during staging writes or between the swap
  # renames). Only called under the write_bundle/2 lock, so no live
  # run can own one; anything else in the parent is left alone.
  defp orphaned_siblings(out, marker) do
    prefix = Path.basename(out) <> marker

    case File.ls(Path.dirname(out)) do
      {:ok, names} ->
        names
        |> Enum.filter(&String.starts_with?(&1, prefix))
        |> Enum.map(&Path.join(Path.dirname(out), &1))

      _ ->
        []
    end
  end

  defp recover_orphaned_backup(out) do
    if lexists?(out) do
      :ok
    else
      backups =
        out
        |> orphaned_siblings(".bak-")
        |> Enum.filter(fn path ->
          case File.lstat(path) do
            {:ok, %{type: type}} -> type != :symlink
            _ -> false
          end
        end)
        |> Enum.sort_by(fn path ->
          case File.lstat(path) do
            {:ok, %{mtime: mtime}} -> mtime
            _ -> nil
          end
        end, :desc)

      case backups do
        [backup | _] ->
          refuse_symlinked_ancestors!(out)
          safe_rename(backup, out)

        [] ->
          :ok
      end
    end
  end

  defp sweep_orphaned_siblings(out, keep) do
    (orphaned_siblings(out, ".tmp-") ++ orphaned_siblings(out, ".bak-"))
    |> Enum.reject(&(&1 in keep))
    |> Enum.each(&safe_rm_rf(&1, out))
  end

  @lock_stale_seconds 300

  defp acquire_lock(lock), do: acquire_lock(lock, 3)

  defp acquire_lock(lock, attempts_left) do
    case File.mkdir(lock) do
      :ok ->
        # Per-run token in the owner file: release_lock/2 removes
        # only a lock still carrying this run's token, so a run
        # whose lock was reclaimed can never delete another's.
        # Clean up the just-created lock dir if recording the
        # owner fails, or it would leak with no owner (blocking
        # later runs until stale-lock reclaim).
        try do
          token = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
          File.write!(Path.join(lock, "owner"), "#{os_pid_string()} #{System.os_time(:second)} #{token}\n")
          token
        rescue
          e ->
            remove_tree_quiet(lock)
            reraise e, __STACKTRACE__
        end

      {:error, reason} ->
        if attempts_left > 0 and reclaim_stale_lock(lock) do
          acquire_lock(lock, attempts_left - 1)
        else
          Mix.raise(
            "qr.bundle: cannot lock #{lock} (#{:file.format_error(reason)}); another run may hold it (if no qr.bundle is running, remove the stale lock directory)"
          )
        end
    end
  end

  # Reclaim only provably-stale locks: the owner pid recorded at
  # acquire time is dead on this host, or the owner is absent/
  # unparseable (crash before the owner file was written) and the
  # lock is older than the stale threshold. A live owner is never
  # stale however long its run lasts — age alone must not break
  # the mutual exclusion protecting the staging/backup swap.
  # Reclaim by atomically renaming the lock dir aside so only one
  # reclaimer wins.
  defp reclaim_stale_lock(lock) do
    if lock_stale?(lock) do
      probed = lock_identity(lock)
      aside = lock <> ".stale-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

      case File.rename(lock, aside) do
        :ok ->
          # Re-verify aside is still stale: a new lock created between
          # the probe and the rename would otherwise be reclaimed.
          # Identity (inode+owner) distinguishes the probed stale lock
          # from a fresh lock moved by mistake.
          if lock_stale?(aside) and (is_nil(probed) or lock_identity(aside) == probed) do
            remove_tree_quiet(aside)
            true
          else
            case restore_lock_aside(aside, lock) do
              :ok ->
                false

              {:error, reason} ->
                # Restore failed even after clearing a just-created
                # empty lock dir: never delete the live aside and
                # never claim reclaim — leave it named for an operator.
                Mix.shell().error(
                  "qr.bundle: stale-lock reclaim could not restore live lock #{aside} -> #{lock} (#{:file.format_error(reason)}); leaving #{aside} in place"
                )

                false
            end
          end

        _ ->
          false
      end
    else
      false
    end
  end

  # Restore a mistakenly-moved live lock: if a newer run has just
  # mkdir'd lock/ (still empty, owner not yet written), removing that
  # empty dir lets the rename back succeed instead of orphaning aside.
  defp restore_lock_aside(aside, lock) do
    case File.rename(aside, lock) do
      :ok ->
        :ok

      {:error, _} ->
        case File.ls(lock) do
          {:ok, []} ->
            _ = File.rmdir(lock)
            File.rename(aside, lock)

          {:error, _} ->
            File.rename(aside, lock)

          _ ->
            {:error, :eexist}
        end
    end
  end

  defp lock_identity(dir) do
    case File.lstat(dir) do
      {:ok, %{inode: inode}} ->
        owner =
          case File.read(Path.join(dir, "owner")) do
            {:ok, contents} -> contents
            _ -> nil
          end

        {inode, owner}

      _ ->
        nil
    end
  end

  defp lock_stale?(dir) do
    case File.lstat(dir) do
      {:ok, %{type: :directory} = stat} ->
        case owner_state(Path.join(dir, "owner")) do
          :dead -> true
          :alive -> false
          :unknown -> mtime_age_seconds(stat.mtime) > @lock_stale_seconds
        end

      _ ->
        false
    end
  end

  # File.lstat/1 mtime is a local-time NaiveDateTime, so age is
  # measured against local now: both sides carry the same UTC
  # offset and it cancels, unlike diffing against the UTC epoch.
  defp mtime_age_seconds(mtime) do
    NaiveDateTime.diff(NaiveDateTime.local_now(), mtime)
  rescue
    _ -> 0
  end

  # Real OS pid of this BEAM process as a plain integer string.
  # :os.pid/0 renders as "#PID<0.N.0>" where N is not reliably the
  # OS pid, so prefer the os_pid system_info integer and only fall
  # back to parsing :os.pid/0.
  defp os_pid_string do
    case :erlang.system_info(:os_pid) do
      pid when is_integer(pid) and pid > 0 -> Integer.to_string(pid)
      _ -> os_pid_fallback()
    end
  rescue
    _ -> os_pid_fallback()
  end

  defp os_pid_fallback do
    text = :os.pid() |> List.to_string()

    case Regex.run(~r/<\d+\.(\d+)\./, text) do
      [_, pid_str] -> pid_str
      _ -> text |> String.trim() |> String.replace(~r/\D.*\z/s, "")
    end
  end

  # Owner files are written as "<os-pid> <epoch-seconds>". Also accept
  # the legacy "#PID<0.N.0>"/"<0.N.0>" spelling so a lock left by an
  # older build can still be reclaimed when its owner is dead.
  defp owner_pid(contents) do
    trimmed = String.trim(contents)

    cond do
      Regex.match?(~r/\A\d+(?:\s|\z)/, trimmed) ->
        [pid_str | _] = String.split(trimmed, ~r/\s+/, parts: 2)
        String.to_integer(pid_str)

      true ->
        case Regex.run(~r/\A#?PID<(\d+)\.(\d+)\./, trimmed) do
          [_, _, pid_str] -> String.to_integer(pid_str)
          _ ->
            case Regex.run(~r/\A<(\d+)\.(\d+)\./, trimmed) do
              [_, _, pid_str] -> String.to_integer(pid_str)
              _ -> nil
            end
        end
    end
  end

  # :alive/:dead only from a parseable pid probed on this host;
  # absent or unparseable owner files are :unknown (handled by
  # the mtime arm in reclaim_stale_lock/1, never assumed dead).
  defp owner_state(owner_path) do
    case File.read(owner_path) do
      {:ok, contents} ->
        case owner_pid(contents) do
          pid when is_integer(pid) and pid > 0 -> pid_state(pid)
          _ -> :unknown
        end

      _ ->
        :unknown
    end
  rescue
    _ -> :unknown
  end

  # Liveness by exit code / /proc only — never by parsing localized
  # strerror text. /proc/<pid> presence proves a live pid regardless
  # of owner (EPERM-safe). Absent there, `kill -0` exit 0 still proves
  # alive (hidepid/race); a nonzero exit with /proc available proves
  # dead. Without /proc, a nonzero exit may be EPERM on a live foreign
  # pid, so it stays :unknown (reclaimed only via the mtime arm).
  defp pid_state(pid) do
    cond do
      File.dir?(Path.join("/proc", Integer.to_string(pid))) ->
        :alive

      kill0_exit(pid) == 0 ->
        :alive

      File.dir?("/proc") ->
        :dead

      true ->
        :unknown
    end
  end

  defp kill0_exit(pid) do
    # Absolute path only: PATH is inherited and a planted "kill" must
    # not be able to fake liveness. No trusted kill => nonzero, and
    # pid_state/1 falls back to the /proc-only verdict.
    kill =
      Enum.find(["/bin/kill", "/usr/bin/kill"], fn path ->
        case File.stat(path) do
          {:ok, %{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o111) != 0
          _ -> false
        end
      end)

    case kill do
      nil ->
        1

      path ->
        case System.cmd(path, ["-0", Integer.to_string(pid)], stderr_to_stdout: true) do
          {_output, status} -> status
        end
    end
  rescue
    _ -> 1
  end

  # Remove only this run's own lock: if the lock dir now carries
  # another run's owner token (ours was reclaimed), leave it —
  # deleting it would break that run's mutual exclusion.
  defp release_lock(lock, token) do
    # Rename aside atomically first, then verify the token on the
    # renamed path: a lock reclaimed and recreated at `lock` between
    # the token check and an unconditional rmdir can never be deleted.
    aside = lock <> ".release-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

    case File.rename(lock, aside) do
      :ok ->
        case File.read(Path.join(aside, "owner")) do
          {:ok, contents} ->
            if token in String.split(contents),
              do: remove_tree_quiet(aside),
              else: safe_rename(aside, lock)

          _ ->
            safe_rename(aside, lock)
        end

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp lexists?(path) do
    case File.lstat(path) do
      {:ok, _} -> true
      {:error, _} -> false
    end
  end

  # A symlinked parent of <out> must refuse like a symlinked <out>:
  # otherwise staging/backup siblings resolve outside the intended
  # tree and the swap renames over the link target's sibling.
  defp refuse_symlinked_ancestors!(path) do
    parent = Path.expand(path) |> Path.dirname()

    Enum.reduce(String.split(parent, "/", trim: true), "/", fn part, acc ->
      next = Path.join(acc, part)

      case File.lstat(next) do
        {:ok, %{type: :symlink}} -> Mix.raise("qr.bundle: refusing symlinked parent component #{next} of output #{path}")
        _ -> next
      end
    end)

    :ok
  end

  defp refuse_symlink!(path) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} -> Mix.raise("qr.bundle: refusing symlinked output #{path}; refusing to replace the link itself")
      {:ok, _} -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> Mix.raise("qr.bundle: cannot stat #{path}: #{:file.format_error(reason)}")
    end
  end

  # Only this run's staging/backup siblings (same parent, <out>.*
  # basename) may be removed; a pre-planted symlink there loses
  # only the link itself, never its target.
  defp owned_sibling?(path, out) do
    Path.dirname(path) == Path.dirname(out) and
      String.starts_with?(Path.basename(path), Path.basename(out) <> ".")
  end

  defp safe_rename(from, to) do
    File.rename(from, to)
  rescue
    _ -> :error
  end

  # Symlink-safe recursive delete: lstat every entry, unlink symlink
  # entries themselves (never follow into their targets), recurse
  # only into real directories. File.rm_rf/1 would follow a planted
  # symlink inside the old pack and delete the target's contents.
  defp remove_tree(path) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} ->
        File.rm!(path)

      {:ok, %{type: :directory}} ->
        case File.ls(path) do
          {:ok, names} -> Enum.each(names, fn name -> remove_tree(Path.join(path, name)) end)
          {:error, reason} -> Mix.raise("qr.bundle: cannot list #{path}: #{:file.format_error(reason)}")
        end

        File.rmdir!(path)

      {:ok, _} ->
        File.rm!(path)

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        Mix.raise("qr.bundle: cannot stat #{path}: #{:file.format_error(reason)}")
    end
  end

  defp remove_tree_quiet(path) do
    remove_tree(path)
  rescue
    _ -> :error
  end

  defp safe_rm_rf(path, out) do
    # Check ancestors of the path itself (not just out): a swapped
    # backup ancestor must not redirect deletion outside the sibling.
    if owned_sibling?(path, out) and not symlinked_ancestor?(path),
      do: remove_tree_quiet(path),
      else: :ok
  end

  defp safe_rm_rf!(path, out) do
    unless owned_sibling?(path, out) do
      Mix.raise("qr.bundle: refusing to remove #{path}: not this run's staging/backup sibling")
    end

    refuse_symlinked_ancestors!(path)
    remove_tree(path)
  end

  defp symlinked_ancestor?(path) do
    parent = Path.expand(path) |> Path.dirname()

    Enum.reduce(String.split(parent, "/", trim: true), "/", fn part, acc ->
      if acc == :symlinked,
        do: :symlinked,
        else:
          case File.lstat(Path.join(acc, part)) do
            {:ok, %{type: :symlink}} -> :symlinked
            _ -> Path.join(acc, part)
          end
    end) == :symlinked
  end

  defp encode(term), do: Jason.encode!(ordered(term), pretty: true) <> "\n"

  defp ordered(map) when is_map(map) do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
    |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(other), do: other

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
