defmodule CosmoHost.Forge.IntegrityTest do
  @moduledoc """
  What a forge job registers, promotes and loads is what its verify stage
  passed, and a failed ledger read never reads as "nothing there".
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Ledger, Machine}
  alias CosmoHost.Forge
  alias CosmoHost.Forge.{Registry, Verifier}

  @moduletag :tmp_dir

  @name "integrity_probe"
  @graph "lc-forge-tool-" <> @name
  @file_name @name <> ".ex"

  defmodule Databend do
    @behaviour Plug

    @impl true
    def init(answer), do: answer

    @impl true
    def call(conn, answer) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      reply =
        case answer.(Jason.decode!(body)["sql"]) do
          {:error, message} -> %{"state" => "Failed", "error" => %{"message" => message}}
          rows -> %{"state" => "Succeeded", "data" => rows}
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(reply))
    end
  end

  setup %{tmp_dir: tmp} do
    previous = Application.fetch_env(:cosmo_host, Forge)
    Application.put_env(:cosmo_host, Forge, root: tmp)
    on_exit(fn -> restore(Forge, previous) end)
    File.mkdir_p!(Forge.staging_dir(@graph))
    stage("verified")
    %{verified: Verifier.candidate_ref(Forge.staging_dir(@graph))}
  end

  defp restore(key, {:ok, old}), do: Application.put_env(:cosmo_host, key, old)
  defp restore(key, :error), do: Application.delete_env(:cosmo_host, key)

  defp stage(marker), do: File.write!(staged(), module_source(marker))

  defp staged, do: Path.join(Forge.staging_dir(@graph), @file_name)

  defp module_source(marker) do
    """
    defmodule CosmoHost.ForgedIntegrityProbe do
      def __forge__, do: %{"name" => "#{@name}"}
      def run(_), do: {:ok, %{"marker" => "#{marker}"}}
    end
    """
  end

  # A ledger holding one forge job: its stage states, its passing verify
  # receipt and (optionally) its registry row. `fail` names a statement
  # fragment whose reads error.
  defp ledger(tmp, verified, states, opts \\ []) do
    job = %{
      "kind" => "tool",
      "name" => @name,
      "version" => "0.1.0",
      "verification_plan" => []
    }

    receipts = [
      receipt("fver-1", "learning.forge.verify", "pass", %{"candidate_ref" => verified}),
      receipt("fspec-1", "learning.forge.spec", "recorded", job)
    ]

    newer =
      for n <- 1..Keyword.get(opts, :newer, 0)//1,
          do: receipt("frun-#{n}", "learning.forge.run", "keep", %{})

    receipts = newer ++ receipts

    registry =
      [
        "tool",
        @name,
        "0.1.0",
        Keyword.get(opts, :registry, "shadow"),
        @graph,
        "read",
        "R0",
        Keyword.get(opts, :sha, verified),
        "",
        "2026-01-01T00:00:00Z",
        "2026-01-01T00:00:00Z"
      ]

    fail = opts[:fail]
    block = opts[:block]
    test = self()

    answer = fn sql ->
      if block && String.contains?(sql, block) do
        send(test, {:ledger_blocked, self()})

        receive do
          :release -> :ok
        end
      end

      cond do
        fail && String.contains?(sql, fail) ->
          {:error, "ledger read failed"}

        String.contains?(sql, "WHERE correlation_id = '#{@graph}'") ->
          select(receipts, sql)

        String.contains?(sql, "FROM continuum_snapshots") ->
          snapshot_rows(sql, states)

        String.contains?(sql, "FROM continuum_forge_registry") ->
          [registry]

        true ->
          []
      end
    end

    server =
      start_supervised!(
        {Bandit, plug: {Databend, answer}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    password = Path.join(tmp, "password")
    File.write!(password, "not-a-real-password\n")
    previous = Application.fetch_env(:cosmo_host, Ledger)

    Application.put_env(:cosmo_host, Ledger,
      enabled: true,
      url: "http://127.0.0.1:#{port}",
      password_path: password
    )

    on_exit(fn -> restore(Ledger, previous) end)
  end

  # The ledger's `tool =` filter and `LIMIT`, over rows already newest first.
  defp select(receipts, sql) do
    rows =
      case Regex.run(~r/AND tool = '([^']+)'/, sql) do
        [_, tool] -> Enum.filter(receipts, &(Enum.at(&1, 4) == tool))
        nil -> receipts
      end

    [_, limit] = Regex.run(~r/LIMIT (\d+)/, sql)
    Enum.take(rows, String.to_integer(limit))
  end

  defp receipt(id, tool, outcome, detail),
    do: [id, "ts", @graph, "omega-host", tool, outcome, Jason.encode!(detail)]

  defp snapshot_rows(sql, states) do
    Enum.find_value(states, [], fn {stage, state} ->
      node = Forge.stage_node(@graph, stage)

      if String.contains?(sql, "'#{node}'") do
        machine = node |> Machine.new("stage", "test") |> Map.put("state", state)
        [[state, Jason.encode!(Machine.persisted_snapshot(machine))]]
      end
    end)
  end

  @verified_states %{"propose" => "landed", "write" => "landed", "verify" => "landed"}
  @writing_states %{"propose" => "landed", "write" => "active", "verify" => "proposed"}

  test "staged bytes cannot be rewritten once verify has landed", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states)

    assert {:error, {:stage_order, "write", _}} =
             Forge.write(@graph, %{@file_name => module_source("swapped")})

    assert File.read!(staged()) == module_source("verified")
  end

  test "a candidate cannot plant files under a dot directory", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @writing_states)

    files = %{
      @file_name => module_source("verified"),
      ".git/config" => "[core]\n\tfsmonitor = /bin/false\n"
    }

    assert {:error, "candidate paths" <> _} = Forge.write(@graph, files)
    refute File.exists?(Path.join(Forge.staging_dir(@graph), ".git/config"))
  end

  test "discard cannot reset the staged bytes while they are being judged", ctx do
    dir = Forge.staging_dir(@graph)
    identity = ["-c", "user.email=forge@test.local", "-c", "user.name=forge-test"]
    stage("kept")

    for args <- [["init", "-q"], ["add", "-A"], identity ++ ["commit", "-q", "-m", "kept"]] do
      {_, 0} = System.cmd("git", ["-C", dir | args])
    end

    stage("verified")

    ledger(ctx.tmp_dir, ctx.verified, @verified_states,
      fail: "FROM continuum_efficacy",
      block: "FROM continuum_efficacy"
    )

    register = Task.async(fn -> Forge.register_answer(@graph, "approve") end)
    assert_receive {:ledger_blocked, request}, 5_000

    metric = %{"metric_name" => "tests", "metric_value" => 1, "direction" => "higher"}
    discard = Task.async(fn -> Forge.discard(@graph, metric) end)

    assert Task.yield(discard, 500) == nil
    assert File.read!(staged()) == module_source("verified")

    send(request, :release)
    assert {:error, "ledger read failed"} = Task.await(register, 15_000)
    assert {:error, {:stage_order, "write", _}} = Task.await(discard, 15_000)
    assert File.read!(staged()) == module_source("verified")
  end

  test "a candidate path with an empty segment is refused", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @writing_states)

    for path <- ["", "a//b.ex", "lib/"] do
      files = %{@file_name => module_source("verified"), path => ""}
      assert {:error, "candidate paths" <> _} = Forge.write(@graph, files)
    end
  end

  test "discard refuses a candidate that was never kept", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @writing_states)
    metric = %{"metric_name" => "tests", "metric_value" => 1, "direction" => "higher"}

    assert {:error, "no kept candidate" <> _} = Forge.discard(@graph, metric)
    assert File.read!(staged()) == module_source("verified")
  end

  test "write refuses files it cannot stage instead of raising", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @writing_states)
    source = module_source("verified")

    assert {:error, "candidate file contents" <> _} =
             Forge.write(@graph, %{@file_name => source, "data" => 1})

    assert {:error, "the candidate could not be staged" <> _} =
             Forge.write(@graph, %{@file_name => source, "lib" => "", "lib/a.ex" => ""})
  end

  test "an unreadable shadow outcome set stops promotion before the gate", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states, fail: "FROM continuum_outcomes")

    assert {:error, "ledger read failed"} = Forge.promote_answer(@graph, "approve")
  end

  test "a tool runs its own code after another file redefined its module name", ctx do
    first = Path.join(ctx.tmp_dir, "first.ex")
    second = Path.join(ctx.tmp_dir, "second.ex")
    load = fn file, marker -> Registry.load_module(file, module_source(marker), @name) end

    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      {:ok, _} = load.(first, "first")
      {:ok, _} = load.(second, "second")
      {:ok, mod} = load.(first, "first")
      assert {:ok, %{"marker" => "first"}} = mod.run(%{})
    end)
  end

  test "concurrent first loads of a tool all get its module", ctx do
    file = Path.join(ctx.tmp_dir, "concurrent.ex")

    # The pause keeps the module "being defined" while the other loads arrive.
    source =
      String.replace(module_source("concurrent"), "  def run", "  Process.sleep(100)\n  def run")

    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      results =
        1..4
        |> Enum.map(fn _ -> Task.async(fn -> Registry.load_module(file, source, @name) end) end)
        |> Task.await_many(30_000)

      assert Enum.all?(results, &match?({:ok, CosmoHost.ForgedIntegrityProbe}, &1))
    end)
  end

  test "a source declaring another tool's name is not loaded", ctx do
    file = Path.join(ctx.tmp_dir, "other.ex")

    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      assert {:error, "no module declares" <> _} =
               Registry.load_module(file, module_source("other"), "another_tool")
    end)
  end

  test "promotion reports a filesystem fault instead of raising", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states)
    File.write!(Forge.promoted_root(), "not a directory")

    assert {:error, "promotion copy failed" <> _} = Forge.promote_answer(@graph, "approve")
  end

  test "newer receipts of other tools do not hide the verify verdict", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states,
      newer: 501,
      fail: "FROM continuum_efficacy"
    )

    assert {:error, "ledger read failed"} = Forge.register_answer(@graph, "approve")
  end

  test "register refuses bytes that differ from the verified candidate", ctx do
    ledger(ctx.tmp_dir, ctx.verified, Map.put(@verified_states, "register", "proposed"))
    stage("swapped")

    assert {:error, "the staged candidate" <> _} = Forge.register(@graph)
    assert {:error, "the staged candidate" <> _} = Forge.register_answer(@graph, "approve")
  end

  test "promotion refuses bytes that differ from the registered hash", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states)
    stage("swapped")

    assert {:error, "the staged candidate" <> _} = Forge.promote_answer(@graph, "approve")
    refute File.exists?(Path.join(Forge.promoted_root(), @name))
  end

  test "a promoted tool is loaded only while its files match the registry", ctx do
    dir = Path.join(Forge.promoted_root(), @name)
    File.mkdir_p!(dir)
    File.cp!(staged(), Path.join(dir, @file_name))
    ledger(ctx.tmp_dir, ctx.verified, %{}, registry: "promoted")

    assert {:ok, %{"marker" => "verified"}} = Registry.invoke(@name, %{})

    File.write!(Path.join(dir, @file_name), module_source("swapped"))
    assert {:error, message} = Registry.invoke(@name, %{})
    assert message =~ "content_sha256"
  end

  test "a stale promote approval does not bring back a retired tool", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states, registry: "archived")

    assert {:error, {:not_in_shadow, "archived"}} = Forge.promote_answer(@graph, "approve")
    refute File.exists?(Path.join(Forge.promoted_root(), @name))
  end

  test "a retirement is proposed at the gate and leaves the artefact in place", ctx do
    states = Map.put(@verified_states, "register", "landed")
    ledger(ctx.tmp_dir, ctx.verified, states, registry: "promoted")

    assert {:gated, %{"node_id" => node}} = Forge.retire(@graph, reason: "unused for 90 days")
    assert node == Forge.stage_node(@graph, "retire")
    assert {:ok, %{"state" => "gated"}} = CosmoHost.Harness.node(node)
  end

  # Rows promoted before hashes framed lengths hold `path <> 0 <> content` over
  # the whole staged tree, and the oldest installed the module file alone.
  test "a tool promoted under the unframed hash still loads", ctx do
    notes = Path.join(Forge.staging_dir(@graph), "notes.md")
    File.write!(notes, "staged beside the module\n")
    {:ok, tree} = Verifier.read_tree(Forge.staging_dir(@graph))
    bytes = for {rel, content} <- tree, do: [rel, 0, content]
    sha = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
    dir = Path.join(Forge.promoted_root(), @name)
    File.mkdir_p!(dir)
    File.cp!(staged(), Path.join(dir, @file_name))
    ledger(ctx.tmp_dir, sha, %{}, registry: "promoted")

    assert {:ok, %{"marker" => "verified"}} = Registry.invoke(@name, %{})

    File.cp!(notes, Path.join(dir, "notes.md"))
    assert {:ok, %{"marker" => "verified"}} = Registry.invoke(@name, %{})

    File.write!(Path.join(dir, @file_name), module_source("swapped"))
    assert {:error, message} = Registry.invoke(@name, %{})
    assert message =~ "content_sha256"
  end

  test "an unframed hash does not admit another tree with the same bytes", ctx do
    File.write!(Path.join(Forge.staging_dir(@graph), "notes.md"), "staged beside the module\n")
    {:ok, tree} = Verifier.read_tree(Forge.staging_dir(@graph))
    sha = Verifier.unframed_ref(tree)
    dir = Path.join(Forge.promoted_root(), @name)
    File.mkdir_p!(dir)
    # The note folded into the module file: the old form cannot tell them apart.
    merged = module_source("verified") <> "notes.md" <> <<0>> <> "staged beside the module\n"
    assert Verifier.unframed_ref([{@file_name, merged}]) == sha
    File.write!(Path.join(dir, @file_name), merged)
    ledger(ctx.tmp_dir, sha, %{}, registry: "promoted")

    assert {:error, message} = Registry.invoke(@name, %{})
    assert message =~ "content_sha256"
  end

  test "an unreadable verify history does not reset the attempt cap", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @writing_states, fail: "tool = 'learning.forge.verify'")

    assert {:error, "ledger read failed"} = Forge.verify(@graph)
  end

  test "an unreadable efficacy record stops registration before the gate", ctx do
    ledger(ctx.tmp_dir, ctx.verified, @verified_states, fail: "FROM continuum_efficacy")

    assert {:error, "ledger read failed"} = Forge.register_answer(@graph, "approve")
  end
end
