defmodule Mix.Tasks.Qr.Bundle do
  @shortdoc "Generates the quantum-rainforest skill pack from a 000_foundations tree"

  @moduledoc """
  Generates the `quantum-rainforest` skills pack from the supercompute
  `000_foundations` tree and the vendored kernel specifications.

      mix qr.bundle --source <000_foundations> --commit <sha> [--spec priv/spec] [--out priv/skills/quantum-rainforest]

  One skill is written per `<out>/<name>/SKILL.json`: `qr-foundations`
  (`FRAMEWORK.json`), `qr-cognitiveos`, `qr-etd`, `qr-tag-registry`
  (the `meta/` files of the same name) and `qr-level-NN-<slug>` for each
  of the 21 `levels/NN-<slug>/LEVEL.json`. Every other JSON file under a
  level directory is a companion of that level's skill;
  `meta/julia-disposition.json` and `meta/provenance.json` are companions
  of `qr-foundations`. Companions are copied byte-identical, keeping
  their layout relative to the level (or, for `meta/`, to the source).

  The kernel specifications (`<spec>/cognitiveos/SPEC.md` and
  `<spec>/spacetime/SPEC.md`) are carried verbatim as `qr-spec-<kernel>-N`
  skills: the preamble and each `## ` heading with its subsections is one
  body section `sNN-<slug>`, and consecutive sections are packed up to
  32768 bytes per skill. Their provenance has no `commit`: the programme
  repositories they come from have none.

  Body sections of the other skills come from the source's `body` object when it has one,
  otherwise from its top-level keys. Markdown links that would not
  resolve inside the generated skill are de-linked in the body; the
  companion copies are never altered.

  `<out>/BUNDLE-MANIFEST.json` lists every generated file with its sha256
  and size, sorted by path. The output is deterministic. Files listed by
  a previous manifest that are no longer generated are removed; nothing
  else under `<out>` is touched. All sources are read and checked before
  anything is written.

  Afterwards run `mix skills.build --force` to record the new skills in
  the carry manifest.
  """

  use Mix.Task

  @pack "quantum-rainforest"
  @default_out "priv/skills/quantum-rainforest"
  @manifest "BUNDLE-MANIFEST.json"
  @level_count 21
  @default_spec "priv/spec"
  @spec_kernels ["cognitiveos", "spacetime"]
  # Keeps each spec SKILL.json well under the tool result cap once escaped.
  @spec_skill_bytes 32_768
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
      OptionParser.parse(args,
        strict: [source: :string, out: :string, commit: :string, spec: :string]
      )

    if rest != [] or invalid != [] do
      Mix.raise("qr.bundle: unexpected arguments #{inspect(rest ++ invalid)}")
    end

    source = Path.expand(required!(opts, :source))
    commit = required!(opts, :commit)
    out = Path.expand(Keyword.get(opts, :out, @default_out))

    spec = Path.expand(Keyword.get(opts, :spec, @default_spec))

    skills =
      (@single_skills ++ level_skills(source))
      |> Enum.flat_map(&skill_files(source, commit, &1))

    files =
      (skills ++ Enum.flat_map(@spec_kernels, &spec_skill_files(spec, &1)))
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

  defp json_files(source, rel_dir) do
    dir = Path.join(source, rel_dir)

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.flat_map(fn name ->
          rel = rel_dir <> "/" <> name

          cond do
            File.dir?(Path.join(source, rel)) -> json_files(source, rel)
            String.ends_with?(name, ".json") -> [rel]
            true -> []
          end
        end)

      {:error, reason} ->
        Mix.raise("qr.bundle: cannot list #{dir}: #{:file.format_error(reason)}")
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
    provenance = %{"source" => source_rel, "sha256" => sha256(raw), "commit" => commit}

    [
      skill_json(
        name,
        description(doc, name, source_rel),
        body(doc, source_rel, MapSet.new(paths)),
        paths,
        provenance
      )
      | Enum.map(companions, fn {path, bytes} -> {name <> "/" <> path, bytes} end)
    ]
  end

  defp spec_skill_files(spec, kernel) do
    source_rel = kernel <> "/SPEC.md"
    raw = read_source!(spec, source_rel)
    [preamble | headed] = Regex.split(~r/^(?=## )/m, raw)

    title =
      case Regex.run(~r/\A# (.+)/, preamble) do
        [_, title] -> title
        nil -> Mix.raise("qr.bundle: #{source_rel} does not start with a `# ` title")
      end

    sections = [{"s00-preamble", "preamble", preamble} | Enum.with_index(headed, &section/2)]
    provenance = %{"source" => source_rel, "sha256" => sha256(raw)}

    sections
    |> pack_sections()
    |> Enum.with_index(1)
    |> Enum.map(fn {group, index} ->
      headings = Enum.map_join(group, "; ", &elem(&1, 1))

      body =
        Map.new(group, fn {tag, _heading, text} ->
          {tag, wrap(tag, text |> String.trim_trailing() |> delink(MapSet.new()))}
        end)

      skill_json(
        "qr-spec-#{kernel}-#{index}",
        "#{title}, verbatim: #{headings}",
        body,
        [],
        provenance
      )
    end)
  end

  defp section(text, index) do
    [line | _] = String.split(text, "\n", parts: 2)
    heading = String.trim_leading(line, "## ")

    slug =
      heading
      |> String.replace(~r/\A\d+\.\s*/, "")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    number = String.pad_leading(Integer.to_string(index + 1), 2, "0")
    {"s#{number}-#{slug}", heading, text}
  end

  # Consecutive sections, as many per group as fit the byte budget.
  defp pack_sections(sections) do
    Enum.chunk_while(
      sections,
      {[], 0},
      fn {_tag, _heading, text} = section, {group, size} ->
        total = size + byte_size(text)

        if group != [] and total > @spec_skill_bytes,
          do: {:cont, Enum.reverse(group), {[section], byte_size(text)}},
          else: {:cont, {[section | group], total}}
      end,
      fn {group, _size} -> {:cont, Enum.reverse(group), {[], 0}} end
    )
  end

  defp skill_json(name, description, body, referenced, provenance) do
    skill = %{
      "schema_version" => "1.0.0",
      "id" => @pack <> "/" <> name,
      "name" => name,
      "pack" => @pack,
      "description" => description,
      "body" => body,
      "referenced_files" => Enum.map(referenced, &%{"path" => &1}),
      "provenance" => provenance
    }

    {name <> "/SKILL.json", encode(skill)}
  end

  defp read_source!(source, rel) do
    case File.read(Path.join(source, rel)) do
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

  defp body(doc, source_rel, companions) do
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
        {tag, wrap(tag, section_text(value, companions))}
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

  defp section_text(value, companions) when is_binary(value), do: delink(value, companions)

  defp section_text(value, companions),
    do: value |> ordered() |> Jason.encode!(pretty: true) |> delink(companions)

  defp wrap(tag, text) do
    open = "<" <> tag <> ">"
    close = "</" <> tag <> ">"

    if String.starts_with?(text, open) and String.ends_with?(text, close),
      do: text,
      else: open <> "\n" <> text <> "\n" <> close
  end

  # `mix skills.build` refuses body links that do not resolve on disk.
  defp delink(text, companions) do
    text =
      Regex.replace(~r/\]\(([^)\s]+)\)/, text, fn link, target ->
        if dangling?(target, companions), do: "] (" <> target <> ")", else: link
      end)

    Regex.replace(~r/`(\.\.\/[^`\s]+)`/, text, fn quoted, target ->
      if dangling?(target, companions), do: "'" <> target <> "'", else: quoted
    end)
  end

  defp dangling?(target, companions) do
    path = target |> String.split(["#", "?"]) |> hd()

    String.ends_with?(path, [".md", ".json"]) and not String.contains?(path, "://") and
      not String.starts_with?(path, "/") and not MapSet.member?(companions, path)
  end

  defp write_bundle(out, files) do
    stale = previous_paths(out) -- Enum.map(files, &elem(&1, 0))
    Enum.each(stale, &File.rm(Path.join(out, &1)))

    Enum.each(files, fn {rel, bytes} ->
      path = Path.join(out, rel)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, bytes)
    end)

    entries =
      Enum.map(files, fn {rel, bytes} ->
        %{"path" => rel, "sha256" => sha256(bytes), "bytes" => byte_size(bytes)}
      end)

    File.write!(Path.join(out, @manifest), encode(%{"files" => entries}))
  end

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
