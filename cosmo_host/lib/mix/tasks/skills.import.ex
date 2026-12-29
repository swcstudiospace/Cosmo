defmodule Mix.Tasks.Skills.Import do
  @shortdoc "Converts a project's SKILL.md files into carried SKILL.json skills"

  @moduledoc """
  Converts every `SKILL.md` under a source directory into the host's skill
  format at `priv/skills/<pack>/<directory>/SKILL.json`, recording where it came
  from. Only `SKILL.md` is carried: the other files beside it are listed in the
  provenance as `uncarried_files`, and links to them are written as plain text.

      mix skills.import <source>... --pack NAME --license ID --repo URL \\
        --commit SHA --license-file PATH [--only a,b] [--exclude a,b]

  Then run `mix skills.build --force` and `mix verify.carried`.
  """

  use Mix.Task

  @max_bytes 262_144
  @switches [
    pack: :string,
    license: :string,
    repo: :string,
    commit: :string,
    license_file: :string,
    only: :string,
    exclude: :string
  ]

  @impl Mix.Task
  def run(args) do
    {options, sources} = OptionParser.parse!(args, strict: @switches)

    for key <- [:pack, :license, :repo, :commit, :license_file], !options[key] do
      Mix.raise("skills.import needs --#{String.replace(to_string(key), "_", "-")}")
    end

    if sources == [], do: Mix.raise("skills.import needs a source directory")

    pack = options[:pack]
    only = names(options[:only])
    exclude = names(options[:exclude]) || MapSet.new()
    target = Path.join(["priv/skills", pack])

    skills =
      sources
      |> Enum.flat_map(fn source -> Path.wildcard(Path.join(source, "**/SKILL.md")) end)
      |> Enum.map(fn file -> {Path.basename(Path.dirname(file)), file} end)
      |> Enum.filter(fn {name, _} -> only == nil or name in only end)
      |> Enum.reject(fn {name, _} -> name in exclude end)

    duplicates = skills |> Enum.frequencies_by(&elem(&1, 0)) |> Enum.filter(&(elem(&1, 1) > 1))
    if duplicates != [], do: Mix.raise("two skills share a name: #{inspect(duplicates)}")

    Enum.each(skills, &write!(&1, target, options))
    File.mkdir_p!(target)
    File.cp!(options[:license_file], Path.join(target, "LICENSE"))
    Mix.shell().info("skills.import: #{length(skills)} skills into #{target}")
  end

  defp names(nil), do: nil
  defp names(value), do: value |> String.split(",", trim: true) |> MapSet.new()

  defp write!({name, file}, target, options) do
    source = File.read!(file)
    directory = Path.join(target, name)
    output = Path.join(directory, "SKILL.json")
    json = Jason.encode!(convert(name, source, file, options), pretty: true) <> "\n"

    if byte_size(json) > @max_bytes,
      do: Mix.raise("#{file} is over #{@max_bytes} bytes once converted")

    File.mkdir_p!(directory)
    File.write!(output, json)
  end

  @doc "One skill as the map that becomes its `SKILL.json`."
  @spec convert(String.t(), binary(), Path.t(), keyword()) :: map()
  def convert(name, source, file, options) do
    {front, body} = split(source)
    pack = options[:pack]

    note =
      "Carried from #{options[:repo]} (#{options[:license]}). Tool and command names " <>
        "in it are that project's: use this host's own, and its approval rules."

    %{
      "schema_version" => "1.0.0",
      "name" => name,
      "description" => field(front, "description") || name,
      "id" => "#{pack}/#{name}",
      "pack" => pack,
      "bots" => [],
      "gates" => [],
      "body" => %{
        "content" => "<content>\n#{note}\n\n#{body |> String.trim() |> unlink()}\n</content>"
      },
      "provenance" => %{
        "converted_from" => Path.join(pack, "#{name}/SKILL.md"),
        "source_repo" => options[:repo],
        "source_commit" => options[:commit],
        "license" => options[:license],
        "source_format" => "Markdown with YAML frontmatter",
        "source_sha256" => :sha256 |> :crypto.hash(source) |> Base.encode16(case: :lower),
        "source_bytes" => byte_size(source),
        "uncarried_files" => beside(file)
      },
      "referenced_files" => [],
      "links" => []
    }
  end

  # A link to a file that is not carried would be a dead reference: keep its
  # words and say so. Web addresses and in-page anchors stay links.
  defp unlink(body) do
    body =
      Regex.replace(~r/\[([^\]]*)\]\(([^)\s]+)\)/, body, fn whole, text, target ->
        if String.contains?(target, "://") or String.starts_with?(target, ["#", "mailto:"]),
          do: whole,
          else: "#{text} (not carried: #{String.replace(target, "../", "")})"
      end)

    Regex.replace(~r/`\.\.\/([^`\s]*)`/, body, "\\1")
  end

  defp beside(file) do
    directory = Path.dirname(file)

    directory
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, directory))
    |> Enum.reject(&(&1 == "SKILL.md"))
    |> Enum.sort()
  end

  defp split("---\n" <> rest) do
    case String.split(rest, ~r/^---[ \t]*$/m, parts: 2) do
      [front, body] -> {front, body}
      [_] -> {"", rest}
    end
  end

  defp split(source), do: {"", source}

  # The two frontmatter forms in use: `key: value` (quoted or not) and a block
  # scalar (`key: >` or `key: |`) with indented lines.
  defp field(front, key) do
    lines = String.split(front, "\n")

    case Enum.drop_while(lines, &(not String.starts_with?(&1, key <> ":"))) do
      [] ->
        nil

      [first | rest] ->
        value = first |> String.replace_prefix(key <> ":", "") |> String.trim()

        if value in ["", ">", "|", ">-", "|-"] do
          rest
          |> Enum.take_while(&(String.starts_with?(&1, " ") or &1 == ""))
          |> Enum.map_join(" ", &String.trim/1)
          |> String.trim()
        else
          unquote_value(value)
        end
    end
  end

  defp unquote_value(<<quote, rest::binary>>) when quote in [?", ?'] do
    String.trim_trailing(rest, <<quote>>)
  end

  defp unquote_value(value), do: value
end
