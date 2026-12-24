defmodule CosmoHost.Trading.Reports do
  @moduledoc """
  Read-first status/report surfaces for the Cosmo Trading
  Component (build plan §4.10, W5 integration).

  Four surfaces — component status, risk report, backtest
  results, lessons list — each a pure function from a
  host-assembled snapshot map to a structured result map, rendered
  through the host's structured-output envelope
  (`CosmoHost.Dispatch.xml_tool_envelope/2`), the same hook the
  served tools pass through, so component outputs carry the same
  JSON + XML-twin shape as every other served output.

  Read-first by construction: this module has no action surface.
  Nothing here starts or stops the component, changes a limit,
  chooses the live gate policy, or promotes a strategy. The live
  gate policy is reported as the snapshot states it; the owner
  ruled `paper_only` on 2026-12-25 (W5 carry (b), F-53/F-44), so
  a snapshot that omits the policy reports the ruled default —
  this module never decides it.

  Paper only: every surface states `"mode" => "paper"`.
  """

  alias CosmoHost.Dispatch

  @surfaces %{
    component_status: "trading_component_status",
    risk_report: "trading_risk_report",
    backtest_results: "trading_backtest_results",
    lessons_list: "trading_lessons_list"
  }
  @key_sources ~w(dev_default secret_file secret_env)
  @gate_policies ~w(paper_only trust_all undecided)
  @evidence_origins ~w(backtest paper_run archive_replay)

  @doc """
  Component status: mode, key posture, live gate policy state,
  lesson count and halt state, from the snapshot's `:status` map.
  """
  def component_status(snapshot) when is_map(snapshot) do
    status = map_field(snapshot, :status)
    posture = posture_fields(status)

    envelop(:component_status, %{
      "surface" => "component_status",
      "mode" => "paper",
      "key_posture" => posture,
      "live_gate_policy" => policy_field(status),
      "lessons" => integer_field_in(status, :lessons, 0, 0, 1_000_000_000),
      "halts_active" => integer_field_in(status, :halts_active, 0, 0, 1_000_000)
    })
  end

  @doc """
  Risk report: the standing paper limits as enforced by the
  governor, current halt state, and halt receipt counts by kind,
  from the snapshot's `:risk` map.
  """
  def risk_report(snapshot) when is_map(snapshot) do
    risk = map_field(snapshot, :risk)

    envelop(:risk_report, %{
      "surface" => "risk_report",
      "mode" => "paper",
      "limits" => %{
        "max_position_pct" => number_field_in(risk, :max_position_pct, 2, 0, 100),
        "daily_loss_halt_pct" => number_field_in(risk, :daily_loss_halt_pct, 2, 0, 100),
        "max_drawdown_halt_pct" => number_field_in(risk, :max_drawdown_halt_pct, 10, 0, 100)
      },
      "halts_active" => integer_field_in(risk, :halts_active, 0, 0, 1_000_000),
      "receipts_by_kind" => string_map_field(risk, :receipts_by_kind)
    })
  end

  @doc """
  Backtest results: one entry per run in the snapshot's
  `:backtests` list. A run is only reported with both its
  reproducibility hash and its input archive hash — a result
  without lineage is not a result.
  """
  def backtest_results(snapshot) when is_map(snapshot) do
    runs =
      snapshot
      |> list_field(:backtests)
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn run ->
        %{
          "run_hash" => string_field(run, :run_hash, ""),
          "input_archive_sha256" => string_field(run, :input_archive_sha256, ""),
          "fills" => integer_field_in(run, :fills, 0, 0, 1_000_000_000),
          "lessons_captured" => integer_field_in(run, :lessons_captured, 0, 0, 1_000_000_000)
        }
      end)
      |> Enum.reject(fn run -> run["run_hash"] == "" or run["input_archive_sha256"] == "" end)

    envelop(:backtest_results, %{
      "surface" => "backtest_results",
      "mode" => "paper",
      "runs" => runs
    })
  end

  @doc """
  Lessons list: one entry per lesson in the snapshot's `:lessons`
  list, each carrying its evidence run id and provenance origin.
  Entries without a run id are dropped — an evidence-less entry
  is logging, not a lesson.
  """
  def lessons_list(snapshot) when is_map(snapshot) do
    lessons =
      snapshot
      |> list_field(:lessons)
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn lesson ->
        %{
          "lesson_id" => string_field(lesson, :lesson_id, ""),
          "instrument" => string_field(lesson, :instrument, ""),
          "regime" => string_field(lesson, :regime, ""),
          "origin" => string_field(lesson, :origin, ""),
          "confidence_bps" => integer_field_in(lesson, :confidence_bps, 0, 0, 10_000),
          "run_id" => string_field(lesson, :run_id, "")
        }
      end)
      |> Enum.reject(fn lesson -> lesson["lesson_id"] == "" or lesson["run_id"] == "" end)
      # Origins render from the evidence-origin allowlist
      # (review round 3, F-17): an entry claiming any other
      # origin string is not a lesson this component can have
      # learned, and is dropped like an evidence-less entry.
      |> Enum.filter(fn lesson -> lesson["origin"] in @evidence_origins end)

    envelop(:lessons_list, %{
      "surface" => "lessons_list",
      "mode" => "paper",
      "lessons" => lessons
    })
  end

  # Wrap a surface result in the structured-output envelope shape
  # the served tools use: the result map plus its XML twin. If the
  # payload cannot be rendered, the envelope still ships with a
  # minimal renderable result naming the failure — output never
  # escapes unshaped.
  defp envelop(surface, result) do
    tool = Map.fetch!(@surfaces, surface)

    case Dispatch.xml_tool_envelope(tool, result) do
      {:ok, xml} ->
        %{"tool" => tool, "ok" => true, "result" => result, "xml" => xml}

      {:error, reason} ->
        fallback = %{
          "surface" => Atom.to_string(surface),
          "mode" => "paper",
          "envelope_error" => reason
        }

        case Dispatch.xml_tool_envelope(tool, fallback) do
          {:ok, xml} -> %{"tool" => tool, "ok" => false, "result" => fallback, "xml" => xml}
          {:error, _} -> %{"tool" => tool, "ok" => false, "result" => fallback, "xml" => ""}
        end
    end
  end

  defp string_field(map, key, default) do
    case Map.get(map, key) do
      value when is_binary(value) -> value
      _ -> default
    end
  end

  # A sub-snapshot is used only when it IS a map: an explicit
  # nil (or any non-map) degrades to the empty snapshot instead
  # of crashing the surface (review round 3, F-10). Same shape
  # for list fields.
  defp map_field(map, key) do
    case Map.get(map, key) do
      value when is_map(value) -> value
      _ -> %{}
    end
  end

  defp list_field(map, key) do
    case Map.get(map, key) do
      value when is_list(value) -> value
      _ -> []
    end
  end

  # Posture/policy strings are rendered from allowlists, never
  # passed through verbatim (review round 3, F-13): an unknown
  # key source reports as the dev default (the safe direction),
  # an unknown policy reports as the ruled default, and a
  # fingerprint renders only in its true shape (16 lowercase
  # hex chars) or not at all.

  # The key posture is validated JOINTLY (review round 3,
  # F-16/F-22): a snapshot claiming a provisioned posture
  # (is_dev_default false) without a fingerprint to stand
  # behind it is inconsistent, and renders in the safe
  # direction — dev source, dev flag — rather than letting
  # the three fields be assembled into a production claim
  # none of them individually earned.
  defp posture_fields(status) do
    fingerprint = fingerprint_field(status)
    dev_default = boolean_field(status, :key_is_dev_default, true)
    source = source_field(status)

    # W7 (PR #258 F-25/F-33): the joint validation runs in both
    # directions of the provisioned claim. A snapshot claiming a
    # provisioned posture (is_dev_default false) must corroborate
    # it with BOTH a well-formed fingerprint AND a provisioned
    # source (secret_file / secret_env): a fingerprint alone is
    # not proof of provisioning, and a dev_default source cannot
    # corroborate a provisioned claim. Any inconsistency renders
    # in the safe direction — dev source, dev flag, no
    # fingerprint.
    if dev_default == false and (fingerprint == "" or source == "dev_default") do
      %{"source" => "dev_default", "fingerprint" => "", "is_dev_default" => true}
    else
      %{
        "source" => source,
        "fingerprint" => fingerprint,
        "is_dev_default" => dev_default
      }
    end
  end

  defp source_field(status) do
    case Map.get(status, :key_source) do
      value when is_binary(value) and value in @key_sources -> value
      _ -> "dev_default"
    end
  end

  defp policy_field(status) do
    case Map.get(status, :live_gate_policy) do
      value when is_binary(value) and value in @gate_policies -> value
      _ -> "paper_only"
    end
  end

  defp fingerprint_field(status) do
    case Map.get(status, :key_fingerprint) do
      value when is_binary(value) ->
        if value =~ ~r/\A[0-9a-f]{16}\z/, do: value, else: ""

      _ ->
        ""
    end
  end

  # A boolean snapshot field passes through only when it IS a
  # boolean; anything else (string, atom, truthy junk from a
  # malformed snapshot) falls back to the caller's safe default
  # instead of leaking a non-boolean into the envelope
  # (review round 2, F-4).
  defp boolean_field(map, key, default) do
    case Map.get(map, key) do
      value when is_boolean(value) -> value
      _ -> default
    end
  end

  defp integer_field(map, key, default) do
    case Map.get(map, key) do
      value when is_integer(value) -> value
      _ -> default
    end
  end

  defp number_field(map, key, default) do
    case Map.get(map, key) do
      value when is_number(value) -> value
      _ -> default
    end
  end

  # W7 (PR #258 F-29): counts, basis points and percentage
  # limits are only meaningful inside their ranges — a negative
  # lesson count or a confidence of 99999 bps is a malformed
  # snapshot, not a value. Range-checked variants fall back to
  # the caller's safe default when the value is out of range,
  # exactly like a wrongly-typed field.
  defp integer_field_in(map, key, default, min, max) do
    case Map.get(map, key) do
      value when is_integer(value) and value >= min and value <= max -> value
      _ -> default
    end
  end

  defp number_field_in(map, key, default, min, max) do
    case Map.get(map, key) do
      value when is_number(value) and value >= min and value <= max -> value
      _ -> default
    end
  end

  defp string_map_field(map, key) do
    case Map.get(map, key) do
      value when is_map(value) ->
        # Only atom/binary keys are stringified: a malformed
        # snapshot key (tuple, pid, float) is dropped, never
        # raised on (review round 2, F-5).
        value
        |> Enum.filter(fn {k, _v} -> is_atom(k) or is_binary(k) end)
        |> Map.new(fn {k, v} -> {to_string(k), if(is_integer(v), do: v, else: 0)} end)

      _ ->
        %{}
    end
  end
end
