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

  test "a missing source file or level refuses without writing", %{source: source, out: out} do
    File.rm!(Path.join(source, "meta/provenance.json"))
    assert_raise Mix.Error, ~r/meta\/provenance\.json/, fn -> run(source, out) end

    put(source, "meta/provenance.json", "{}")
    File.rm_rf!(Path.join(source, "levels/07-level"))
    assert_raise Mix.Error, ~r/01\.\.21/, fn -> run(source, out) end

    refute File.exists?(out)
  end

  test "delinks every dangling link form but keeps companion forms", %{source: source, out: out} do
    body =
      ~s|{"body": {"overview": "[a](gone.md \\"t\\") [b](./concepts/a.json) [c](../qr-level-02-level/concepts/x.json) [d](/abs/x.json) [e](%63oncepts/a.json) [f](https://example.com/x.md) [g](%252e%252e%252fgone.md) [h](%3A%2F%2Fexample.com/x.md) `../gone.md` `gone.md` [ref][r1] bare gone-bare.md bare concepts/a.json [nul](a%00.md) <a href=\\"gone-html.json\\">html</a> <a href=\\"./concepts/a.json\\">keep</a>\n\n[r1]: gone-ref.md"}}|

    put(source, "levels/01-level/LEVEL.json", body)
    run(source, out)
    doc = Jason.decode!(File.read!(Path.join(out, "qr-level-01-level/SKILL.json")))
    text = doc["body"]["overview"]
    refute text =~ "](gone.md"
    refute text =~ "](/abs/x.json)"
    refute text =~ "](../qr-level-02-level/concepts/x.json)"
    refute text =~ "](%252e%252e%252fgone.md)"
    refute text =~ "](%3A%2F%2Fexample.com/x.md)"
    refute text =~ "`../gone.md`"
    refute text =~ "`gone.md`"
    assert text =~ "'../gone.md'"
    assert text =~ "'gone.md'"
    assert text =~ "](./concepts/a.json)"
    assert text =~ "](%63oncepts/a.json)"
    assert text =~ "](https://example.com/x.md)"
    refute text =~ "[ref][r1]"
    refute text =~ "[r1]: gone-ref.md"
    refute text =~ "gone-html.json"
    assert text =~ ">html</a>" or text =~ "html"
    assert text =~ "href=\"./concepts/a.json\""
    # Bare prose mentions are not links skills.build resolves, so
    # they are carried verbatim (matching the committed pack).
    assert text =~ "bare gone-bare.md bare concepts/a.json"
    refute text =~ "'gone-bare.md'"
    refute text =~ "](a%00.md)"
  end

  test "symlinked out and a held lock refuse without touching the target", %{source: source, out: out} do
    run(source, out)
    tmp = Path.dirname(out)
    target = Path.join(tmp, "elsewhere")
    File.mkdir_p!(target)
    File.write!(Path.join(target, "sentinel.txt"), "keep")
    link_out = out <> "-link"
    File.ln_s!(target, link_out)

    assert_raise Mix.Error, ~r/symlink/, fn ->
      Bundle.run(["--source", source, "--out", link_out, "--commit", "abc123"])
    end

    assert File.read!(Path.join(target, "sentinel.txt")) == "keep"

    File.mkdir!(out <> ".lock")
    assert_raise Mix.Error, ~r/cannot lock/, fn -> run(source, out) end
    assert File.exists?(Path.join(out, "BUNDLE-MANIFEST.json"))
    File.rmdir!(out <> ".lock")

    # A stale lock (mtime backdated past the stale threshold) is
    # reclaimed instead of blocking forever (F-4). Backdate in
    # local time: lstat mtimes are local NaiveDateTimes.
    File.mkdir!(out <> ".lock")
    old = NaiveDateTime.add(NaiveDateTime.local_now(), -3600, :second)
    File.change_time!(out <> ".lock", old)
    run(source, out)
    refute File.exists?(out <> ".lock")

    # A lock whose owner is alive is never reclaimed however old
    # its mtime is: age alone must not break mutual exclusion for
    # a long-running first run.
    File.mkdir!(out <> ".lock")
    pid = :erlang.system_info(:os_pid)
    File.write!(Path.join(out <> ".lock", "owner"), "#{pid} #{System.os_time(:second)} other-token\n")
    File.change_time!(out <> ".lock", old)
    assert_raise Mix.Error, ~r/cannot lock/, fn -> run(source, out) end
    assert File.exists?(Path.join(out <> ".lock", "owner"))
    File.rm_rf!(out <> ".lock")

    # A symlink planted inside the old pack is unlinked, not followed,
    # when the backup is removed on regeneration (F-6).
    outside = Path.join(tmp, "outside-target")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "keep.txt"), "keep")
    File.ln_s!(outside, Path.join(out, "qr-level-01-level/planted-link"))
    run(source, out)
    assert File.read!(Path.join(outside, "keep.txt")) == "keep"

    # Backslash separators in generated paths are refused (F-7).
    put(source, "levels/01-level/concepts/a\\b.json", "{}")
    assert_raise Mix.Error, ~r/unsafe generated path/, fn -> run(source, out) end
  end

  test "tag collisions, scalar docs, bad level names and symlinks refuse; failures keep a prior pack",
       %{source: source, out: out} do
    put(source, "levels/01-level/LEVEL.json", ~s|{"a b": "1", "a-b": "2"}|)
    assert_raise Mix.Error, ~r/collide/, fn -> run(source, out) end

    put(source, "levels/01-level/LEVEL.json", ~s|"scalar"|)
    assert_raise Mix.Error, ~r/no content/, fn -> run(source, out) end

    put(source, "levels/01-level/LEVEL.json", ~s|{"body": {"overview": "ok"}}|)
    File.mkdir_p!(Path.join(source, "levels/99-BAD"))
    assert_raise Mix.Error, ~r/not NN-slug/, fn -> run(source, out) end
    File.rm_rf!(Path.join(source, "levels/99-BAD"))

    # Attributed already-wrapped sections are normalised, not
    # double-wrapped; stray/non-JSON entries and symlinked
    # intermediate dirs refuse.
    put(source, "levels/01-level/LEVEL.json", ~s|{"body": {"overview": "<overview lang=\\"en\\">hi</overview>"}}|)
    run(source, out)
    doc2 = Jason.decode!(File.read!(Path.join(out, "qr-level-01-level/SKILL.json")))
    assert doc2["body"]["overview"] == "<overview>hi</overview>"

    put(source, "levels/stray.txt", "x")
    assert_raise Mix.Error, ~r/stray/, fn -> run(source, out) end
    File.rm!(Path.join(source, "levels/stray.txt"))

    put(source, "levels/01-level/notes.md", "x")
    run(source, out)
    refute File.exists?(Path.join(out, "qr-level-01-level/notes.md"))
    File.rm!(Path.join(source, "levels/01-level/notes.md"))

    File.rename!(Path.join(source, "meta"), Path.join(source, "meta-real"))
    File.ln_s!(Path.join(source, "meta-real"), Path.join(source, "meta"))
    assert_raise Mix.Error, ~r/symlink/, fn -> run(source, out) end
    File.rm!(Path.join(source, "meta"))
    File.rename!(Path.join(source, "meta-real"), Path.join(source, "meta"))

    # Already-wrapped sections and list docs are accepted.
    put(source, "levels/01-level/LEVEL.json", ~s|{"body": {"overview": "<overview>hi</overview>"}}|)
    put(source, "meta/etd.json", ~s|[1, 2]|)
    run(source, out)
    doc = Jason.decode!(File.read!(Path.join(out, "qr-level-01-level/SKILL.json")))
    assert doc["body"]["overview"] == "<overview>hi</overview>"

    # A pre-existing pack (even one whose manifest lists a traversal
    # path) is untouched by a later failing run, and the traversal
    # target outside <out> is never deleted.
    outside = Path.join(Path.dirname(out), "evil.json")
    File.write!(outside, "keep")
    File.mkdir_p!(out)
    File.write!(Path.join(out, "sentinel.txt"), "keep")
    File.write!(Path.join(out, "BUNDLE-MANIFEST.json"),
      Jason.encode!(%{"files" => [%{"path" => "../evil.json"}]}))

    File.rm!(Path.join(source, "meta/provenance.json"))
    assert_raise Mix.Error, ~r/meta\/provenance\.json/, fn -> run(source, out) end
    assert File.read!(Path.join(out, "sentinel.txt")) == "keep"
    assert File.read!(outside) == "keep"

    # Symlinked source dirs/files are refused instead of followed.
    put(source, "meta/provenance.json", "{}")
    File.ln_s!(Path.dirname(source), Path.join(source, "levels/01-level/concepts/loop"))
    assert_raise Mix.Error, ~r/symlink/, fn -> run(source, out) end
  end

  test "orphaned staging/backup siblings from a killed run are swept, symlinks not followed",
       %{source: source, out: out} do
    run(source, out)
    tmp = Path.dirname(out)

    for suffix <- [".tmp-deadbeef", ".bak-deadbeef"] do
      File.mkdir_p!(out <> suffix)
      File.write!(Path.join(out <> suffix, "leftover.txt"), "old")
    end

    outside = Path.join(tmp, "outside-target")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "keep.txt"), "keep")
    File.ln_s!(outside, out <> ".bak-link")
    File.write!(out <> ".keep", "keep")

    run(source, out)

    refute File.exists?(out <> ".tmp-deadbeef")
    refute File.exists?(out <> ".bak-deadbeef")
    refute File.exists?(out <> ".bak-link")
    assert File.read!(Path.join(outside, "keep.txt")) == "keep"
    assert File.read!(out <> ".keep") == "keep"
    assert File.exists?(Path.join(out, "BUNDLE-MANIFEST.json"))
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
