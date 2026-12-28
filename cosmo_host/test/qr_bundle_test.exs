defmodule Mix.Tasks.Qr.BundleTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Qr.Bundle

  setup do
    tmp = Path.join(System.tmp_dir!(), "qr-bundle-#{System.unique_integer([:positive])}")
    File.rm_rf!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)

    source = Path.join(tmp, "000_foundations")

    for rel <- ~w(FRAMEWORK.json meta/cognitiveos.json meta/etd.json meta/tag-registry.json
                  meta/julia-disposition.json meta/provenance.json) do
      put(source, rel, ~s({"title": "#{rel}", "1-intro": "text"}))
    end

    for n <- 1..21 do
      number = String.pad_leading("#{n}", 2, "0")

      put(
        source,
        "levels/#{number}-level/LEVEL.json",
        ~s|{"body": {"overview": "See [gone](gone.md)."}}|
      )
    end

    # Unusual formatting proves companions are not re-encoded.
    put(source, "levels/01-level/concepts/a.json", "{ \"b\":2,\n\n\"a\" :1 }")

    spec = Path.join(tmp, "spec")

    for kernel <- ~w(cognitiveos spacetime) do
      put(spec, kernel <> "/SPEC.md", "# #{kernel}\n\nPreamble.\n\n## 1. Scope\n\ntext\n")
    end

    %{source: source, spec: spec, out: Path.join(tmp, "out")}
  end

  test "generation is deterministic, copies companions verbatim and emits valid skills",
       %{source: source, spec: spec, out: out} do
    run(source, spec, out)
    first = snapshot(out)
    run(source, spec, out)
    assert snapshot(out) == first

    assert first["qr-level-01-level/concepts/a.json"] ==
             File.read!(Path.join(source, "levels/01-level/concepts/a.json"))

    assert first["qr-foundations/meta/provenance.json"] ==
             File.read!(Path.join(source, "meta/provenance.json"))

    skills = for {path, raw} <- first, Path.basename(path) == "SKILL.json", do: {path, raw}
    assert length(skills) == 27

    for {path, raw} <- skills do
      doc = Jason.decode!(raw)
      name = Path.dirname(path)

      assert Enum.sort(Map.keys(doc)) ==
               ~w(body description id name pack provenance referenced_files schema_version)

      assert doc["name"] == name
      assert doc["id"] == "quantum-rainforest/" <> name
      assert doc["pack"] == "quantum-rainforest"

      for {tag, text} <- doc["body"] do
        assert tag =~ ~r/\A[A-Za-z_][A-Za-z0-9._-]*\z/
        assert String.starts_with?(text, "<#{tag}>")
        assert String.ends_with?(text, "</#{tag}>")
        refute text =~ "](gone.md)"
      end

      for %{"path" => ref} <- doc["referenced_files"] do
        assert Map.has_key?(first, name <> "/" <> ref)
      end

      {root, commit} =
        if String.starts_with?(name, "qr-spec-"), do: {spec, nil}, else: {source, "abc123"}

      source_raw = File.read!(Path.join(root, doc["provenance"]["source"]))
      assert doc["provenance"]["sha256"] == sha256(source_raw)
      assert doc["provenance"]["commit"] == commit
    end

    listed = Jason.decode!(first["BUNDLE-MANIFEST.json"])["files"]
    paths = Enum.map(listed, & &1["path"])
    assert paths == first |> Map.delete("BUNDLE-MANIFEST.json") |> Map.keys() |> Enum.sort()

    for %{"path" => path, "sha256" => hash, "bytes" => bytes} <- listed do
      assert hash == sha256(first[path])
      assert bytes == byte_size(first[path])
    end
  end

  test "a removed companion does not survive regeneration", %{
    source: source,
    spec: spec,
    out: out
  } do
    run(source, spec, out)
    File.rm!(Path.join(source, "levels/01-level/concepts/a.json"))
    run(source, spec, out)

    refute File.exists?(Path.join(out, "qr-level-01-level/concepts/a.json"))
  end

  test "a missing source file or level refuses without writing", %{
    source: source,
    spec: spec,
    out: out
  } do
    File.rm!(Path.join(source, "meta/provenance.json"))
    assert_raise Mix.Error, ~r/meta\/provenance\.json/, fn -> run(source, spec, out) end

    put(source, "meta/provenance.json", "{}")
    File.rm_rf!(Path.join(source, "levels/07-level"))
    assert_raise Mix.Error, ~r/01\.\.21/, fn -> run(source, spec, out) end

    refute File.exists?(out)
  end

  test "a missing spec file refuses without writing", %{source: source, spec: spec, out: out} do
    File.rm!(Path.join(spec, "spacetime/SPEC.md"))
    assert_raise Mix.Error, ~r/spacetime\/SPEC\.md/, fn -> run(source, spec, out) end

    refute File.exists?(out)
  end

  defp run(source, spec, out) do
    Bundle.run(["--source", source, "--spec", spec, "--out", out, "--commit", "abc123"])
  end

  defp put(root, rel, content) do
    path = Path.join(root, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp snapshot(out) do
    for path <- Path.wildcard(Path.join(out, "**")), File.regular?(path), into: %{} do
      {Path.relative_to(path, out), File.read!(path)}
    end
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
