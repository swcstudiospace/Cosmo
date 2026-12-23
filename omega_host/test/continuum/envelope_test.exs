defmodule OmegaHost.Continuum.EnvelopeTest do
  @moduledoc """
  W4 round-trip harness — conformance proposal K13 exercised for
  real: stage N's envelope JSON is parsed by stage N+1, the payload
  comes through byte-identical with its XML tags preserved, the
  sequence / previous_envelope_id chain stays intact, and invalid
  kernel states / wrong transports are rejected (K17). The Flow
  boundary tests prove the carriage at the flow module boundary:
  the test env runs the plane disabled, so a valid envelope reaches
  the boundary and stops there (`:flow_unavailable`), while an
  invalid one never gets that far.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Continuum.{Envelope, Flow}

  @payload "<instruction>Program the estate #GSDPoteto, and grade it #TrackPlan.</instruction>"

  defp build!(overrides \\ []) do
    {:ok, envelope} =
      Envelope.build(
        Keyword.merge(
          [
            continuum_id: "json-xml-continuum",
            correlation_id: "run-w4",
            stage_id: "execute",
            stage_name: "Execute",
            phase: "W4",
            kernel_state: "active",
            payload: @payload
          ],
          overrides
        )
      )

    envelope
  end

  describe "build/encode/decode round trip (K13)" do
    test "payload is byte-identical after the JSON round trip, tags preserved" do
      envelope = build!()
      assert {:ok, json} = Envelope.encode(envelope)
      assert {:ok, ingested} = Envelope.decode(json)

      assert ingested["payload"] == @payload
      assert ingested["payload"] == envelope["payload"]
      assert ingested["envelope_id"] == envelope["envelope_id"]
      assert ingested["sequence"] == envelope["sequence"]
    end

    test "corpus: nested XML, entities and multi-line payloads survive byte-identically" do
      payloads = [
        "<finding>Nested <detail>inner</detail> markup stays text.</finding>",
        "<summary>Entities &amp; &lt;angle&gt; brackets ride as data.</summary>",
        "<instruction>Line one.\nLine two, with a \"quote\" and 'apostrophe'.</instruction>",
        "<note lang=\"en\" data-x=\"1\">Attributed root tag.</note>",
        "<transition>Unicode: café — naïve — ✓.</transition>"
      ]

      for payload <- payloads do
        envelope = build!(payload: payload)
        assert {:ok, json} = Envelope.encode(envelope)
        assert {:ok, ingested} = Envelope.decode(json)
        assert ingested["payload"] == payload
      end
    end

    test "decode stamps received_at on the working copy only" do
      envelope = build!()
      refute Map.has_key?(envelope["timestamps"], "received_at")

      assert {:ok, json} = Envelope.encode(envelope)
      assert {:ok, ingested} = Envelope.decode(json)
      assert is_binary(ingested["timestamps"]["received_at"])
      assert ingested["timestamps"]["emitted_at"] == envelope["timestamps"]["emitted_at"]
    end

    test "the W2 example envelope validates and round-trips" do
      # The W2 design example (schemas/examples/stream-envelope.example.json),
      # carried inline so the harness is self-contained.
      json = """
      {"continuum_id":"json-xml-continuum","correlation_id":"run-20261223T141437Z-50c456de","envelope_id":"3f6d2c84-9b1a-4e5f-8c2d-7a0b1e4f5c90","graph_id":"gsd-phase-continuum","kernel_state":"active","payload":"<instruction>Design the SKILL.json and stream-envelope schemas for the continuum, with every natural-language payload carried as an XML-tagged string inside JSON.</instruction>","phase":"W2","previous_envelope_id":"1a2b3c4d-5e6f-47a8-b9c0-d1e2f3a4b5c6","receipts":[{"kind":"gate","ref":"w1-receipts/qua_gates_run.json"},{"kind":"ledger-entry","ref":"databend://continuum/json-xml-continuum/envelopes/7"}],"schema_version":"1.0.0","sequence":7,"stage":{"attempt":1,"id":"execute","name":"Execute"},"tags":[{"capability_kind":"core-dispatch","clause":"Design the SKILL.json and stream-envelope schemas for the continuum, with every natural-language payload carried as an XML-tagged string inside JSON.","trigger":"#GSDPoteto","word_id":"gsd-poteto"}],"timestamps":{"emitted_at":"2026-12-24T01:20:00+11:00"},"transport":{"flow":"jetstream","ledger":"databend","subject":"continuum.json-xml-continuum.execute"}}
      """

      assert {:ok, envelope} = Envelope.decode(json)
      assert envelope["kernel_state"] == "active"
      assert envelope["transport"]["subject"] == "continuum.json-xml-continuum.execute"
      assert {:ok, reencoded} = Envelope.encode(envelope)
      assert {:ok, again} = Envelope.decode(reencoded)
      assert again["payload"] == envelope["payload"]
    end
  end

  describe "sequence chain (K13 invariants)" do
    test "stage N -> N+1 -> N+2: chain intact, payload byte-identical at every hop" do
      {:ok, e1} =
        Envelope.build(
          continuum_id: "json-xml-continuum",
          stage_id: "plan",
          phase: "W4",
          kernel_state: "proposed",
          payload: @payload
        )

      # Stage plan emits; stage execute ingests the JSON.
      assert {:ok, json1} = Envelope.encode(e1)
      assert {:ok, in1} = Envelope.decode(json1)
      assert in1["payload"] == @payload

      {:ok, e2} =
        Envelope.next(in1,
          stage_id: "execute",
          phase: "W4",
          kernel_state: "active",
          payload: @payload
        )

      assert e2["sequence"] == e1["sequence"] + 1
      assert e2["previous_envelope_id"] == e1["envelope_id"]
      assert e2["continuum_id"] == e1["continuum_id"]

      # Stage execute emits; stage verify ingests the JSON.
      assert {:ok, json2} = Envelope.encode(e2)
      assert {:ok, in2} = Envelope.decode(json2)
      assert in2["payload"] == @payload

      {:ok, e3} =
        Envelope.next(in2,
          stage_id: "verify",
          phase: "W4",
          kernel_state: "landed",
          payload: @payload
        )

      assert e3["sequence"] == e2["sequence"] + 1
      assert e3["previous_envelope_id"] == e2["envelope_id"]
      assert {:ok, _json3} = Envelope.encode(e3)
    end

    test "the first envelope of a continuum has sequence 0 and no chain link" do
      envelope = build!()
      assert envelope["sequence"] == 0
      refute Map.has_key?(envelope, "previous_envelope_id")
    end
  end

  describe "validation negatives" do
    test "an invalid kernel_state is rejected" do
      assert {:error, errors} =
               Envelope.build(
                 continuum_id: "c",
                 stage_id: "s",
                 phase: "W4",
                 kernel_state: "running",
                 payload: @payload
               )

      assert Enum.any?(errors, &String.contains?(&1, "kernel_state"))
    end

    test "every one of the five kernel states is accepted" do
      for state <- ~w(proposed active gated held landed) do
        assert {:ok, _} =
                 Envelope.build(
                   continuum_id: "c",
                   stage_id: "s",
                   phase: "W4",
                   kernel_state: state,
                   payload: @payload
                 )
      end
    end

    test "a wrong transport is rejected (K17 data-plane pinning)" do
      envelope = build!()

      for {key, bad} <- [{"ledger", "sqlite"}, {"flow", "pulsar"}] do
        tampered = put_in(envelope, ["transport", key], bad)
        assert {:error, errors} = Envelope.encode(tampered)
        assert Enum.any?(errors, &String.contains?(&1, "transport.#{key}"))
      end
    end

    test "missing required fields, unknown keys and bad shapes are rejected" do
      envelope = build!()

      assert {:error, _} = envelope |> Map.delete("payload") |> Envelope.encode()
      assert {:error, _} = envelope |> Map.put("surprise", 1) |> Envelope.encode()
      assert {:error, _} = envelope |> Map.put("envelope_id", "not-a-uuid") |> Envelope.encode()
      assert {:error, _} = envelope |> Map.put("sequence", -1) |> Envelope.encode()
      assert {:error, _} = envelope |> Map.put("sequence", 1.5) |> Envelope.encode()
      assert {:error, _} = Envelope.decode("{\"not\": \"an envelope\"}")
      assert {:error, ["not valid JSON"]} = Envelope.decode("{oops")
    end

    test "a payload that is not one XML-tagged string is rejected" do
      for bad <- ["plain prose, no tags", "<instruction>mismatched</finding>", ""] do
        assert {:error, errors} =
                 Envelope.build(
                   continuum_id: "c",
                   stage_id: "s",
                   phase: "W4",
                   kernel_state: "active",
                   payload: bad
                 )

        assert Enum.any?(errors, &String.contains?(&1, "payload"))
      end
    end

    test "bad receipt and tag shapes are rejected" do
      envelope = build!()

      bad_receipt = Map.put(envelope, "receipts", [%{"kind" => "vibes", "ref" => "x"}])
      assert {:error, _} = Envelope.encode(bad_receipt)

      bad_hash =
        Map.put(envelope, "receipts", [
          %{"kind" => "gate", "ref" => "x", "sha256" => "XYZ"}
        ])

      assert {:error, _} = Envelope.encode(bad_hash)

      bad_tag =
        Map.put(envelope, "tags", [
          %{
            "trigger" => "GSDPoteto",
            "word_id" => "gsd-poteto",
            "capability_kind" => "core-dispatch"
          }
        ])

      assert {:error, _} = Envelope.encode(bad_tag)
    end
  end

  describe "from_transition/1 — the driver's stage output" do
    @record %{
      "from" => "proposed",
      "to" => "active",
      "event" => "ACTIVATE",
      "at" => "2026-12-24T00:00:00.000Z"
    }

    test "builds a valid envelope asserting the record's to-state" do
      assert {:ok, envelope} =
               Envelope.from_transition(
                 continuum_id: "my-graph",
                 stage_id: "my-graph/node-1",
                 stage_name: "Node 1",
                 sequence: 1,
                 record: @record
               )

      assert envelope["kernel_state"] == "active"
      assert envelope["phase"] == "ACTIVATE"
      assert envelope["sequence"] == 1
      assert envelope["transport"]["ledger"] == "databend"
      assert envelope["transport"]["flow"] == "jetstream"

      assert envelope["transport"]["subject"] ==
               "continuum.my-graph.my-graph/node-1"

      assert envelope["payload"] =~ "<transition>"
      assert envelope["payload"] =~ "proposed to active"
      assert {:ok, _json} = Envelope.encode(envelope)
    end

    test "a note with XML metacharacters is escaped, and survives byte-identically" do
      record = Map.put(@record, "note", "watch <out> & 'quotes'")

      assert {:ok, envelope} =
               Envelope.from_transition(
                 continuum_id: "g",
                 stage_id: "g/n",
                 sequence: 2,
                 record: record
               )

      assert envelope["payload"] =~ "watch &lt;out&gt; &amp; 'quotes'"
      assert {:ok, json} = Envelope.encode(envelope)
      assert {:ok, ingested} = Envelope.decode(json)
      assert ingested["payload"] == envelope["payload"]
    end

    test "a LAND transition carries its evidence ref as a ledger-entry receipt" do
      record = %{
        "from" => "active",
        "to" => "landed",
        "event" => "LAND",
        "at" => "2026-12-24T00:00:00.000Z",
        "note" => "ledger://receipts/r-1"
      }

      assert {:ok, envelope} =
               Envelope.from_transition(
                 continuum_id: "g",
                 stage_id: "g/n",
                 sequence: 3,
                 record: record,
                 evidence_ref: "ledger://receipts/r-1"
               )

      assert envelope["kernel_state"] == "landed"

      assert envelope["receipts"] == [
               %{"kind" => "ledger-entry", "ref" => "ledger://receipts/r-1"}
             ]
    end
  end

  describe "flow boundary carriage" do
    test "subject naming adopts the W2 proposal" do
      assert Envelope.subject("json-xml-continuum", "execute") ==
               "continuum.json-xml-continuum.execute"
    end

    test "an invalid envelope is stopped at the boundary, before the flow" do
      assert {:error, errors} = Flow.publish_envelope(%{"kernel_state" => "bogus"})
      assert is_list(errors)
      assert Enum.any?(errors, &String.contains?(&1, "kernel_state"))
    end

    test "a valid envelope reaches the flow boundary (plane disabled in test env)" do
      assert {:error, :flow_unavailable} = Flow.publish_envelope(build!())
    end

    test "ingest at the boundary decodes and validates" do
      envelope = build!()
      assert {:ok, json} = Envelope.encode(envelope)
      assert {:ok, ingested} = Flow.ingest_envelope(json)
      assert ingested["payload"] == @payload
      assert {:error, _} = Flow.ingest_envelope("{\"kernel_state\": \"bogus\"}")
    end
  end
end
