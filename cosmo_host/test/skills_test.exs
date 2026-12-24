defmodule CosmoHost.SkillsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Skills

  # Skills are carried as data (keep-list D1–D6): the manifest must
  # exist, every pack must be present, and a load must return bytes
  # whose sha256 matches the manifest — the load proof in test form.
  # The live receipt re-runs the same check over HTTP.

  test "the carry manifest loads with all six packs" do
    assert {:ok, counts} = Skills.counts()

    for pack <- ["core", "redteam", "prime-agent", "prompts", "commands", "roster"] do
      assert Map.has_key?(counts, pack), "pack #{pack} missing from the carry"
    end
  end

  test "a carried file loads and its bytes hash to the manifest value" do
    assert {:ok, %{"entry" => entry, "content" => content}} = Skills.read("core-directives")
    assert Skills.sha256(content) == entry["sha256"]
    assert byte_size(content) == entry["bytes"]
  end

  test "an unknown name is refused, and the router skill is carried" do
    assert {:error, _} = Skills.read("no-such-skill")
    assert {:ok, _} = Skills.read("core/prime")
  end

  test "a converted skill serves as SKILL.json with XML-tagged body sections" do
    assert {:ok, %{"entry" => entry, "content" => content}} = Skills.read("core/rust")
    assert entry["path"] == "core/rust/SKILL.json"
    assert {:ok, doc} = Jason.decode(content)
    assert doc["schema_version"] == "1.0.0"
    assert doc["name"] == "rust"
    assert doc["id"] == "core/rust"
    assert is_map(doc["body"]) and map_size(doc["body"]) > 0

    for {section, text} <- doc["body"] do
      assert String.starts_with?(text, "<" <> section <> ">")
      assert String.ends_with?(text, "</" <> section <> ">")
    end
  end

  # Every carried skill, not only core/rust: section keys are XML
  # tag names (digit-leading keys such as "1-acknowledge-immediately"
  # are invalid XML Names), each section must be wrapped in its tag,
  # each referenced_files path must resolve relative to the skill's
  # directory to an existing file, and command definitions must use
  # the real omega-prime server and /omega-<name> command forms.
  test "every carried skill has valid XML section tags and resolvable referenced_files" do
    assert {:ok, entries} = Skills.list()
    assert entries != [], "manifest must not be empty"

    for entry <- entries do
      skill_dir =
        Skills.root()
        |> Path.join(entry["path"])
        |> Path.dirname()

      doc =
        Skills.root()
        |> Path.join(entry["path"])
        |> File.read!()
        |> Jason.decode!()

      assert is_map(doc["body"]) and map_size(doc["body"]) > 0,
             "#{entry["id"]} has no body sections"

      for {section, text} <- doc["body"] do
        assert Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9._-]*\z/, section),
               "#{entry["id"]} section #{inspect(section)} is not a valid XML tag name"

        assert String.starts_with?(text, "<" <> section <> ">"),
               "#{entry["id"]} section #{section} does not start with <#{section}>"

        assert String.ends_with?(text, "</" <> section <> ">"),
               "#{entry["id"]} section #{section} does not end with </#{section}>"
      end

      assert is_list(doc["referenced_files"]),
             "#{entry["id"]} referenced_files must be a list"

      for ref <- doc["referenced_files"] do
        assert %{"path" => path} = ref
        assert is_binary(path)

        assert Path.type(path) == :relative and
                 contained_regular?(skill_dir, Path.join(skill_dir, path)),
               "#{entry["id"]} referenced_files entry #{inspect(path)} must resolve to a regular file inside its skill directory"
      end

      # Bodies also link auxiliary files (e.g. trackplan-dispatch's
      # prompt-template.md, redteam's ../GRAMMAR.md) that may not be
      # declared in referenced_files; those links must resolve too.
      body_text = doc["body"] |> Map.values() |> Enum.join("\n")

      for link <- body_link_targets(body_text) do
        expanded = Path.expand(link, skill_dir)

        assert String.starts_with?(expanded, Path.expand(Skills.root()) <> "/"),
               "#{entry["id"]} body link #{inspect(link)} escapes the skills tree"

        assert contained_regular?(Skills.root(), Path.join(skill_dir, link)),
               "#{entry["id"]} body link #{inspect(link)} must resolve to a regular file inside the skills tree"
      end

      if entry["pack"] == "commands" do
        body_text = doc["body"] |> Map.values() |> Enum.join("\n")
        stripped = Regex.replace(~r/<!--.*?-->/s, body_text, "")

        pattern =
          ~r/Call\s+the\s+`?omega_command`?\s+tool\s+of\s+the\s+`?omega-prime`?\s+MCP\s+server\s+with\s+`?command`?\s+set\s+to\s+`?#{Regex.escape("/omega-" <> entry["name"])}`?(?![A-Za-z0-9_-])/

        # Negation-aware, mirroring skills.build: a match governed by
        # a negation since the last strong boundary (. ! ? paragraph
        # "but") does not count, so a negated-only body fails here too.
        assert positive_command_call?(stripped, pattern),
               "#{entry["id"]} body must contain the exact `omega_command` call to `/omega-#{entry["name"]}` on the `omega-prime` MCP server"
      end
    end

    ids = Enum.map(entries, & &1["id"])
    assert length(ids) == length(Enum.uniq(ids)), "skill ids must be unique after de-prefixing"
    assert {:ok, manifest} = Skills.manifest()
    assert manifest["count"] == length(entries), "manifest count must match its entries"
    assert manifest["carry_version"] == "2.0.0"
  end

  test "legacy omega-prefixed ids, prompt assembly, and roster seat resolve" do
    assert {:ok, %{"entry" => %{"id" => "commands/audit"}}} = Skills.read("commands/omega-audit")
    assert {:ok, %{"entry" => %{"id" => "core/prime"}}} = Skills.read("core/omega-prime")
    assert {:ok, %{"entry" => %{"id" => "prompts/bot-00-prime"}}} = Skills.read("prompts/bot-00-omega-prime")
    # Twins de-prefixing collided: bare and legacy omega- forms are
    # the same canonical name, so both resolve to the core entry —
    # never the commands stub. Stubs need an explicit pack-scoped id.
    for twin <- ~w(desk-bootstrap desk-doctor desk-gateway lead-pack security-secrets-handling security-supply-chain verification-receipts) do
      assert {:ok, %{"entry" => %{"id" => "core/" <> ^twin}}} = Skills.read(twin)
      assert {:ok, %{"entry" => %{"id" => "core/" <> ^twin}}} = Skills.read("omega-" <> twin)
      assert {:ok, %{"entry" => %{"id" => "commands/" <> ^twin}}} = Skills.read("commands/" <> twin)
    end
    assert {:error, _} = Skills.read("omega-prime")
    assert {:error, _} = Skills.read("prime")
    # Commands-only legacy bare names never reach the commands stub;
    # pack-scoped ids and extra-segment ids do not alias.
    assert {:error, _} = Skills.read("omega-audit")
    assert {:error, _} = Skills.read("omega-retain")
    assert {:error, _} = Skills.read("core/omega-audit/extra")
    assert {:error, _} = Skills.read("omega-foo/audit")
    assert Skills.canonical_id("omega-foo/bar") == "omega-foo/bar"
    assert Skills.canonical_id("commands/omega-audit") == "commands/audit"
    # A nonexistent pack-scoped id is simply not found, never
    # "ambiguous" based on unrelated bare-name twins; the bare
    # ambiguous names still report ambiguity.
    assert {:error, msg} = Skills.read("no-such-pack/verification-receipts")
    assert msg =~ "no carried skill/prompt file named"
    refute msg =~ "ambiguous"
    assert {:error, msg} = Skills.read("prime")
    assert msg =~ "ambiguous"
    assert {:ok, xml} = Skills.assembled_prompt()
    assert String.starts_with?(xml, "<soul>\n")
    assert xml =~ "</soul>"
    assert xml =~ "<core_directives" and xml =~ "<agent id="
    refute String.starts_with?(xml, "<content>")
    refute xml |> String.trim_trailing() |> String.ends_with?("</content>")
    assert {:ok, roster} = Skills.roster()
    assert roster["metadata"]["seat"] == "bot-00-omega-prime"
    assert roster["metadata"]["short"] == "omega_prime"
    assert "omega_command" in roster["tools"]
    # Independent oracle: roster/0 derives metadata.tool_count from
    # its own extracted tools, so comparing length(tools) to it is
    # tautological. Pin against the tool_count carried in the raw
    # SKILL.json metadata plus the first/last tool names instead.
    raw_roster =
      Skills.root() |> Path.join("roster/prime/SKILL.json") |> File.read!() |> Jason.decode!()

    assert raw_roster["metadata"]["tool_count"] == 171
    assert length(roster["tools"]) == raw_roster["metadata"]["tool_count"]
    assert hd(roster["tools"]) == "read_file"
    assert List.last(roster["tools"]) == "tempest_hat_dispatch"
  end

  test "skills.build refuses partial, malformed, absolute and escaping referenced_files" do
    tmp = Path.join(System.tmp_dir!(), "omega-host-skills-build-#{:erlang.unique_integer([:positive])}")
    skill_dir = Path.join(tmp, "priv/skills/core/widget")
    File.mkdir_p!(skill_dir)

    write_skill = fn refs ->
      doc = %{"name" => "widget", "id" => "core/widget", "pack" => "core",
              "body" => %{"content" => "<content>x</content>"}, "referenced_files" => refs}
      File.write!(Path.join(skill_dir, "SKILL.json"), Jason.encode!(doc))
    end

    File.write!(Path.join(tmp, "priv/skills/manifest.json"),
      Jason.encode!(%{"count" => 111, "entries" => []}) |> then(fn _ -> Jason.encode!(%{"count" => 111, "entries" => List.duplicate(%{}, 111)}) end))

    try do
      File.cd!(tmp, fn ->
        write_skill.([])
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
        manifest_before = File.read!(Path.join(tmp, "priv/skills/manifest.json"))
        assert_raise RuntimeError, ~r/malformed/, fn -> write_skill.(["plain"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert_raise RuntimeError, ~r/relative path/, fn -> write_skill.(["/etc/passwd"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert_raise RuntimeError, ~r/relative path/, fn -> write_skill.(["../../outside"]); Mix.Tasks.Skills.Build.run(["--force"]) end
        assert File.read!(Path.join(tmp, "priv/skills/manifest.json")) == manifest_before
        File.rm!(Path.join(tmp, "priv/skills/manifest.json"))
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
        refute File.exists?(Path.join(tmp, "priv/skills/manifest.json"))
        File.write!(Path.join(tmp, "priv/skills/manifest.json"), "not json")
        assert_raise RuntimeError, ~r/refusing to rewrite/, fn -> Mix.Tasks.Skills.Build.run([]) end
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "skills.build refuses commands bodies without the exact call and symlink-escaping referenced_files" do
    tmp = Path.join(System.tmp_dir!(), "omega-host-skills-build-#{:erlang.unique_integer([:positive])}")

    try do
      core_dir = Path.join(tmp, "priv/skills/core/widget")
      cmd_dir = Path.join(tmp, "priv/skills/commands/audit")
      File.mkdir_p!(core_dir)
      File.mkdir_p!(cmd_dir)
      File.write!(Path.join(tmp, "outside.txt"), "secret")
      File.write!(Path.join(tmp, "secret.txt"), "secret")
      File.mkdir_p!(Path.join(tmp, "outside-dir"))
      File.write!(Path.join(tmp, "outside-dir/secret.txt"), "secret")
      File.write!(Path.join(core_dir, "secret.txt"), "decoy")
      File.ln_s!(Path.join(tmp, "outside.txt"), Path.join(core_dir, "escape.txt"))
      File.ln_s!(Path.join(tmp, "outside-dir"), Path.join(core_dir, "escape-dir"))
      File.ln_s!("escape-dir/../secret.txt", Path.join(core_dir, "sneaky.txt"))
      File.write!(Path.join(core_dir, "real.txt"), "ok")
      File.ln_s!("real.txt", Path.join(core_dir, "alias.txt"))

      write_core = fn refs ->
        doc = %{
          "name" => "widget",
          "id" => "core/widget",
          "pack" => "core",
          "body" => %{"content" => "<content>x</content>"},
          "referenced_files" => refs
        }

        File.write!(Path.join(core_dir, "SKILL.json"), Jason.encode!(doc))
      end

      write_cmd = fn body ->
        doc = %{
          "name" => "audit",
          "id" => "commands/audit",
          "pack" => "commands",
          "body" => %{"content" => body},
          "referenced_files" => []
        }

        File.write!(Path.join(cmd_dir, "SKILL.json"), Jason.encode!(doc))
      end

      valid =
        "<content>Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`, followed by a space and the user's arguments.</content>"

      bad_bodies = [
        "<content><!-- Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit` --></content>",
        "<content>Do not call the `omega_command` tool on the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>",
        "<content>Never Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>",
        "<content>Never\nCall the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>",
        "<content>Do not run anything; never Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>",
        "<content>Never do this: never Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>",
        "<content>Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit-foo`.</content>",
        "<content>Call `/omega-audit` on the `omega-prime` MCP server.</content>"
      ]

      File.cd!(tmp, fn ->
        write_cmd.(valid)
        write_core.([%{"path" => "escape.txt"}])

        assert_raise RuntimeError, ~r/relative path/, fn ->
          Mix.Tasks.Skills.Build.run(["--force"])
        end

        write_core.([%{"path" => "escape-dir/secret.txt"}])

        assert_raise RuntimeError, ~r/relative path/, fn ->
          Mix.Tasks.Skills.Build.run(["--force"])
        end

        write_core.([%{"path" => "escape-dir/../secret.txt"}])

        assert_raise RuntimeError, ~r/relative path/, fn ->
          Mix.Tasks.Skills.Build.run(["--force"])
        end

        write_core.([%{"path" => "sneaky.txt"}])

        assert_raise RuntimeError, ~r/relative path/, fn ->
          Mix.Tasks.Skills.Build.run(["--force"])
        end

        write_core.([%{"path" => "alias.txt"}])
        Mix.Tasks.Skills.Build.run(["--force"])
        assert File.exists?(Path.join(tmp, "priv/skills/manifest.json"))
        write_core.([])

        for body <- bad_bodies do
          write_cmd.(body)

          assert_raise RuntimeError, ~r/does not call/, fn ->
            Mix.Tasks.Skills.Build.run(["--force"])
          end
        end

        write_cmd.(
          "<content>Never Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.\nCall the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>"
        )

        Mix.Tasks.Skills.Build.run(["--force"])
        write_cmd.(
          "<content>Never Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`; Call the `omega_command` tool of the `omega-prime` MCP server with `command` set to `/omega-audit`.</content>"
        )

        Mix.Tasks.Skills.Build.run(["--force"])
        write_cmd.(valid)
        Mix.Tasks.Skills.Build.run(["--force"])
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "skills.build refuses a missing or empty skills root instead of writing count:0" do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "omega-host-skills-build-#{:erlang.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp)

    try do
      File.cd!(tmp, fn ->
        assert_raise RuntimeError, ~r/skills root not found/, fn ->
          Mix.Tasks.Skills.Build.run([])
        end

        File.mkdir_p!(Path.join(tmp, "priv/skills"))

        assert_raise RuntimeError, ~r/no SKILL\.json files/, fn ->
          Mix.Tasks.Skills.Build.run([])
        end

        refute File.exists?(Path.join(tmp, "priv/skills/manifest.json"))
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "manifest entries agree with each SKILL.json's declared id, pack and name" do
    assert {:ok, entries} = Skills.list()

    for entry <- entries do
      assert [pack, name, "SKILL.json"] = Path.split(entry["path"])
      assert entry["pack"] == pack
      assert entry["name"] == name
      assert entry["id"] == pack <> "/" <> name

      doc =
        Skills.root()
        |> Path.join(entry["path"])
        |> File.read!()
        |> Jason.decode!()

      assert doc["id"] == entry["id"]
      assert doc["pack"] == entry["pack"]
      assert doc["name"] == entry["name"]
    end
  end

  test "twin skill invocations key telemetry by pack-scoped id, non-twins by name" do
    id = "lc-skills-twin-#{:os.system_time(:millisecond)}"

    assert {:ok, _ep} =
             CosmoHost.Learning.open_episode(%{
               "episode_id" => id,
               "task_class" => "other",
               "surface" => "test",
               "principal" => "test"
             })

    assert {:ok, %{"entry" => %{"id" => "core/verification-receipts"}}} =
             Skills.read("core/verification-receipts", id)

    assert {:ok, %{"entry" => %{"id" => "commands/verification-receipts"}}} =
             Skills.read("commands/verification-receipts", id)

    assert {:ok, %{"entry" => %{"id" => "commands/commands"}}} =
             Skills.read("commands/commands", id)

    assert {:ok, %{"entry" => %{"id" => "core/rust"}}} = Skills.read("core/rust", id)
    assert {:ok, result} = CosmoHost.Learning.close_episode(id)
    tools = Enum.map(result["episode"]["invocations"], & &1["tool"])

    assert "skill:core/verification-receipts" in tools
    assert "skill:commands/verification-receipts" in tools
    assert "skill:commands/commands" in tools
    assert "skill:rust" in tools
    refute "skill:verification-receipts" in tools
  end

  test "skills.build refuses a symlinked SKILL.json escaping the skills root" do
    tmp = Path.join(System.tmp_dir!(), "omega-host-skills-build-#{:erlang.unique_integer([:positive])}")
    skill_dir = Path.join(tmp, "priv/skills/core/widget")
    outside_dir = Path.join(tmp, "outside")

    try do
      File.mkdir_p!(skill_dir)
      File.mkdir_p!(outside_dir)

      doc = %{
        "name" => "widget",
        "id" => "core/widget",
        "pack" => "core",
        "body" => %{"content" => "<content>x</content>"},
        "referenced_files" => []
      }

      File.write!(Path.join(outside_dir, "SKILL.json"), Jason.encode!(doc))
      File.ln_s!(Path.join(outside_dir, "SKILL.json"), Path.join(skill_dir, "SKILL.json"))

      File.cd!(tmp, fn ->
        assert_raise RuntimeError, ~r/escapes the skills root/, fn ->
          Mix.Tasks.Skills.Build.run(["--force"])
        end
      end)
    after
      File.rm_rf!(tmp)
    end
  end

  test "quantum-rainforest skills serve read-only and are not recorded as invocations" do
    # Bot-gated on the host-configured seat principal only: a
    # caller-claimed "bot-00-prime" argument never admits, and a
    # nil correlation never crashes (F-1/F-2).
    boot_seat = Application.get_env(:cosmo_host, :seat_bot_id)

    on_exit(fn ->
      if is_nil(boot_seat),
        do: Application.delete_env(:cosmo_host, :seat_bot_id),
        else: Application.put_env(:cosmo_host, :seat_bot_id, boot_seat)
    end)

    Application.delete_env(:cosmo_host, :seat_bot_id)
    assert {:error, gated} = Skills.read("quantum-rainforest/qr-foundations")

    assert gated ==
             "no carried skill/prompt file named \"quantum-rainforest/qr-foundations\""

    refute gated =~ "gated"
    refute gated =~ "bot-00-prime"
    # Gated entries are hidden from every public view (F-22), and a
    # bare gated-only name reads exactly like not-found (F-17).
    assert {:error, bare_gated} = Skills.read("qr-foundations")
    assert bare_gated == "no carried skill/prompt file named \"qr-foundations\""
    refute bare_gated =~ "ambiguous"
    assert {:ok, visible} = Skills.list()
    refute Enum.any?(visible, &(&1["pack"] == "quantum-rainforest"))
    assert {:error, _} = Skills.read("quantum-rainforest/qr-foundations", "corr")
    assert {:error, _} = Skills.read("quantum-rainforest/qr-foundations", "", "bot-00-prime")
    assert {:error, _} = Skills.read("quantum-rainforest/qr-foundations", nil, "bot-00-prime")
    assert {:ok, _} = Skills.read("core/rust", nil, "bot-00-prime")

    Application.put_env(:cosmo_host, :seat_bot_id, " bot-00-prime ")
    assert {:ok, _} = Skills.read("quantum-rainforest/qr-foundations")

    # Case-insensitive seat normalization (F-10). Public manifest/list/
    # counts are the unfiltered integrity view; a gated read is
    # indistinguishable from not-found even with a caller-supplied bot.
    Application.put_env(:cosmo_host, :seat_bot_id, "Bot-00-Prime")
    assert {:ok, _} = Skills.read("quantum-rainforest/qr-foundations")
    Application.delete_env(:cosmo_host, :seat_bot_id)
    assert {:ok, manifest} = Skills.manifest()
    refute Enum.any?(manifest["entries"], &(&1["pack"] == "quantum-rainforest"))
    assert manifest["count"] == length(manifest["entries"])
    assert manifest["filtered"] == true
    assert manifest["visible_count"] == length(manifest["entries"])
    assert {:error, distinct} = Skills.read("quantum-rainforest/qr-foundations", "", "bot-00-prime")
    assert distinct == gated
    assert {:ok, counts} = Skills.counts()
    refute Map.has_key?(counts, "quantum-rainforest")
    # Gated boot: SOUL's unavailable-module direction is not served (F-18).
    assert {:ok, prompt} = Skills.assembled_prompt()
    refute prompt =~ "The 21 foundation modules"
    assert prompt =~ "not served in this configuration"

    Application.put_env(:cosmo_host, :seat_bot_id, "bot-00-prime")

    for id <- [
          "quantum-rainforest/qr-level-01-seeds-quantum-genesis",
          "qr-level-01-seeds-quantum-genesis",
          "quantum-rainforest/qr-foundations"
        ] do
      assert {:ok, %{"entry" => entry, "content" => content}} =
               Skills.read(id, "", "bot-00-prime")

      assert entry["pack"] == "quantum-rainforest"
      assert Skills.sha256(content) == entry["sha256"]
    end

    id = "lc-skills-qr-#{:os.system_time(:millisecond)}"

    assert {:ok, _ep} =
             CosmoHost.Learning.open_episode(%{
               "episode_id" => id,
               "task_class" => "other",
               "surface" => "test",
               "principal" => "test"
             })

    assert {:ok, _} = Skills.read("quantum-rainforest/qr-foundations", id, "bot-00-prime")
    assert {:ok, result} = CosmoHost.Learning.close_episode(id)
    tools = Enum.map(result["episode"]["invocations"], & &1["tool"])
    refute Enum.any?(tools, &String.starts_with?(&1, "skill:qr-"))
    refute Enum.any?(tools, &String.starts_with?(&1, "skill:quantum-rainforest/"))
  end

  # Containment on resolved paths, mirroring skills.build: lexical
  # Path.expand/2 plus File.regular?/1 follows symlinks, so a link
  # inside the skill directory pointing outside (directly, through
  # a symlinked component followed by "..", or via a relative target
  # containing "..") would pass an "inside" assertion. Resolve
  # component by component instead, popping ".." off the resolved
  # prefix only.
  defp contained_regular?(base_dir, candidate) do
    with {:ok, real_base} <- canonical_path(base_dir),
         {:ok, real_file} <- canonical_path(candidate),
         true <- File.regular?(real_file) do
      real_file == real_base or String.starts_with?(real_file, real_base <> "/")
    else
      _ -> false
    end
  end

  defp canonical_path(path, depth \\ 0) do
    absolute =
      if Path.type(path) == :absolute, do: path, else: Path.join(File.cwd!(), path)

    canonical_parts(Path.split(absolute), "/", depth)
  end

  defp canonical_parts(_parts, _acc, depth) when depth > 40, do: {:error, :eloop}
  defp canonical_parts([], acc, _depth), do: {:ok, acc}
  defp canonical_parts(["/" | rest], _acc, depth), do: canonical_parts(rest, "/", depth)
  defp canonical_parts(["." | rest], acc, depth), do: canonical_parts(rest, acc, depth)

  defp canonical_parts([".." | rest], acc, depth),
    do: canonical_parts(rest, Path.dirname(acc), depth)

  defp canonical_parts([part | rest], acc, depth) do
    candidate = Path.join(acc, part)

    case File.lstat(candidate) do
      {:ok, %{type: :symlink}} ->
        case File.read_link(candidate) do
          {:ok, target} ->
            if Path.type(target) == :absolute do
              canonical_parts(Path.split(target) ++ rest, "/", depth + 1)
            else
              canonical_parts(Path.split(target) ++ rest, acc, depth + 1)
            end

          {:error, reason} ->
            {:error, reason}
        end

      {:ok, _stat} ->
        canonical_parts(rest, candidate, depth)

      {:error, :enoent} ->
        {:ok, canonical_lexical([part | rest], candidate)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp canonical_lexical([], acc), do: acc
  defp canonical_lexical([".." | rest], acc), do: canonical_lexical(rest, Path.dirname(acc))
  defp canonical_lexical(["." | rest], acc), do: canonical_lexical(rest, acc)
  defp canonical_lexical(["" | rest], acc), do: canonical_lexical(rest, acc)
  defp canonical_lexical(["/" | rest], _acc), do: canonical_lexical(rest, "/")
  defp canonical_lexical([part | rest], acc), do: canonical_lexical(rest, Path.join(acc, part))

  test "carried-tree containment refuses a symlink escape masked by .. and a decoy" do
    tmp = Path.join(System.tmp_dir!(), "omega-host-skills-tree-#{:erlang.unique_integer([:positive])}")
    skill_dir = Path.join(tmp, "priv/skills/core/widget")
    outside_dir = Path.join(tmp, "outside-dir")

    try do
      File.mkdir_p!(skill_dir)
      File.mkdir_p!(outside_dir)
      File.write!(Path.join(tmp, "secret.txt"), "secret")
      File.write!(Path.join(outside_dir, "secret.txt"), "secret")
      File.write!(Path.join(skill_dir, "secret.txt"), "decoy")
      File.write!(Path.join(skill_dir, "real.txt"), "ok")
      File.ln_s!(outside_dir, Path.join(skill_dir, "escape-dir"))
      File.ln_s!(Path.join(outside_dir, "secret.txt"), Path.join(skill_dir, "escape.txt"))
      File.ln_s!("escape-dir/../secret.txt", Path.join(skill_dir, "sneaky.txt"))

      refute contained_regular?(skill_dir, Path.join(skill_dir, "escape.txt"))
      refute contained_regular?(skill_dir, Path.join(skill_dir, "escape-dir/secret.txt"))
      refute contained_regular?(skill_dir, Path.join(skill_dir, "escape-dir/../secret.txt"))
      refute contained_regular?(skill_dir, Path.join(skill_dir, "sneaky.txt"))
      assert contained_regular?(skill_dir, Path.join(skill_dir, "real.txt"))
    after
      File.rm_rf!(tmp)
    end
  end

  # Mirrors skills.build positive_command_call?/2: only strong
  # boundaries (. ! ? paragraph "but") end negation scope.
  defp positive_command_call?(text, pattern) do
    Enum.any?(Regex.scan(pattern, text, return: :index), fn [{start, _len} | _] ->
      sentence =
        text
        |> binary_part(0, start)
        |> String.split(~r/[.!?]|\bbut\b|\n\s*\n/i)
        |> List.last()

      not Regex.match?(~r/(?:\bnot\b|\bnever\b|n't)/i, sentence || "")
    end)
  end

  # Mirrors skills.build body_link_targets/1: normalize (backslash,
  # repeated percent-decoding, query/fragment strip) before checks.
  defp body_link_targets(text) do
    markdown =
      Regex.scan(~r/\]\(([^)\s]+)\)/, text) |> Enum.map(fn [_, t] -> t end)

    backticked =
      Regex.scan(~r/`([^`\s]+)`/, text)
      |> Enum.map(fn [_, t] -> t end)
      |> Enum.filter(&(decoded_link(&1) |> String.starts_with?("../")))

    (markdown ++ backticked)
    |> Enum.map(&normalize_link_target/1)
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_link_target(target) do
    path = decoded_link(target)

    cond do
      path == "" or String.contains?(path, "://") or String.starts_with?(path, "/") ->
        nil

      String.ends_with?(path, ".md") or String.ends_with?(path, ".json") ->
        path

      true ->
        nil
    end
  end

  defp decoded_link(target) do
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
end
