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

    %{source: source, out: Path.join(tmp, "out")}
  end

  test "generation is deterministic, copies companions verbatim and emits valid skills",
       %{source: source, out: out} do
    run(source, out)
    first = snapshot(out)
    run(source, out)
    assert snapshot(out) == first

    assert first["qr-level-01-level/concepts/a.json"] ==
             File.read!(Path.join(source, "levels/01-level/concepts/a.json"))

    assert first["qr-foundations/meta/provenance.json"] ==
             File.read!(Path.join(source, "meta/provenance.json"))

    skills = for {path, raw} <- first, Path.basename(path) == "SKILL.json", do: {path, raw}
    assert length(skills) == 25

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

      source_raw = File.read!(Path.join(source, doc["provenance"]["source"]))
      assert doc["provenance"]["sha256"] == sha256(source_raw)
      assert doc["provenance"]["commit"] == "abc123"
    end

    listed = Jason.decode!(first["BUNDLE-MANIFEST.json"])["files"]
    paths = Enum.map(listed, & &1["path"])
    assert paths == first |> Map.delete("BUNDLE-MANIFEST.json") |> Map.keys() |> Enum.sort()

    for %{"path" => path, "sha256" => hash, "bytes" => bytes} <- listed do
      assert hash == sha256(first[path])
      assert bytes == byte_size(first[path])
    end
  end

  test "a removed companion does not survive regeneration", %{source: source, out: out} do
    run(source, out)
    File.rm!(Path.join(source, "levels/01-level/concepts/a.json"))
    run(source, out)

    refute File.exists?(Path.join(out, "qr-level-01-level/concepts/a.json"))
  end

  test "attributed sections are plain-wrapped and variant companion spellings survive delink",
       %{source: source, out: out} do
    level =
      ~s|<level ordinal="1">See [a](./concepts/a.json) [b](concepts/../concepts/a.json) [c](../qr-level-01-level/concepts/a.json) [d](gone.md)</level>|

    put(
      source,
      "levels/01-level/LEVEL.json",
      Jason.encode!(%{
        "body" => %{"level" => level, "overview" => ~s|<overview stage="seed">hi</overview>|}
      })
    )

    run(source, out)
    doc = Jason.decode!(File.read!(Path.join(out, "qr-level-01-level/SKILL.json")))

    # Attributed same-tag sections are plain-wrapped (matching the
    # committed bundle); the dangling link is de-linked inside.
    delinked = String.replace(level, "](gone.md)", "] (gone.md)")
    assert doc["body"]["level"] == "<level>\n" <> delinked <> "\n</level>"
    assert doc["body"]["overview"] == "<overview>\n<overview stage=\"seed\">hi</overview>\n</overview>"
    assert doc["body"]["level"] =~ "](./concepts/a.json)"
    assert doc["body"]["level"] =~ "](concepts/../concepts/a.json)"
    assert doc["body"]["level"] =~ "](../qr-level-01-level/concepts/a.json)"
    refute doc["body"]["level"] =~ "](gone.md)"
    assert doc["body"]["level"] =~ "] (gone.md)"
  end

  test "a stale path escaping out through a symlink is refused before anything is touched",
       %{source: source, out: out} do
    run(source, out)
    tmp = Path.dirname(out)
    outside = Path.join(tmp, "outside")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "stale.json"), "secret")
    File.ln_s!(outside, Path.join(out, "linkdir"))

    manifest_path = Path.join(out, "BUNDLE-MANIFEST.json")
    manifest = Jason.decode!(File.read!(manifest_path))

    tampered =
      Map.put(manifest, "files", manifest["files"] ++ [%{"path" => "linkdir/stale.json"}])

    File.write!(manifest_path, Jason.encode!(tampered))
    manifest_before = File.read!(manifest_path)
    File.rm!(Path.join(source, "levels/01-level/concepts/a.json"))

    assert_raise Mix.Error, ~r/symlink/, fn -> run(source, out) end
    assert File.read!(Path.join(outside, "stale.json")) == "secret"
    assert File.read!(manifest_path) == manifest_before
    assert File.exists?(Path.join(out, "qr-level-01-level/concepts/a.json"))
  end

  test "a symlinked directory cycle under levels refuses without writing",
       %{source: source, out: out} do
    File.ln_s!(Path.join(source, "levels/01-level"), Path.join(source, "levels/01-level/loop"))

    assert_raise Mix.Error, ~r/symlink cycle/, fn -> run(source, out) end
    refute File.exists?(out)
  end

  test "a symlinked companion escaping --source refuses without writing",
       %{source: source, out: out} do
    outside = Path.join(Path.dirname(out), "outside.json")
    File.write!(outside, ~s({"secret": true}))
    File.ln_s!(outside, Path.join(source, "levels/01-level/concepts/escape.json"))

    assert_raise Mix.Error, ~r/escapes source dir/, fn -> run(source, out) end
    refute File.exists?(out)
  end

  test "a symlinked level subdirectory escaping --source refuses without writing",
       %{source: source, out: out} do
    outside_dir = Path.join(Path.dirname(out), "outside-dir")
    File.mkdir_p!(outside_dir)
    File.write!(Path.join(outside_dir, "x.json"), "{}")
    File.ln_s!(outside_dir, Path.join(source, "levels/01-level/escape-dir"))

    assert_raise Mix.Error, ~r/escapes source dir/, fn -> run(source, out) end
    refute File.exists?(out)
  end

  test "an intermediate output symlink aliasing a sibling skill refuses before anything is overwritten",
       %{source: source, out: out} do
    run(source, out)
    manifest_before = File.read!(Path.join(out, "BUNDLE-MANIFEST.json"))
    etd_before = File.read!(Path.join(out, "qr-etd/SKILL.json"))
    File.rm_rf!(Path.join(out, "qr-cognitiveos"))
    File.ln_s!(Path.join(out, "qr-etd"), Path.join(out, "qr-cognitiveos"))

    assert_raise Mix.Error, ~r/symlink/, fn -> run(source, out) end
    assert File.read!(Path.join(out, "qr-etd/SKILL.json")) == etd_before
    assert File.read!(Path.join(out, "BUNDLE-MANIFEST.json")) == manifest_before
  end

  test "a stale path that is now a directory refuses before anything is written",
       %{source: source, out: out} do
    run(source, out)
    manifest_before = File.read!(Path.join(out, "BUNDLE-MANIFEST.json"))
    stale = Path.join(out, "qr-level-01-level/concepts/a.json")
    File.rm!(stale)
    File.mkdir_p!(stale)
    File.rm!(Path.join(source, "levels/01-level/concepts/a.json"))

    assert_raise Mix.Error, ~r/is a directory/, fn -> run(source, out) end
    assert File.read!(Path.join(out, "BUNDLE-MANIFEST.json")) == manifest_before
  end

  test "a missing source file or level refuses without writing", %{source: source, out: out} do
    File.rm!(Path.join(source, "meta/provenance.json"))
    assert_raise Mix.Error, ~r/meta\/provenance\.json/, fn -> run(source, out) end

    put(source, "meta/provenance.json", "{}")
    File.rm_rf!(Path.join(source, "levels/07-level"))
    assert_raise Mix.Error, ~r/01\.\.21/, fn -> run(source, out) end

    refute File.exists?(out)
  end

  defp run(source, out),
    do: Bundle.run(["--source", source, "--out", out, "--commit", "abc123"])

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
