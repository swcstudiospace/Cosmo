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
  and size, sorted by path. The output is deterministic. Files listed by
  a previous manifest that are no longer generated are removed; nothing
  else under `<out>` is touched. All sources are read, the bundle is
  staged in a temp directory and checked (including source paths escaping
  `--source`, symlink cycles, output symlink escapes and stale-path types)
  before anything under `<out>` is removed or written,
  and remove/copy failures raise instead of being ignored.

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
    out = Path.expand(Keyword.get(opts, :out, @default_out))

    files =
      (@single_skills ++ level_skills(source))
      |> Enum.flat_map(&skill_files(source, commit, &1))
      |> Enum.sort_by(&elem(&1, 0))

    write_bundle(out, files)
    Mix.shell().info("qr.bundle: wrote #{length(files)} files and #{@manifest} to #{out}")
  end

  defp required!(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" -> value
      _ -> Mix.raise("qr.bundle: --#{key} is required")
    end
  end

  # {skill name, source file, companion files}, all paths relative to source.
  defp level_skills(source) do
    levels_dir = Path.join(source, "levels")

    dirs =
      case File.ls(levels_dir) do
        {:ok, names} ->
          names |> Enum.filter(&File.dir?(Path.join(levels_dir, &1))) |> Enum.sort()

        {:error, reason} ->
          Mix.raise("qr.bundle: cannot list #{levels_dir}: #{:file.format_error(reason)}")
      end

    levels =
      Enum.map(dirs, fn dir ->
        case Regex.run(~r/\A(\d{2})-[a-z0-9]+(?:-[a-z0-9]+)*\z/, dir) do
          [_, number] -> {String.to_integer(number), dir}
          nil -> Mix.raise("qr.bundle: level directory #{inspect(dir)} is not NN-slug")
        end
      end)

    numbers = Enum.map(levels, &elem(&1, 0))

    if numbers != Enum.to_list(1..@level_count) do
      Mix.raise(
        "qr.bundle: expected level directories 01..#{@level_count} under #{levels_dir}, " <>
          "found #{inspect(numbers)}"
      )
    end

    Enum.map(levels, fn {_number, dir} ->
      level = "levels/" <> dir <> "/LEVEL.json"
      {"qr-level-" <> dir, level, json_files(source, "levels/" <> dir) -- [level]}
    end)
  end

  # `ancestors` holds the canonical form of every directory on the
  # current recursion path, so a symlinked directory that loops back
  # to an ancestor is refused instead of recursing without bound.
  # Every directory and `.json` file is canonicalized against the
  # canonical `--source`, so a symlink pointing outside the source
  # tree is refused rather than copied into the bundle.
  defp json_files(source, rel_dir, ancestors \\ MapSet.new()) do
    dir = Path.join(source, rel_dir)
    source_canonical = canonicalize(source)
    canonical_dir = canonicalize(dir)

    assert_source_contained!(source_canonical, rel_dir, canonical_dir)

    if MapSet.member?(ancestors, canonical_dir) do
      Mix.raise(
        "qr.bundle: refusing source directory #{inspect(rel_dir)}: symlink cycle (canonical path already visited)"
      )
    end

    ancestors = MapSet.put(ancestors, canonical_dir)

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.flat_map(fn name ->
          rel = rel_dir <> "/" <> name
          path = Path.join(source, rel)

          cond do
            File.dir?(path) ->
              json_files(source, rel, ancestors)

            String.ends_with?(name, ".json") ->
              assert_source_contained!(source_canonical, rel, canonicalize(path))
              [rel]

            true ->
              []
          end
        end)

      {:error, reason} ->
        Mix.raise("qr.bundle: cannot list #{dir}: #{:file.format_error(reason)}")
    end
  end

  defp assert_source_contained!(source_canonical, rel, canonical) do
    if canonical == source_canonical or
         String.starts_with?(canonical, source_canonical <> "/") do
      :ok
    else
      Mix.raise(
        "qr.bundle: refusing source path #{inspect(rel)}: canonical path #{inspect(canonical)} escapes source dir"
      )
    end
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
        {Path.relative_to(rel, base), read_source!(source, rel)}
      end)

    paths = Enum.map(companions, &elem(&1, 0))

    skill = %{
      "schema_version" => "1.0.0",
      "id" => @pack <> "/" <> name,
      "name" => name,
      "pack" => @pack,
      "description" => description(doc, name, source_rel),
      "body" => body(doc, source_rel, MapSet.new(paths), name),
      "referenced_files" => Enum.map(paths, &%{"path" => &1}),
      "provenance" => %{"source" => source_rel, "sha256" => sha256(raw), "commit" => commit}
    }

    [
      {name <> "/SKILL.json", encode(skill)}
      | Enum.map(companions, fn {path, bytes} -> {name <> "/" <> path, bytes} end)
    ]
  end

  defp read_source!(source, rel) do
    path = Path.join(source, rel)
    assert_source_contained!(canonicalize(source), rel, canonicalize(path))

    case File.read(path) do
      {:ok, bytes} ->
        bytes

      {:error, reason} ->
        Mix.raise("qr.bundle: missing source file #{rel}: #{:file.format_error(reason)}")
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

  defp body(doc, source_rel, companions, skill_name) do
    sections =
      case doc do
        %{"body" => body} when is_map(body) and map_size(body) > 0 -> body
        map when is_map(map) and map_size(map) > 0 -> map
        list when is_list(list) and list != [] -> %{"content" => list}
        _ -> Mix.raise("qr.bundle: #{source_rel} has no content for body sections")
      end

    body =
      Map.new(sections, fn {key, value} ->
        tag = tag_name(key)
        {tag, wrap(tag, section_text(value, companions, skill_name))}
      end)

    if map_size(body) != map_size(sections) do
      Mix.raise("qr.bundle: #{source_rel} has keys that collide as XML tag names")
    end

    body
  end

  defp tag_name(key) do
    tag = String.replace(key, ~r/[^A-Za-z0-9._-]/, "-")
    if Regex.match?(~r/\A[A-Za-z_]/, tag), do: tag, else: "_" <> tag
  end

  defp section_text(value, companions, skill_name) when is_binary(value),
    do: delink(value, companions, skill_name)

  defp section_text(value, companions, skill_name),
    do: value |> ordered() |> Jason.encode!(pretty: true) |> delink(companions, skill_name)

  # A section already wrapped in the same tag — plain or attributed
  # (e.g. `<level ordinal="1">…</level>`) — is kept as-is, not
  # double-wrapped inside a fresh plain tag.
  defp wrap(tag, text) do
    close = "</" <> tag <> ">"
    trimmed = String.trim(text)
    opening = ~r/\A<#{Regex.escape(tag)}(?:\s[^>]*)?>/

    same_tag = ~r/<\/?#{Regex.escape(tag)}(?:\s[^>]*)?\/?>/

    inner =
      if Regex.match?(opening, trimmed) and String.ends_with?(trimmed, close) do
        trimmed
        |> String.replace(opening, "", global: false)
        |> String.replace_suffix(close, "")
      end

    cond do
      inner != nil and not Regex.match?(same_tag, inner) ->
        trimmed

      (inner == nil or Regex.match?(same_tag, inner)) and Regex.match?(opening, trimmed) ->
        # Starts like a same-tag element but is not a single element
        # (e.g. an early close smuggles trailing markup): escape it
        # rather than emitting unescaped same-tag markup in the body.
        "<" <> tag <> ">\n" <> escape_xml(text) <> "\n" <> close

      true ->
        "<" <> tag <> ">\n" <> text <> "\n" <> close
    end
  end

  defp escape_xml(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # `mix skills.build` refuses body links that do not resolve on disk.
  defp delink(text, companions, skill_name) do
    text =
      Regex.replace(~r/\]\(([^)\s]+)\)/, text, fn link, target ->
        if dangling?(target, companions, skill_name), do: "] (" <> target <> ")", else: link
      end)

    text =
      Regex.replace(~r/(<a\b[^>]*?\bhref\s*=\s*")([^"]*)(")/i, text, fn link, prefix, target, suffix ->
        if dangling?(target, companions, skill_name),
          do: prefix <> "#" <> target <> suffix,
          else: link
      end)

    text =
      Regex.replace(~r/(<a\b[^>]*?\bhref\s*=\s*')([^']*)(')/i, text, fn link, prefix, target, suffix ->
        if dangling?(target, companions, skill_name),
          do: prefix <> "#" <> target <> suffix,
          else: link
      end)

    text =
      Regex.replace(~r/^([ \t]*\[[^\]]+\]:[ \t]*)(\S+)/m, text, fn link, prefix, target ->
        if dangling?(target, companions, skill_name),
          do: prefix <> "(" <> target <> ")",
          else: link
      end)

    text =
      Regex.replace(~r/`([^`\s]+)`/, text, fn quoted, target ->
        if String.starts_with?(decoded_path(target), "../") and
             dangling?(target, companions, skill_name),
           do: "'" <> target <> "'",
           else: quoted
      end)

    text =
      Regex.replace(~r/(?<![\w#\/"'`(\[])(\.\.[^\s)\]>"'`]+)/, text, fn bare, target ->
        if dangling?(target, companions, skill_name),
          do: "'" <> target <> "'",
          else: bare
      end)

    assert_no_dangling_links!(text, companions, skill_name)
    text
  end

  # Fail-closed backstop (runs before --out is touched): after
  # de-linking, no resolvable form may still dangle to a non-companion.
  defp assert_no_dangling_links!(text, companions, skill_name) do
    targets =
      Regex.scan(~r/\]\(([^)\s]+)\)/, text) |> Enum.map(fn [_, t] -> t end) ++
        (Regex.scan(~r/href\s*=\s*["']([^"']*)["']/i, text) |> Enum.map(fn [_, t] -> t end)) ++
        (Regex.scan(~r/^\s*\[[^\]]+\]:\s*(\S+)/m, text) |> Enum.map(fn [_, t] -> t end)) ++
        (Regex.scan(~r/`([^`\s]+)`/, text)
         |> Enum.map(fn [_, t] -> t end)
         |> Enum.filter(&String.starts_with?(decoded_path(&1), "../"))) ++
        (Regex.scan(~r/(?<![\w#\/"'`(\[])(\.\.[^\s)\]>"'`]+)/, text)
         |> Enum.map(fn [_, t] -> t end))

    case Enum.find(targets, &dangling?(&1, companions, skill_name)) do
      nil -> :ok
      target -> Mix.raise("qr.bundle: refusing skill body with dangling link #{inspect(target)}")
    end
  end

  defp dangling?(target, companions, skill_name) do
    path = decoded_path(target)

    path != "" and String.ends_with?(path, [".md", ".json"]) and
      not String.contains?(path, "://") and
      not String.starts_with?(path, "/") and
      not MapSet.member?(companions, normalized_rel(path, skill_name))
  end

  # Mirror skills.build decoding (backslash + repeated percent-decode,
  # fragment/query stripped) so encoded spellings cannot evade checks.
  defp decoded_path(target) do
    target
    |> String.replace("\\", "/")
    |> percent_decode_all()
    |> String.split(["#", "?"])
    |> hd()
  end

  defp percent_decode_all(text),
    do: Enum.reduce(1..3, text, fn _, acc -> decode_percent(acc) end)

  defp decode_percent(text) do
    Regex.replace(~r/%([0-9A-Fa-f]{2})/, text, fn _, hex ->
      <<String.to_integer(hex, 16)>>
    end)
  end

  # Lexically resolves `./`, `a/../` and `../<skill>/` spellings against
  # the skill directory, so every spelling of a companion path matches.
  defp normalized_rel(path, skill_name) do
    base = Path.join("/", skill_name)
    path |> Path.expand(base) |> Path.relative_to(base)
  end

  # Staged first: every byte is written to a temp dir and every stale /
  # destination path is preflighted (no symlink component under `out`,
  # canonical destination equal to the intended one, no directory in
  # the way) before `out` is touched. Remove
  # and copy failures raise rather than being discarded.
  defp write_bundle(out, files) do
    entries =
      Enum.map(files, fn {rel, bytes} ->
        %{"path" => rel, "sha256" => sha256(bytes), "bytes" => byte_size(bytes)}
      end)

    staged = files ++ [{@manifest, encode(%{"files" => entries})}]
    stale = previous_paths(out) -- Enum.map(files, &elem(&1, 0))
    stage = stage_bundle(out, staged)

    try do
      preflight!(out, stale, staged)

      Enum.each(stale, &remove_stale!(out, &1))
      Enum.each(staged, fn {rel, _bytes} -> copy_staged!(stage, out, rel) end)
    after
      File.rm_rf(stage)
    end
  end

  # Staging lives in the system temp dir (never beside `--out`, where
  # a pre-planted symlink at a predictable name could redirect writes),
  # created with an exclusive mkdir and lstat-verified before any write;
  # subdirectories are likewise created component-by-component with
  # exclusive mkdir + lstat checks, and refused if a component appears.
  defp stage_bundle(_out, staged) do
    stage = exclusive_stage_dir()

    try do
      Enum.each(staged, fn {rel, bytes} ->
        path = Path.join(stage, rel)
        mkdir_stage_dirs!(stage, Path.dirname(rel))

        case File.lstat(path) do
          {:error, _} -> :ok
          {:ok, _} -> Mix.raise("qr.bundle: staging path #{inspect(rel)} already exists")
        end

        case File.write(path, bytes, [:write, :exclusive]) do
          :ok -> :ok
          {:error, reason} -> Mix.raise("qr.bundle: staging #{rel} failed: #{:file.format_error(reason)}")
        end
      end)

      stage
    rescue
      error ->
        File.rm_rf(stage)
        reraise_mix(error)
    end
  end

  defp reraise_mix(%Mix.Error{} = error), do: raise(error)
  defp reraise_mix(error),
    do: Mix.raise("qr.bundle: staging output failed: #{Exception.message(error)}")

  defp exclusive_stage_dir(attempts \\ 100)

  defp exclusive_stage_dir(0),
    do: Mix.raise("qr.bundle: cannot create an exclusive staging directory in #{System.tmp_dir!()}")

  defp exclusive_stage_dir(attempts) do
    candidate =
      Path.join(System.tmp_dir!(), ".qr-bundle-stage-#{System.unique_integer([:positive, :monNow])}")

    case File.mkdir(candidate) do
      :ok ->
        case File.lstat(candidate) do
          {:ok, %{type: :directory}} -> candidate
          _ -> Mix.raise("qr.bundle: refusing staging path #{inspect(candidate)}")
        end

      {:error, :eexist} ->
        exclusive_stage_dir(attempts - 1)

      {:error, reason} ->
        Mix.raise("qr.bundle: cannot create staging dir #{inspect(candidate)}: #{:file.format_error(reason)}")
    end
  end

  defp mkdir_stage_dirs!(stage, "."), do: :ok

  defp mkdir_stage_dirs!(stage, rel_dir) do
    rel_dir
    |> Path.split()
    |> Enum.reduce(stage, fn part, acc ->
      path = Path.join(acc, part)

      case File.mkdir(path) do
        :ok -> :ok
        {:error, :eexist} -> :ok
        {:error, reason} -> Mix.raise("qr.bundle: cannot create staging dir #{inspect(path)}: #{:file.format_error(reason)}")
      end

      case File.lstat(path) do
        {:ok, %{type: :directory}} -> path
        _ -> Mix.raise("qr.bundle: refusing staging component #{inspect(path)}")
      end
    end)

    :ok
  end

  defp preflight!(out, stale, staged) do
    case File.lstat(out) do
      {:ok, %{type: :symlink}} ->
        Mix.raise("qr.bundle: refusing to write through symlinked output dir #{inspect(out)}")

      _ ->
        :ok
    end

    File.mkdir_p!(out)
    out_canonical = canonicalize(out)

    Enum.each(stale, fn rel ->
      target = Path.join(out, rel)
      assert_contained!(out, out_canonical, target, rel)

      case File.lstat(target) do
        {:ok, %{type: :directory}} ->
          Mix.raise("qr.bundle: stale path #{inspect(rel)} is a directory; refusing to proceed")

        _ ->
          :ok
      end
    end)

    Enum.each(staged, fn {rel, _bytes} ->
      target = Path.join(out, rel)
      assert_contained!(out, out_canonical, target, rel)

      case File.lstat(target) do
        {:ok, %{type: :symlink}} ->
          Mix.raise("qr.bundle: refusing to write through symlink at #{inspect(rel)}")

        {:ok, %{type: :directory}} ->
          Mix.raise("qr.bundle: destination #{inspect(rel)} is a directory; refusing to proceed")

        _ ->
          :ok
      end
    end)
  end

  # No symlink component is allowed anywhere under `out` (an
  # intermediate link aliasing a sibling inside `out` would pass a
  # mere containment check yet make one skill overwrite another),
  # and the canonical destination must equal the intended one.
  defp assert_contained!(out, out_canonical, target, rel) do
    assert_no_symlink_under!(out, rel)

    expected = Path.join(out_canonical, rel)
    canonical = canonicalize(target)

    if canonical == expected do
      :ok
    else
      Mix.raise(
        "qr.bundle: refusing path #{inspect(rel)}: symlink under output dir (canonical destination #{inspect(canonical)} escapes its intended destination #{inspect(expected)})"
      )
    end
  end

  defp assert_no_symlink_under!(out, rel) do
    out = Path.expand(out)

    rel
    |> Path.split()
    |> Enum.reduce(out, fn part, acc ->
      path = Path.join(acc, part)

      case File.lstat(path) do
        {:ok, %{type: :symlink}} ->
          Mix.raise(
            "qr.bundle: refusing path #{inspect(rel)}: symlink component at #{inspect(path)} under output dir"
          )

        _ ->
          path
      end
    end)

    :ok
  end

  defp remove_stale!(out, rel) do
    assert_no_symlink_under!(out, rel)
    path = Path.join(out, rel)

    case File.lstat(path) do
      {:error, _} ->
        :ok

      {:ok, _} ->
        case File.rm(path) do
          :ok -> :ok
          {:error, reason} -> Mix.raise("qr.bundle: cannot remove stale #{rel}: #{:file.format_error(reason)}")
        end
    end
  end

  defp copy_staged!(stage, out, rel) do
    assert_no_symlink_under!(out, rel)
    dest = Path.join(out, rel)
    File.mkdir_p!(Path.dirname(dest))

    case File.cp(Path.join(stage, rel), dest) do
      {:ok, _} -> :ok
      {:error, reason} -> Mix.raise("qr.bundle: cannot write #{rel}: #{:file.format_error(reason)}")
    end
  end

  # Canonicalizes `path`, resolving every existing symlink component
  # (lexically for the rest), so containment checks follow links on
  # disk rather than trusting the lexical path.
  defp canonicalize(path, depth \\ 0)

  defp canonicalize(_path, depth) when depth > 40,
    do: Mix.raise("qr.bundle: symlink loop while resolving output path")

  defp canonicalize(path, depth) do
    expanded = Path.expand(path)

    case symlink_prefix(expanded) do
      nil ->
        expanded

      {prefix, target} ->
        rest = Path.relative_to(expanded, prefix)
        base = if Path.type(target) == :absolute, do: target, else: Path.join(Path.dirname(prefix), target)
        joined = if rest == ".", do: base, else: Path.join(base, rest)
        canonicalize(joined, depth + 1)
    end
  end

  defp symlink_prefix(path) do
    path
    |> Path.split()
    |> path_prefixes()
    |> Enum.find_value(fn prefix ->
      case File.lstat(prefix) do
        {:ok, %{type: :symlink}} ->
          case File.read_link(prefix) do
            {:ok, target} ->
              {prefix, target}

            {:error, reason} ->
              Mix.raise(
                "qr.bundle: refusing path #{inspect(path)}: cannot read symlink #{inspect(prefix)}: #{:file.format_error(reason)}"
              )
          end

        _ ->
          nil
      end
    end)
  end

  defp path_prefixes([]), do: []
  defp path_prefixes([part]), do: [part]

  defp path_prefixes([part | rest]),
    do: [part | Enum.map(path_prefixes(rest), &Path.join(part, &1))]

  # Paths recorded by an earlier run; anything escaping `out` is ignored.
  defp previous_paths(out) do
    with {:ok, raw} <- File.read(Path.join(out, @manifest)),
         {:ok, %{"files" => entries}} when is_list(entries) <- Jason.decode(raw) do
      for %{"path" => path} when is_binary(path) <- entries,
          match?({:ok, _}, Path.safe_relative(path, out)),
          do: path
    else
      _ -> []
    end
  end

  defp encode(term), do: Jason.encode!(ordered(term), pretty: true) <> "\n"

  # Sorted object keys, so bytes do not depend on map iteration order.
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
