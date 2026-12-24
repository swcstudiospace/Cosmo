defmodule CosmoHost.Spike.RattleCoreCorpusTest do
  @moduledoc """
  SPIKE — Learning Continuum Wave 7 (Rattle verified core, gated
  spike). NOT a production path: nothing in `lib/` calls this.

  The design (§8) froze a three-candidate verified core for Rattle.
  The Rattle toolchain could not be bootstrapped in this wave (see
  the phase record: the fetched upstream tree's content failed a
  system execution-risk check, so building from it is prohibited
  without the owner's go-ahead; this VM is also below upstream's
  documented bootstrap profile). Per the design's own fallback, the
  candidates therefore ship as **equivalence corpora**: the cases in
  `priv/spike/rattle-core/*.json`, whose expectations were derived
  from the kernel SPEC / design statements independently of the host
  code, run here against the incumbent Elixir implementations.

  A future Rattle implementation of any candidate must reproduce
  these exact verdicts over these exact corpora — that is what the
  corpora are for. Passing here is verification by exhaustive
  testing, NOT proof; the record says so.
  """

  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.Machine
  alias CosmoHost.Forge.Verifier
  alias CosmoHost.Learning.{LandGuard, Outcome}

  defp corpus(name) do
    :cosmo_host
    |> Application.app_dir(Path.join(["priv", "spike", "rattle-core", name]))
    |> File.read!()
    |> Jason.decode!()
  end

  # ---- Candidate (a): LAND evidence-ref resolution predicate ----

  test "candidate (a): outcome_id_from_ref over the frozen corpus" do
    %{"cases" => cases} = corpus("candidate-a-evidence-resolution.json")
    assert length(cases) >= 140

    for %{"ref" => ref, "expected_id" => expected} <- cases do
      assert LandGuard.outcome_id_from_ref(ref) == expected,
             "ref #{inspect(ref)}: expected #{inspect(expected)}"
    end
  end

  test "candidate (a): non-string refs name no outcome" do
    assert LandGuard.outcome_id_from_ref(nil) == nil
    assert LandGuard.outcome_id_from_ref(123) == nil
    assert LandGuard.outcome_id_from_ref(:atom) == nil
  end

  # ---- Candidate (b): content-hash verification ----

  test "candidate (b): candidate_ref over the frozen corpus" do
    %{"cases" => cases} = corpus("candidate-b-content-hash.json")
    assert length(cases) >= 12

    for {%{"files" => files, "expected_sha256" => expected}, i} <- Enum.with_index(cases) do
      dir =
        Path.join(
          System.tmp_dir!(),
          "w7-corpus-b-#{:os.system_time(:millisecond)}-#{i}"
        )

      File.mkdir_p!(dir)

      try do
        for {rel, content} <- files do
          path = Path.join(dir, rel)
          File.mkdir_p!(Path.dirname(path))

          bytes =
            case content do
              %{"utf8" => text} -> text
              %{"b64" => b64} -> Base.decode64!(b64)
            end

          File.write!(path, bytes)
        end

        assert Verifier.candidate_ref(dir) == expected,
               "case #{i}: expected sha256 #{expected}"
      after
        File.rm_rf!(dir)
      end
    end
  end

  # ---- Candidate (c): guard predicates ----

  test "candidate (c): A-1 outcome check truth table" do
    %{"a1_truth_table" => table} = corpus("candidate-c-guard-predicates.json")
    assert length(table) == 25

    for %{"verdict" => verdict, "scorer_kind" => kind, "expected" => expected} <- table do
      outcome =
        %{}
        |> put_unless_nil("verdict", verdict)
        |> put_unless_nil("scorer_kind", kind)

      assert Outcome.satisfies_land_guard?(outcome) == expected,
             "verdict=#{inspect(verdict)} scorer_kind=#{inspect(kind)}"
    end
  end

  test "candidate (c): LAND layer-1 evidence non-emptiness" do
    %{"land_evidence_layer1" => cases} = corpus("candidate-c-guard-predicates.json")

    for %{"evidence" => evidence, "expected" => expected} <- cases do
      {:ok, machine, _} =
        Machine.new("w7-c", "t", "o")
        |> Machine.send(%{"type" => "ACTIVATE"})

      event =
        case evidence do
          "__MISSING__" -> %{"type" => "LAND"}
          value -> %{"type" => "LAND", "evidenceRef" => value}
        end

      case {expected, Machine.send(machine, event)} do
        {"land", {:ok, landed, _}} ->
          assert Machine.state(landed) == "landed"

        {"refuse", :refused} ->
          :ok

        other ->
          flunk("evidence #{inspect(evidence)}: expected #{expected}, got #{inspect(other)}")
      end
    end
  end

  test "candidate (c): hold-origin sequences" do
    %{"hold_origin_sequences" => seqs} = corpus("candidate-c-guard-predicates.json")
    assert length(seqs) >= 14

    for seq <- seqs do
      machine =
        case seq do
          %{"restore" => snapshot} -> Machine.from_persisted_snapshot(snapshot)
          _ -> Machine.new("w7-c-" <> seq["name"], "t", "o")
        end

      machine =
        Enum.reduce(seq["steps"], machine, fn step, m ->
          expect = Map.get(step, "expect", "ok")
          event = Map.delete(step, "expect")

          case {expect, Machine.send(m, event)} do
            {"ok", {:ok, next, _record}} -> next
            {"refused", :refused} -> m
            other -> flunk("#{seq["name"]}: step #{inspect(event)} -> #{inspect(other)}")
          end
        end)

      ctx = Machine.context(machine)

      assert Machine.state(machine) == seq["final_state"],
             "#{seq["name"]}: final state"

      assert_context_key(ctx, "holdOrigin", seq["hold_origin"], seq["name"])
      assert_context_key(ctx, "gateQuestion", seq["gate_question"], seq["name"])
    end
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp assert_context_key(ctx, key, nil, _name), do: refute(Map.has_key?(ctx, key))

  defp assert_context_key(ctx, key, value, name),
    do: assert(ctx[key] == value, "#{name}: context #{key}")
end
