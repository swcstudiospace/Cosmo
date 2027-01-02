defmodule CosmoHost.DataPlaneTest do
  use ExUnit.Case, async: false

  alias CosmoHost.DataPlane.{Schema, SpanIndex, Taxonomy, WriteGate}

  describe "schema (COSMO-300)" do
    test "DDL is additive only: creates the span index, extends registry and anchors" do
      ddl = Schema.ddl()
      joined = Enum.join(ddl, "\n")

      assert joined =~ "CREATE TABLE IF NOT EXISTS continuum_telemetry_span_index"

      assert joined =~
               "ALTER TABLE continuum_data_products ADD COLUMN IF NOT EXISTS schema_version"

      assert joined =~ "ALTER TABLE continuum_data_products ADD COLUMN IF NOT EXISTS read_path"
      assert joined =~ "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS prev_root"
      assert joined =~ "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS devnet_tx_ref"
      assert joined =~ "ALTER TABLE continuum_anchors ADD COLUMN IF NOT EXISTS network"

      refute joined =~ "DROP"
      refute joined =~ "DELETE"
      refute Regex.match?(~r/ALTER TABLE \w+ (DROP|ALTER COLUMN)/, joined)

      assert Schema.tables() == ["continuum_telemetry_span_index"]

      assert Schema.extensions() == %{
               "continuum_data_products" => ["schema_version", "read_path"],
               "continuum_anchors" => ["prev_root", "devnet_tx_ref", "network"]
             }
    end
  end

  describe "taxonomy (COSMO-301)" do
    test "version 1 with the six families" do
      assert Taxonomy.version() == "1"

      assert Taxonomy.family_names() == [
               :actor_events,
               :checkpoints,
               :events,
               :mesh_registrations,
               :telemetry,
               :transitions
             ]
    end

    test "every family subject lives under a branch its stream already captures" do
      for {_name, fam} <- Taxonomy.families() do
        case fam.stream do
          "CONTINUUM_MACHINES" -> assert String.starts_with?(fam.subject_pattern, "continuum.")
          "KANBANOS_BRIDGE" -> assert String.starts_with?(fam.subject_pattern, "kb.")
        end

        assert fam.retention =~ "never shortened"
      end
    end

    test "subjects build from segments and refuse forging segments" do
      assert {:ok, "continuum.v1.transitions.g1.node-1"} =
               Taxonomy.subject(:transitions, ["g1", "node-1"])

      assert {:ok, "continuum.v1.mesh.capacity-baseline"} =
               Taxonomy.subject(:mesh_registrations, ["capacity-baseline"])

      assert {:ok, "kb.v1.events.dsp-123"} = Taxonomy.subject(:events, ["dsp-123"])

      assert {:error, {:invalid_segment, _}} = Taxonomy.subject(:transitions, ["g.1", "n1"])
      assert {:error, {:invalid_segment, _}} = Taxonomy.subject(:telemetry, ["a b"])
      assert {:error, {:segment_count, 2, 1}} = Taxonomy.subject(:transitions, ["only"])
      assert {:error, {:unknown_family, :nope}} = Taxonomy.subject(:nope, [])
    end

    test "idempotency keys are the registered sha256 keys both sides use" do
      sha = fn s -> :crypto.hash(:sha256, s) |> Base.encode16(case: :lower) end

      assert Taxonomy.idempotency_key(:transitions, ["g1", "node-1", 7, "landed"]) ==
               sha.("v1|transitions|g1|node-1|7|landed")

      assert Taxonomy.idempotency_key(:telemetry, ["tele-123"]) == sha.("v1|telemetry|tele-123")

      assert Taxonomy.idempotency_key(:mesh_registrations, ["capacity-baseline"]) ==
               sha.("v1|mesh|capacity-baseline")

      assert Taxonomy.idempotency_key(:events, ["dsp-123"]) == sha.("v1|events|dsp-123")
    end

    test "apply_once runs the effect exactly once per key" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      bump = fn -> Agent.update(counter, &(&1 + 1)) end
      seen = MapSet.new()

      assert {:applied, seen} = Taxonomy.apply_once(seen, "k1", bump)
      assert {:duplicate, seen} = Taxonomy.apply_once(seen, "k1", bump)
      assert {:applied, _seen} = Taxonomy.apply_once(seen, "k2", bump)
      assert Agent.get(counter, & &1) == 2
    end

    test "the shipped JSON artefact matches the module" do
      path = Path.join([:code.priv_dir(:cosmo_host), "data_plane", "subject_taxonomy.json"])
      json = path |> File.read!() |> Jason.decode!()

      assert json["version"] == Taxonomy.version()

      assert MapSet.new(Map.keys(json["families"])) ==
               MapSet.new(Enum.map(Taxonomy.family_names(), &Atom.to_string/1))

      for {name, fam} <- Taxonomy.families() do
        jf = json["families"][Atom.to_string(name)]
        assert jf["subject_pattern"] == fam.subject_pattern
        assert jf["stream"] == fam.stream
        assert jf["retention"] == fam.retention
        assert jf["idempotency_key"] == fam.idempotency_key
      end
    end
  end

  describe "span index" do
    test "row joins to the receipt and the bridge span on the same ids" do
      row = SpanIndex.row("tele-123-abc", "lead_doctor", :ok, "elapsed_ms=42", "corr-1")
      ids = SpanIndex.ids("tele-123-abc")

      assert row["invocation_id"] == "tele-123-abc"
      assert row["receipt_id"] == "tele-123-abc"
      assert row["trace_id"] == ids.trace_id
      assert row["span_id"] == ids.span_id
      assert row["duration_ms"] == 42
      assert row["span_shape_version"] == CosmoHost.Telemetry.OtelBridge.span_shape_version()
      refute Map.has_key?(row, "detail")

      # The join guarantee, checked against the bridge itself (F-7):
      # the ids in the row are the ids in the bridge's OTLP payload.
      payload =
        CosmoHost.Telemetry.OtelBridge.build_payload(
          "tele-123-abc",
          "lead_doctor",
          :ok,
          "elapsed_ms=42",
          "corr-1"
        )

      [span] =
        payload["resourceSpans"]
        |> hd()
        |> Map.get("scopeSpans")
        |> hd()
        |> Map.get("spans")

      assert row["trace_id"] == span["traceId"]
      assert row["span_id"] == span["spanId"]

      # started_at is the invocation start (end - duration), not the
      # indexing instant (F-3).
      assert row["started_at"] < row["recorded_at"]
    end
  end

  describe "write gate (COSMO-302)" do
    setup do
      name = :"write_gate_#{System.unique_integer([:positive])}"
      {:ok, pid} = WriteGate.start_link(name: name, max_queue: 2)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
      %{gate: name}
    end

    test "evidence runs immediately while the queue is full and busy", %{gate: gate} do
      test_pid = self()

      # Worker busy on a slow telemetry write; queue filled behind it.
      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            Process.sleep(400)
            :ok
          end,
          gate
        )

      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            send(test_pid, :queued_ran)
            :ok
          end,
          gate
        )

      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            send(test_pid, :queued_ran)
            :ok
          end,
          gate
        )

      started = System.monotonic_time(:millisecond)

      assert :ok =
               WriteGate.run_evidence(
                 fn ->
                   send(test_pid, :evidence_ran)
                   :ok
                 end,
                 gate
               )

      assert_received :evidence_ran
      latency = System.monotonic_time(:millisecond) - started

      # The evidence write did not wait for the 400 ms queued write.
      assert latency < 200

      assert :ok = WriteGate.drain(gate)
      stats = WriteGate.stats(gate)
      assert stats.evidence.submitted == 1
      assert stats.evidence.applied == 1
      assert stats.evidence.shed == 0
      assert stats.telemetry.applied == 3
    end

    test "queued writes pause while an evidence append is in flight", %{gate: gate} do
      test_pid = self()

      evidence =
        Task.async(fn ->
          WriteGate.run_evidence(
            fn ->
              send(test_pid, :evidence_started)
              Process.sleep(300)
              :ok
            end,
            gate
          )
        end)

      assert_receive :evidence_started, 1_000
      # Give the gate a beat to register the in-flight evidence.
      Process.sleep(50)

      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            send(test_pid, :telemetry_ran)
            :ok
          end,
          gate
        )

      :ok =
        WriteGate.submit(
          :checkpoint,
          fn ->
            send(test_pid, :checkpoint_ran)
            :ok
          end,
          gate
        )

      # Neither queued write starts while the evidence append runs.
      refute_receive :telemetry_ran, 150
      refute_receive :checkpoint_ran, 10

      assert :ok = Task.await(evidence)
      assert :ok = WriteGate.drain(gate)
      assert_received :checkpoint_ran
      assert_received :telemetry_ran
    end

    test "a raising evidence write still releases the pause (F-1)", %{gate: gate} do
      assert_raise RuntimeError, "boom", fn ->
        WriteGate.run_evidence(fn -> raise "boom" end, gate)
      end

      # The gate is not wedged in the paused state: a queued write
      # still runs, and the failed evidence append is counted.
      test_pid = self()

      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            send(test_pid, :after_raise_ran)
            :ok
          end,
          gate
        )

      assert_receive :after_raise_ran, 1_000

      stats = WriteGate.stats(gate)
      assert stats.evidence.submitted == 1
      assert stats.evidence.failed == 1
      assert stats.evidence.applied == 0
    end

    test "shed order: telemetry first, checkpoints second, evidence never", %{gate: gate} do
      # Occupy the worker and fill the queue (max_queue 2) with telemetry.
      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            Process.sleep(500)
            :ok
          end,
          gate
        )

      :ok = WriteGate.submit(:telemetry, fn -> :ok end, gate)
      :ok = WriteGate.submit(:telemetry, fn -> :ok end, gate)

      # Queue full: a new telemetry write sheds itself.
      assert {:shed, :telemetry} = WriteGate.submit(:telemetry, fn -> :ok end, gate)

      # A checkpoint sheds the oldest queued telemetry to make room.
      assert :ok = WriteGate.submit(:checkpoint, fn -> :ok end, gate)

      # Another checkpoint sheds the remaining queued telemetry.
      assert :ok = WriteGate.submit(:checkpoint, fn -> :ok end, gate)

      # No telemetry left to shed: the checkpoint itself is shed.
      assert {:shed, :checkpoint} = WriteGate.submit(:checkpoint, fn -> :ok end, gate)

      assert :ok = WriteGate.drain(gate)
      stats = WriteGate.stats(gate)
      assert stats.telemetry.shed == 3
      assert stats.checkpoint.shed == 1
      assert stats.checkpoint.applied == 2
      assert stats.evidence.shed == 0
    end

    test "checkpoints run ahead of queued telemetry", %{gate: gate} do
      {:ok, order} = Agent.start_link(fn -> [] end)

      note = fn tag ->
        fn ->
          Agent.update(order, &(&1 ++ [tag]))
          :ok
        end
      end

      :ok =
        WriteGate.submit(
          :telemetry,
          fn ->
            Process.sleep(200)
            Agent.update(order, &(&1 ++ [:slow]))
            :ok
          end,
          gate
        )

      :ok = WriteGate.submit(:telemetry, note.(:telemetry), gate)
      :ok = WriteGate.submit(:checkpoint, note.(:checkpoint), gate)

      assert :ok = WriteGate.drain(gate)
      assert Agent.get(order, & &1) == [:slow, :checkpoint, :telemetry]
    end
  end
end
