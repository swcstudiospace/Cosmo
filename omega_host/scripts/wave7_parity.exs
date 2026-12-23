# Wave 7 parity run — the W1 parity matrix (P1–P18) executed against
# the new host, row by row, each leg printing one JSON line:
#   PARITY|{"row": "...", "verdict": "...", "detail": "..."}
# Run on Texas with:  mix run scripts/wave7_parity.exs
# (dev env: plane bindings live. The dev server must be stopped —
# this process binds the endpoint itself.)

alias OmegaHost.{Connections, DispatchWait, Harness, KeptTools, Native, NativeRef, Workpool}
alias OmegaHost.Continuum.{Driver, Ledger, Reconciler}

defmodule P do
  def emit(row, verdict, detail) do
    IO.puts(
      "PARITY|" <>
        Jason.encode!(%{"row" => row, "verdict" => verdict, "detail" => to_string(detail)})
    )
  end

  def leg(row, fun) do
    fun.()
  rescue
    e -> emit(row, "ERROR", "raised: " <> Exception.message(e))
  end
end

graph = "omega-host-parity-w7"
five_graph = "omega-host-parity-w7-five"

# ---------------------------------------------------------------- P14 + P5
P.leg("P14", fn ->
  tools = KeptTools.tools()
  P.emit("P14", "INFO", "kept surface enumerable live: #{length(tools)} tools: #{Enum.join(tools, ",")}")
end)

P.leg("P5", fn ->
  probes = ["qua_greptile_review", "discord_send", "infra_railway_redeploy", "execute_code", "substrate_solana_anchor_submit"]

  results =
    Enum.map(probes, fn name ->
      case KeptTools.run(name, %{"correlation" => "wave7-parity"}) do
        {:error, why} -> {name, "refused", why}
        {:ok, _} -> {name, "ALLOWED", "call went through — gate failure"}
      end
    end)

  Process.sleep(500)
  {:ok, rows} = Ledger.recent_receipts_by_prefix("tele-", 200)

  ledgered =
    Enum.count(results, fn {name, _, _} ->
      Enum.any?(rows, fn r -> r["tool"] == name and r["outcome"] == "refused" end)
    end)

  Enum.each(results, fn {name, verdict, why} ->
    P.emit("P5", "INFO", "#{name}: #{verdict} (#{why})")
  end)

  P.emit("P5", "INFO", "refusals ledgered as tele- rows with outcome=refused: #{ledgered}/#{length(results)}")
end)

# ---------------------------------------------------------------- P15
P.leg("P15", fn ->
  started = System.monotonic_time(:millisecond)

  legs =
    KeptTools.run_legs(
      [
        {"slow-leg", fn -> Process.sleep(3_000); %{"status" => "ok"} end},
        {"fast-leg", fn -> %{"status" => "ok"} end}
      ],
      300
    )

  elapsed = System.monotonic_time(:millisecond) - started
  slow = Enum.find(legs, fn l -> l["leg"] == "slow-leg" end)
  fast = Enum.find(legs, fn l -> l["leg"] == "fast-leg" end)
  P.emit("P15", "INFO", "slow leg: #{inspect(slow)}; fast leg: #{inspect(fast)}; elapsed_ms=#{elapsed} under a 300ms overall deadline")

  case KeptTools.run("lead_doctor", %{"deadline_ms" => 30_000}) do
    {:ok, summary} -> P.emit("P15", "INFO", "lead_doctor live: deadline_ms=#{summary["deadline_ms"]} legs=#{inspect(summary["legs"])}")
    {:error, why} -> P.emit("P15", "INFO", "lead_doctor live returned error: #{why}")
  end
end)

# ---------------------------------------------------------------- P6 + P7
P.leg("P6/P7-setup", fn ->
  :ok = Ledger.seed_receipt("rcpt-parity-w7-main", "wave7-parity", "pass", "W7 parity run seed receipt", graph)
  P.emit("P6", "INFO", "seeded rcpt-parity-w7-main on graph #{graph}")
end)

sem = graph <> "/semantics"
P.leg("P6", fn ->
  {:ok, _} = Harness.propose(graph, "semantics", "W7 parity semantics node", "omega-host")
  {:ok, _} = Harness.activate(sem)
  {:ok, gated} = Harness.gate(sem, "Parity gate: proceed?")
  {:ok, held} = Harness.hold(sem, "held out of the gate for parity")
  {:ok, resumed} = Harness.resume(sem)
  {:ok, answered} = Harness.answer_gate(sem, "approve", "parity approve after resume-to-gate")
  {:ok, view} = Harness.node(sem)

  P.emit("P6", "INFO",
    "gate->#{gated["state"]}; hold from gated->#{held["state"]}; resume->#{resumed["state"]} (recorded origin = gated); approve->#{answered["state"]}; final=#{view["state"]}")

  # Illegal edges must refuse: RESUME from active, REPROPOSE from active.
  {:ok, _} = Harness.propose(graph, "edges", "W7 parity illegal-edge node", "omega-host")
  edges = graph <> "/edges"
  {:ok, _} = Harness.activate(edges)
  r1 = Harness.resume(edges)
  r2 = Harness.repropose(edges, "should refuse")
  P.emit("P6", "INFO", "RESUME from active: #{inspect(elem(r1, 0))}; REPROPOSE from active: #{inspect(elem(r2, 0))} (both must be :refused)")
end)

lg = graph <> "/landguard"
P.leg("P7", fn ->
  {:ok, _} = Harness.propose(graph, "landguard", "W7 parity LAND guard node", "omega-host")
  {:ok, _} = Harness.activate(lg)
  e1 = Harness.land(lg, "")
  e2 = Harness.land(lg, "ledger://receipts/rcpt-parity-w7-fabricated")
  e3 = Harness.land(lg, "swarm://tasks/HW5-ops")
  ok = Harness.land(lg, "ledger://receipts/rcpt-parity-w7-main")
  {:ok, receipts} = Ledger.receipts_for_correlation(lg, 200)
  refusals = Enum.count(receipts, fn r -> r["outcome"] == "GATE_REFUSAL" end)

  P.emit("P7", "INFO",
    "empty ref: #{inspect(e1)}; fabricated ref: #{inspect(e2)}; foreign-scheme ref: #{inspect(e3)}; valid ref: #{inspect(elem(ok, 0))} state=#{inspect(ok |> elem(1) |> Map.get("state"))}; GATE_REFUSAL receipts on the node: #{refusals}")
end)

# REPROPOSE is the only backward edge: gated -> reject -> held -> repropose -> proposed
P.leg("P6b", fn ->
  {:ok, _} = Harness.propose(graph, "repropose", "W7 parity repropose node", "omega-host")
  rp = graph <> "/repropose"
  {:ok, _} = Harness.activate(rp)
  {:ok, _} = Harness.gate(rp, "Parity gate 2?")
  {:ok, rej} = Harness.answer_gate(rp, "reject", "parity reject")
  {:ok, rep} = Harness.repropose(rp, "parity repropose")
  P.emit("P6", "INFO", "reject->#{rej["state"]} (held, origin gated); repropose->#{rep["state"]}")
end)

# ---------------------------------------------------------------- P18 (+ reconcile of the parity graph)
P.leg("P18", fn ->
  report = Reconciler.reconcile_now(graph)
  P.emit("P18", "INFO", "reconcile #{graph}: #{inspect(report) |> String.slice(0, 900)}")
end)

# ---------------------------------------------------------------- P9
P.leg("P9", fn ->
  key = OmegaHost.Continuum.Ledger
  original = Application.get_env(:omega_host, key)
  scratch = graph <> "/unreachable"
  {:ok, _} = Harness.propose(graph, "unreachable", "W7 parity unreachable-plane node", "omega-host")

  Application.put_env(:omega_host, key, Keyword.put(original, :url, "http://127.0.0.1:9"))
  q = Ledger.query("SELECT 1")
  t = Driver.transition(scratch, %{"type" => "ACTIVATE"})
  Application.put_env(:omega_host, key, original)

  {:ok, rows} = Ledger.transitions(scratch)
  P.emit("P9", "INFO", "unreachable plane: query=#{inspect(q) |> String.slice(0, 200)}; transition=#{inspect(t) |> String.slice(0, 300)}; ledger rows for the node after restore: #{length(rows)} (must be 1 = the PROPOSE only, no silent local write of the ACTIVATE)")
end)

# ---------------------------------------------------------------- P16
P.leg("P16", fn ->
  echo_corpus = ["", "a", "hello omega", "unicode: héllo ✨", String.duplicate("x", 500)]
  hash_corpus = ["", "abc", "The quick brown fox jumps over the lazy dog", String.duplicate("y", 1000)]
  fib_corpus = [0, 1, 2, 3, 5, 10, 20, 30]

  echo_ok = Enum.all?(echo_corpus, fn i -> Native.echo(i) == NativeRef.echo(i) end)
  hash_ok = Enum.all?(hash_corpus, fn i -> Native.hash(i) == NativeRef.hash(i) end)
  fib_ok = Enum.all?(fib_corpus, fn i -> Native.slow_fib(i) == NativeRef.slow_fib(i) end)
  panic = Native.panic_probe()
  alive = Native.echo("still alive")
  P.emit("P16", "INFO", "echo corpus #{length(echo_corpus)}: #{echo_ok}; hash corpus #{length(hash_corpus)}: #{hash_ok}; fib corpus #{length(fib_corpus)}: #{fib_ok}; panic_probe: #{inspect(panic)}; VM alive after panic: #{inspect(alive)}")
end)

# ---------------------------------------------------------------- P11
P.leg("P11", fn ->
  :ok = Ledger.register_graph(five_graph, "W7 parity five-connection replay", "omega-host")

  Enum.each(Connections.clients(), fn {name, _mod} ->
    probe =
      case Connections.probe(name) do
        {:ok, summary} -> {:ok, summary}
        {:error, reason} -> {:error, to_string(reason)}
        other -> {:error, inspect(other)}
      end

    case probe do
      {:ok, summary} ->
        rid = "rcpt-parity-w7-conn-#{name}"
        :ok = Ledger.seed_receipt(rid, "connection.#{name}", "ok", String.slice(inspect(summary), 0, 300), five_graph)
        {:ok, _} = Harness.propose(five_graph, Atom.to_string(name), "W7 parity connection #{name}", "omega-host")
        node = five_graph <> "/" <> Atom.to_string(name)
        {:ok, _} = Harness.activate(node)
        landed = Harness.land(node, "ledger://receipts/" <> rid)
        P.emit("P11", "INFO", "#{name}: probe ok (#{String.slice(inspect(summary), 0, 160)}); land: #{inspect(elem(landed, 0))}")

      {:error, why} ->
        P.emit("P11", "INFO", "#{name}: probe ERROR: #{why}")
    end
  end)

  report = Reconciler.reconcile_now(five_graph)
  P.emit("P11", "INFO", "reconcile #{five_graph}: #{inspect(report) |> String.slice(0, 700)}")
end)

# ---------------------------------------------------------------- P10
P.leg("P10", fn ->
  manifest = %{
    "agents" => ["A05", "A08", "A09"],
    "capabilities" => ["code.backend", "test.unit", "review.code"],
    "correlation_id" => "muse-harness-w7-parity-pool-20261223",
    "manifest_version" => "1.0.0",
    "pool_id" => "muse-harness-w7-parity-pool-20261223",
    "prefix" => "HW7",
    "priority_default" => "P2",
    "risk_ceiling" => "low",
    "slug" => "w7-parity-pool",
    "units" => [
      %{"acceptance" => ["unit completes and lands through the four-part chain"], "agent_id" => "A05", "capability" => "code.backend", "priority" => "P2", "risk_class" => "low", "suffix" => "alpha", "title" => "W7 parity pool unit alpha"},
      %{"acceptance" => ["unit completes and lands through the four-part chain"], "agent_id" => "A08", "capability" => "test.unit", "priority" => "P2", "risk_class" => "low", "suffix" => "beta", "title" => "W7 parity pool unit beta"},
      %{"acceptance" => ["unit completes and lands through the four-part chain"], "agent_id" => "A09", "capability" => "review.code", "priority" => "P2", "risk_class" => "low", "suffix" => "gamma", "title" => "W7 parity pool unit gamma"}
    ]
  }

  {:ok, opened} = Workpool.open_pool(manifest)
  P.emit("P10", "INFO", "opened: #{inspect(opened["bindings"])}")

  Enum.each(opened["bindings"], fn binding ->
    suffix = binding["unit"]

    case Workpool.claim(manifest, binding) do
      {:ok, _} ->
        result = %{
          "state" => "IN_REVIEW",
          "summary" => "W7 parity pool unit #{suffix} executed by the parity run",
          "outputs" => [%{"kind" => "note", "uri" => "wave7-parity://pool/#{suffix}"}]
        }

        case Workpool.complete(manifest, binding, result) do
          {:ok, done} ->
            P.emit("P10", "INFO", "#{suffix}: LANDED task_state=#{done["task_state"]} verify_present=#{done["verify_present"]} evidence=#{done["evidence_ref"]}")

          {:error, why} ->
            P.emit("P10", "INFO", "#{suffix}: complete ERROR: #{why}")
        end

      {:error, why} ->
        P.emit("P10", "INFO", "#{suffix}: claim ERROR: #{why}")
    end
  end)

  report = Reconciler.reconcile_now(manifest["pool_id"])
  P.emit("P10", "INFO", "reconcile pool graph: #{inspect(report) |> String.slice(0, 700)}")
end)

# ---------------------------------------------------------------- P12 + P13 (host-native trio)
P.leg("P12/P13", fn ->
  case KeptTools.run("qua_secret_scan") do
    {:ok, s} -> P.emit("P13", "INFO", "host-native qua_secret_scan over the new tree: ok=#{s["ok"]} findings=#{length(s["findings"])} #{inspect(s["findings"]) |> String.slice(0, 300)}")
    {:error, why} -> P.emit("P13", "INFO", "qua_secret_scan error: #{why}")
  end

  case KeptTools.run("qua_supply_chain_check") do
    {:ok, s} -> P.emit("P12", "INFO", "host-native qua_supply_chain_check: #{inspect(s) |> String.slice(0, 400)}")
    {:error, why} -> P.emit("P12", "INFO", "qua_supply_chain_check error: #{why}")
  end

  case KeptTools.run("qua_gates_run") do
    {:ok, s} -> P.emit("P12", "INFO", "host-native qua_gates_run: ok=#{s["ok"]} mix_exit=#{s["mix_test"]["exit"]} cargo_exit=#{s["cargo_test"]["exit"]}")
    {:error, why} -> P.emit("P12", "INFO", "qua_gates_run error: #{why}")
  end
end)

# ---------------------------------------------------------------- P1 (attempt, exact outcome)
P.leg("P1", fn ->
  case DispatchWait.start_wait("Hello from the Omega Prime Phoenix host (rewrite Wave 7 parity run). Reply with one short sentence beginning with the word HELLO confirming you received this message. Do not use any tools.", window_ms: 120_000, title: "omega-host W7 parity hello") do
    {:ok, %{"node_id" => node_id, "dispatch_id" => dispatch_id}} ->
      P.emit("P1", "INFO", "submitted #{dispatch_id}, watching node #{node_id} for 120s")
      deadline = System.monotonic_time(:millisecond) + 130_000

      poll = fn poll ->
        w = DispatchWait.status(node_id)

        cond do
          is_nil(w) -> P.emit("P1", "INFO", "wait vanished")
          w["phase"] in ["landed", "held"] -> P.emit("P1", "INFO", "final: phase=#{w["phase"]} reply=#{inspect(w["reply"])} hold_reason=#{inspect(w["hold_reason"])}")
          System.monotonic_time(:millisecond) > deadline -> P.emit("P1", "INFO", "still phase=#{w["phase"]} after the window")
          true -> Process.sleep(10_000); poll.(poll)
        end
      end

      poll.(poll)

    {:error, why} ->
      P.emit("P1", "INFO", "submission refused/failed: #{why}")
  end
end)

IO.puts("PARITY|{\"row\": \"DONE\", \"verdict\": \"INFO\", \"detail\": \"wave7 parity script complete\"}")
