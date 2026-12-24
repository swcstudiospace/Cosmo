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
    out = Path.expand(Keyword.get(opts, :out, @default_out))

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

    numbers = Enum.map(levels, &elem(&1, 0))

    if numbers != Enum.to_list(1..@level_count) do
      Mix.raise(
        "qr.bundle: expected level directories 01..#{@level_count} under #{levels_dir}, " <>
          "found #{inspect(numbers)}"
      )
    end

    Enum.map(levels, fn {_number, dir} ->
      level = "levels/" <> dir <> "/LEVEL.json"
      {"qr-level-" <> dir, level, json_files(source, "levels/" <> dir, MapSet.new()) -- [level]}
    end)
  end

  defp json_files(source, rel_dir, visited) do
    abs = Path.expand(Path.join(source, rel_dir))
    if MapSet.member?(visited, abs), do: Mix.raise("qr.bundle: directory cycle at #{rel_dir}")
    visited = MapSet.put(visited, abs)

    abs
    |> list_dir!(rel_dir)
    |> Enum.flat_map(fn name ->
      rel = rel_dir <> "/" <> name
      stat = lstat!(Path.join(source, rel), rel)

      cond do
        stat.type == :directory -> json_files(source, rel, visited)
        stat.type == :regular and String.ends_with?(name, ".json") -> [rel]
        true -> Mix.raise("qr.bundle: refusing non-JSON/non-regular entry #{rel} (#{stat.type}) in level directory")
      end
    end)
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
    parts = String.split(rel, "/")

    if Path.type(rel) != :relative or rel == "" or ".." in parts or "." in parts do
      Mix.raise("qr.bundle: unsafe generated path #{inspect(rel)} from #{context}")
    end

    rel
  end

  defp validate_output_paths!(files) do
    Enum.each(files, fn {rel, _} -> validate_rel!(rel, "output") end)
    paths = Enum.map(files, &elem(&1, 0))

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

    Regex.replace(~r/`(\.\.?\/[^`\s]+|\/[^`\s]+)`/, text, fn quoted, target ->
      if dangling?(target, normalized), do: "'" <> target <> "'", else: quoted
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
    decoded = raw |> String.replace("\\", "/") |> percent_decode_all()

    path =
      decoded
      |> String.split(["#", "?"])
      |> hd()
      |> normalize_path()

    cond do
      external? -> false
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
    validate_output_paths!(files)
    uniq = System.unique_integer([:positive])
    staging = out <> ".tmp-#{uniq}"
    backup = out <> ".bak-#{uniq}"

    try do
      File.mkdir_p!(staging)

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

      if File.exists?(out) do
        File.rename!(out, backup)

        try do
          File.rename!(staging, out)
        rescue
          e ->
            safe_rename(backup, out)
            reraise e, __STACKTRACE__
        end

        safe_rm_rf!(backup)
      else
        File.rename!(staging, out)
      end
    rescue
      e ->
        safe_rm_rf(staging)
        # If the swap was interrupted after out -> backup, restore
        # the previous pack; never mask the original error.
        if File.exists?(backup) and not File.exists?(out), do: safe_rename(backup, out)
        if File.exists?(backup) and File.exists?(out), do: safe_rm_rf(backup)
        reraise e, __STACKTRACE__
    end
  end

  defp safe_rename(from, to) do
    File.rename(from, to)
  rescue
    _ -> :error
  end

  defp safe_rm_rf(path), do: File.rm_rf(path)
  defp safe_rm_rf!(path) do
    case File.rm_rf(path) do
      {:ok, _} -> :ok
      {:error, reason, _} -> Mix.raise("qr.bundle: cannot remove #{path}: #{:file.format_error(reason)}")
    end
  rescue
    e in Mix.Error -> reraise e, __STACKTRACE__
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
