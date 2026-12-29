defmodule CosmoHost.Agent.Tools.Superpose.Archive do
  @moduledoc """
  The durable record of a superposition (50-upgrades W4, L-12 + L-13):
  every deliberation the `superpose` tool reaches a verdict on is
  written to the continuum ledger as a receipt, and its branches are
  driven as continuum nodes in a graph of their own — the winner
  LANDs on the archive receipt as its evidence, a branch that was
  not chosen is HELD with its reason, a branch left undecided is
  GATED on the deciding question, exactly the phases SOUL.md's
  superposition discipline names.

  Two disciplines govern everything here:

    * **Best-effort, never silent.** A recording failure never
      changes the tool's result and never raises; the outcomes are
      returned as data and the tool's report states plainly what
      was recorded and what was not.
    * **A choice never overrides a Power veto.** The resume path
      (`record_decision/5`) refuses a power-vetoed branch before
      any node is touched — the caller's check is repeated here so
      no path into this module can land one.

  The vetoed branches' text is never written: the record carries a
  digest and the judge's reason, so the archive identifies the
  branch without re-publishing what the veto withheld.

  Ledger and Driver calls go through an injectable seam
  (`Application.get_env(:cosmo_host, :superpose_archive_seams)`),
  a map of funs in the States module's `opts[:ledger]` tradition,
  so the recording decisions are testable with the plane disabled.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Driver, Ledger}

  @tool "agent.superpose"

  # ------------------------------------------------------------------
  # Seams

  defp seams do
    defaults = %{
      seed_receipt: &Driver.seed_receipt/5,
      register_graph: &Ledger.register_graph/3,
      transition: fn node_id, event -> Driver.transition(node_id, event) end,
      fetch_receipt: &Ledger.fetch_receipt/1,
      fetch_snapshot_row: &Ledger.fetch_snapshot_row/1
    }

    Map.merge(defaults, Application.get_env(:cosmo_host, :superpose_archive_seams, %{}))
  end

  # ------------------------------------------------------------------
  # Recording a fresh run

  @doc """
  Record one deliberation: the archive receipt first (the winner's
  LAND cites it as evidence, so it must resolve before any node
  moves), then the graph and its branch nodes.

  `run` is the tool's own account of the run (see the tool's
  moduledoc for the shape). Returns
  `%{receipt: {:ok, receipt_id} | {:error, term()}, nodes: [{node_id, steps}] | :skipped}`
  where each step is `{:ok, to_state} | {:refused, why} | {:error, term()}`.
  Node driving is skipped when the receipt did not land: a graph
  whose LAND evidence cannot resolve is not written half-way.
  """
  @spec record_run(map()) :: %{
          receipt: {:ok, String.t()} | {:error, term()},
          nodes: [{String.t(), [tuple()]}] | :skipped
        }
  def record_run(run) do
    detail =
      Jason.encode!(%{
        "kind" => "superposition",
        "run" => run.run_id,
        "graph" => run.graph_id,
        "task" => run.task,
        "at" => run.at,
        "session" => run.session_id,
        "principal" => run.principal,
        "outcome" => run.outcome,
        "basis" => run.basis,
        "decided_by" => run.decided_by,
        "winner" => run.winner,
        "judge_recommendation" => run.judge_recommendation,
        "question" => run.question,
        "beauty_rework" => Map.get(run, :beauty_rework, false),
        "branches" => Enum.map(run.branches, &branch_detail/1)
      })

    case seams().seed_receipt.(run.graph_id, @tool, run.outcome, detail, run.session_id) do
      {:ok, %{"receipt" => receipt_id}} ->
        %{receipt: {:ok, receipt_id}, nodes: drive_run(run)}

      {:error, _} = error ->
        %{receipt: error, nodes: :skipped}
    end
  end

  defp branch_detail(branch) do
    base = %{
      "n" => branch.n,
      "lens" => branch.lens,
      "status" => Atom.to_string(branch.status),
      "digest" => branch.digest
    }

    base =
      if branch.status == :failed,
        do: Map.put(base, "failure", branch.failure),
        else: base

    case branch.scores do
      nil ->
        base

      scores ->
        base
        |> Map.merge(%{
          "truth" => scores.truth,
          "beauty" => scores.beauty,
          "power" => scores.power,
          "veto" => scores.veto,
          "power_veto" => scores.power_veto,
          "beauty_veto" => scores.beauty_veto,
          "reason" => scores.reason
        })
        # A vetoed branch's text goes no further — the same rule the
        # tool's own report keeps. Its digest and the judge's reason
        # are the archive's identification of it.
        |> then(fn detail ->
          if scores.veto or scores.power_veto,
            do: detail,
            else: Map.put(detail, "excerpt", branch.excerpt)
        end)
    end
  end

  defp drive_run(run) do
    seams().register_graph.(
      run.graph_id,
      "superpose: " <> String.slice(run.task, 0, 80),
      run.principal
    )

    evidence = "ledger://receipts/" <> run.graph_id

    Enum.map(run.branches, fn branch ->
      node_id = node_id(run.graph_id, branch.n)
      steps = [drive(node_id, %{"type" => "ACTIVATE", "at" => run.at})]
      {node_id, steps ++ [drive(node_id, closing_event(run, branch, evidence))]}
    end)
  end

  defp closing_event(run, branch, evidence) do
    cond do
      run.winner == branch.n ->
        %{"type" => "LAND", "evidenceRef" => evidence, "at" => run.at}

      branch.status == :failed ->
        %{"type" => "HOLD", "reason" => "candidate failed: " <> branch.failure, "at" => run.at}

      branch.scores == nil ->
        %{
          "type" => "HOLD",
          "reason" => "not scored: no agreed score was recorded",
          "at" => run.at
        }

      branch.scores.power_veto ->
        %{
          "type" => "HOLD",
          "reason" => "vetoed: Power (absolute) — " <> branch.scores.reason,
          "at" => run.at
        }

      branch.scores.veto ->
        %{
          "type" => "HOLD",
          "reason" =>
            "vetoed: Truth #{branch.scores.truth} below the 0.92 floor — " <> branch.scores.reason,
          "at" => run.at
        }

      run.outcome == "no_collapse" ->
        %{"type" => "GATE", "question" => run.question, "at" => run.at}

      true ->
        %{"type" => "HOLD", "reason" => "not chosen", "at" => run.at}
    end
  end

  # ------------------------------------------------------------------
  # Reading a recorded run back

  @doc """
  The recorded run for `graph_id`, decoded: `{:ok, record}` with the
  receipt's detail as a string-keyed map, `:none` when no such run
  is recorded, or the ledger's own error (a disabled ledger is
  `{:error, :ledger_disabled}` — the resume path refuses on it
  rather than deciding from nothing).
  """
  @spec fetch_run(String.t()) :: {:ok, map()} | :none | {:error, term()}
  def fetch_run(graph_id) do
    case seams().fetch_receipt.(graph_id) do
      {:ok, %{"detail" => detail}} ->
        case Jason.decode(detail) do
          {:ok, %{"kind" => "superposition"} = record} -> {:ok, record}
          _ -> :none
        end

      other ->
        other
    end
  end

  # ------------------------------------------------------------------
  # Recording a gate owner's decision on a gated run

  @doc """
  Record the gate owner's choice on a run recorded earlier: the
  chosen branch's node is driven to `landed` on the original run's
  archive receipt as evidence (through its gate if it waits at one,
  through its hold if it was held), every other waiting branch is
  answered — gated ones GATE_REJECT, active ones HOLD — and the
  decision itself is written as its own receipt.

  A power-vetoed branch is refused before any node is touched:
  `{:error, :power_vetoed}`. Returns
  `{:ok, %{receipt: {:ok, id} | {:error, term()}, nodes: [{node_id, steps}]}}`,
  or `{:error, :unknown_branch}` when the run holds no such branch.
  """
  @spec record_decision(String.t(), map(), integer(), String.t() | nil, String.t()) ::
          {:ok, map()} | {:error, term()}
  def record_decision(graph_id, record, choice, decided_by, session_id) do
    branches = record["branches"] || []

    case Enum.find(branches, &(&1["n"] == choice)) do
      nil ->
        {:error, :unknown_branch}

      %{"power_veto" => true} ->
        {:error, :power_vetoed}

      _chosen ->
        at = Continuum.iso_now()
        evidence = "ledger://receipts/" <> graph_id

        nodes =
          Enum.map(branches, fn branch ->
            node_id = node_id(graph_id, branch["n"])
            {node_id, decide_node(node_id, branch["n"] == choice, choice, evidence, at)}
          end)

        detail =
          Jason.encode!(%{
            "kind" => "superposition_decision",
            "graph" => graph_id,
            "resume_of" => graph_id,
            "choice" => choice,
            "decided_by" => decided_by,
            "basis" => "explicit_choice",
            "at" => at,
            "nodes" => Map.new(nodes, fn {node_id, steps} -> {node_id, step_names(steps)} end)
          })

        receipt_id =
          graph_id <>
            "-decision-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

        receipt =
          case seams().seed_receipt.(receipt_id, @tool, "collapsed", detail, session_id) do
            {:ok, %{"receipt" => id}} -> {:ok, id}
            {:error, _} = error -> error
          end

        {:ok, %{receipt: receipt, nodes: nodes}}
    end
  end

  defp decide_node(node_id, chosen?, choice, evidence, at) do
    state = node_state(node_id)

    if chosen? do
      case state do
        "gated" ->
          [
            drive(node_id, %{"type" => "GATE_APPROVE", "at" => at}),
            drive(node_id, %{"type" => "LAND", "evidenceRef" => evidence, "at" => at})
          ]

        "held" ->
          [
            drive(node_id, %{"type" => "RESUME", "at" => at}),
            drive(node_id, %{"type" => "LAND", "evidenceRef" => evidence, "at" => at})
          ]

        "proposed" ->
          [
            drive(node_id, %{"type" => "ACTIVATE", "at" => at}),
            drive(node_id, %{"type" => "LAND", "evidenceRef" => evidence, "at" => at})
          ]

        "active" ->
          [drive(node_id, %{"type" => "LAND", "evidenceRef" => evidence, "at" => at})]

        _other ->
          [{:left, state}]
      end
    else
      case state do
        "gated" ->
          [
            drive(node_id, %{
              "type" => "GATE_REJECT",
              "reason" => "the gate owner chose candidate #{choice}",
              "at" => at
            })
          ]

        "active" ->
          [
            drive(node_id, %{
              "type" => "HOLD",
              "reason" => "not chosen: the gate owner chose candidate #{choice}",
              "at" => at
            })
          ]

        _other ->
          [{:left, state}]
      end
    end
  end

  @doc """
  The recorded phase of one branch node of a run (`"proposed"`,
  `"active"`, `"gated"`, `"held"`, `"landed"`, or `"unknown"` when
  no snapshot answers) — the resume path reads it before deciding
  whether a decision already stands.
  """
  @spec branch_state(String.t(), integer()) :: String.t()
  def branch_state(graph_id, n), do: node_state(node_id(graph_id, n))

  defp node_state(node_id) do
    case seams().fetch_snapshot_row.(node_id) do
      {:ok, {state, _snapshot}} -> state
      _ -> "unknown"
    end
  end

  defp step_names(steps) do
    Enum.map(steps, fn
      {:ok, to} -> "to " <> to
      {:refused, why} -> "refused: " <> why
      {:error, reason} -> "error: " <> inspect(reason)
      {:left, state} -> "left " <> state
    end)
  end

  # ------------------------------------------------------------------
  # One transition, best-effort

  defp drive(node_id, event) do
    case seams().transition.(node_id, event) do
      {:ok, %{"to" => to}} -> {:ok, to}
      {:ok, record} -> {:ok, record["to"] || "moved"}
      {:refused, why} -> {:refused, why}
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  rescue
    error -> {:error, error}
  end

  defp node_id(graph_id, n), do: graph_id <> "/branch-" <> Integer.to_string(n)
end
