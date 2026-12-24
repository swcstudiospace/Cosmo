defmodule CosmoHost.Continuum.Ledger do
  @moduledoc """
  The Databend ledger binding (kernel SPEC §5/§6): the `continuum_*`
  tables in the `kanbanos_bridge` database on the Texas plane, reached
  over Databend's HTTP query API at the plane's loopback endpoint —
  the host runs on Texas, so it connects to the plane natively there
  (the same endpoint the estate's tunnel forwards to this VM's seat).

  Every request carries the session role + database (the scoped
  `omega_prime` user's default role cannot write; the reference driver
  sets `SET ROLE omega_plane; USE kanbanos_bridge` per session — the
  HTTP API takes both in the request's session object). The password
  is read from its file at call time; its value is never logged or
  returned (the W2 token discipline).
  """

  alias CosmoHost.Continuum

  # ------------------------------------------------------------------
  # Configuration

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])
  def enabled?, do: Keyword.get(cfg(), :enabled, true)

  defp url,
    do: System.get_env("OMEGA_DATABEND_URL") || Keyword.get(cfg(), :url, "http://127.0.0.1:18000")

  defp user, do: Keyword.get(cfg(), :user, "omega_prime")
  defp database, do: Keyword.get(cfg(), :database, "kanbanos_bridge")
  defp role, do: Keyword.get(cfg(), :role, "omega_plane")

  # Fail fast without raising: a missing/unreadable password file
  # surfaces as {:error, {:password_read_failed, _, _}} per query/1's
  # contract — never as an empty-password query against Databend.
  defp password do
    path =
      System.get_env("OMEGA_DATABEND_PASSWORD_PATH") ||
        Keyword.get(cfg(), :password_path, "~/.omega-bridge/databend-omega.pass")

    expanded = Path.expand(path)

    case File.read(expanded) do
      {:ok, contents} -> {:ok, String.trim(contents)}
      # F-10: never leak the absolute password-file path to callers/logs.
      {:error, reason} -> {:error, {:password_read_failed, reason}}
    end
  end

  # ------------------------------------------------------------------
  # Raw query surface

  @doc """
  Run one SQL statement. Returns `{:ok, rows}` for a succeeded query
  (rows are lists of JSON-decoded values), `{:error, reason}` otherwise.
  """
  def query(sql) do
    if enabled?() do
      do_query(sql)
    else
      {:error, :ledger_disabled}
    end
  end

  @doc "Run a statement that returns no rows of interest."
  def exec(sql) do
    case query(sql) do
      {:ok, _rows} -> :ok
      {:error, _} = error -> error
    end
  end

  defp do_query(sql) do
    with {:ok, password} <- password() do
      do_query_with_password(sql, password)
    end
  end

  defp do_query_with_password(sql, password) do
    body =
      Jason.encode!(%{
        sql: sql,
        session: %{database: database(), role: role()},
        pagination: %{wait_time_secs: 30, max_rows_in_buffer: 50_000, max_rows_per_page: 50_000}
      })

    headers = [
      {~c"authorization", "Basic " <> Base.encode64(user() <> ":" <> password)},
      {~c"content-type", ~c"application/json"}
    ]

    request = {String.to_charlist(url() <> "/v1/query"), headers, ~c"application/json", body}

    case :httpc.request(:post, request, [timeout: 60_000], []) do
      {:ok, {{_v, 200, _}, _resp_headers, resp_body}} ->
        case Jason.decode(to_string(resp_body)) do
          {:ok, %{"state" => "Succeeded", "data" => rows}} ->
            {:ok, rows}

          {:ok, %{"error" => %{"message" => message}}} ->
            {:error, message}

          {:ok, other} ->
            {:error, {:unexpected_response, other}}

          {:error, _} ->
            {:error, :undecodable_response}
        end

      {:ok, {{_v, status, _}, _h, _b}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  @doc """
  Escape a string literal for Databend SQL (the kernel driver's
  convention). Single-pass replacement: backslashes and quotes in
  the input are escaped atomically, so a trailing backslash can
  never escape the closing quote and the result does not depend
  on replacement order.
  """
  def esc(value) when is_binary(value) do
    Regex.replace(~r/[\\']/, value, fn
      "\\" -> "\\\\"
      "'" -> "\\'"
    end)
  end

  def esc(value) when is_atom(value) or is_number(value), do: esc(to_string(value))
  def esc(value) when is_list(value), do: value |> inspect() |> esc()
  def esc(_value), do: ""

  @doc """
  Whether `receipt_id` is a single safe path/SQL segment: non-empty,
  bounded, and free of quotes, backslashes, semicolons, whitespace,
  controls and `..`. Public revoke/delete paths must validate
  before interpolating an id into SQL — escaping alone is not the
  only guard.
  """
  def valid_receipt_id?(receipt_id) when is_binary(receipt_id) do
    byte_size(receipt_id) >= 1 and byte_size(receipt_id) <= 128 and
      not String.contains?(receipt_id, "..") and
      not String.ends_with?(receipt_id, [".", "-"]) and
      Regex.match?(~r/\A[A-Za-z0-9_][A-Za-z0-9._-]*\z/, receipt_id)
  end

  def valid_receipt_id?(_), do: false

  defp lit(nil), do: "NULL"
  defp lit(value), do: "'#{esc(value)}'"

  # ------------------------------------------------------------------
  # Graph registry + receipts (SPEC §5)

  @doc "Register a graph if absent (idempotent, as the reference driver)."
  def register_graph(graph_id, title, owner) do
    case query("SELECT graph_id FROM continuum_graphs WHERE graph_id = #{lit(graph_id)}") do
      {:ok, []} ->
        exec(
          "INSERT INTO continuum_graphs (graph_id, title, owner, kernel_version, machine_version, created_at) " <>
            "VALUES (#{lit(graph_id)}, #{lit(title)}, #{lit(owner)}, #{lit(Continuum.kernel_version())}, " <>
            "#{lit(Continuum.machine_version())}, #{lit(Continuum.iso_now())})"
        )

      {:ok, _rows} ->
        :ok

      {:error, _} = error ->
        error
    end
  end

  @doc "Seed (or re-seed) an evidence receipt — the reference driver's delete + insert."
  def seed_receipt(receipt_id, tool, outcome, detail, correlation \\ "") do
    cond do
      not valid_receipt_id?(receipt_id) ->
        {:error, :invalid_receipt_id}

      not Enum.all?([tool, outcome, detail, correlation], &seedable?/1) ->
        {:error, :invalid_receipt_fields}

      true ->
        seed_receipt_checked(receipt_id, tool, outcome, detail, correlation)
    end
  end

  defp seedable?(v) when is_binary(v) or is_number(v) or is_atom(v), do: true
  defp seedable?(_), do: false

  defp seed_receipt_checked(receipt_id, tool, outcome, detail, correlation) do
    with :ok <- exec("DELETE FROM continuum_receipts WHERE receipt_id = #{lit(receipt_id)}") do
      exec(
        "INSERT INTO continuum_receipts (receipt_id, ts, correlation_id, caller, tool, outcome, detail) " <>
          "VALUES (#{lit(receipt_id)}, #{lit(Continuum.iso_now())}, #{lit(correlation)}, " <>
          "'omega-host', #{lit(tool)}, #{lit(outcome)}, #{lit(detail)})"
      )
    end
  end

  @doc """
  Layer 2 of the LAND evidence guard (SPEC §4.1/§6): a
  `ledger://receipts/<id>` ref resolves only to a real
  `continuum_receipts` row. Returns `{:ok, receipt_id}` or
  `:unresolvable`.
  """
  def resolve_evidence(ref) when is_binary(ref) do
    case Regex.run(~r{^ledger://receipts/(.+)$}, ref) do
      [_, receipt_id] ->
        case query(
               "SELECT receipt_id FROM continuum_receipts WHERE receipt_id = #{lit(receipt_id)}"
             ) do
          {:ok, [_row | _]} -> {:ok, receipt_id}
          _ -> :unresolvable
        end

      _ ->
        :unresolvable
    end
  end

  def resolve_evidence(_), do: :unresolvable

  # ------------------------------------------------------------------
  # Transitions + snapshots (SPEC §6)

  def ledger_count(node_id) do
    case query("SELECT count() FROM continuum_transitions WHERE node_id = #{lit(node_id)}") do
      {:ok, [[n] | _]} -> {:ok, to_int(n)}
      {:ok, []} -> {:ok, 0}
      {:error, _} = error -> error
    end
  end

  @doc """
  Append one transition row (insert only — the ledger is append-only).
  `record` is the machine's transition record; `evidence_ref` is set
  on LAND and NULL otherwise, `origin_state` on transitions into held.
  """
  def insert_transition(node_id, graph_id, seq, record, evidence_ref) do
    origin = if record["origin"], do: lit(record["origin"]), else: "NULL"
    evidence = if evidence_ref in [nil, ""], do: "NULL", else: lit(evidence_ref)

    exec(
      "INSERT INTO continuum_transitions (node_id, graph_id, seq, from_state, to_state, event, origin_state, evidence_ref, at, note) " <>
        "VALUES (#{lit(node_id)}, #{lit(graph_id)}, #{seq}, #{lit(record["from"])}, #{lit(record["to"])}, " <>
        "#{lit(record["event"])}, #{origin}, #{evidence}, #{lit(record["at"])}, #{lit(record["note"] || "")})"
    )
  end

  @doc """
  Persist the node's snapshot (delete + insert, as the reference
  driver): a cache of the machine state, reproducible by replay —
  never the truth (SPEC §4.4).
  """
  def upsert_snapshot(node_id, graph_id, machine) do
    context = machine["context"]
    snapshot = machine |> Continuum.Machine.persisted_snapshot() |> Jason.encode!()

    with :ok <- exec("DELETE FROM continuum_snapshots WHERE node_id = #{lit(node_id)}") do
      exec(
        "INSERT INTO continuum_snapshots (node_id, graph_id, state, gate_question, hold_reason, hold_origin, snapshot, kernel_version, saved_at) " <>
          "VALUES (#{lit(node_id)}, #{lit(graph_id)}, #{lit(machine["state"])}, #{lit(context["gateQuestion"] || "")}, " <>
          "#{lit(context["holdReason"] || "")}, #{lit(context["holdOrigin"] || "")}, #{lit(snapshot)}, " <>
          "#{lit(Continuum.kernel_version() <> "/" <> Continuum.machine_version())}, #{lit(Continuum.iso_now())})"
      )
    end
  end

  @doc "The persisted snapshot map for a node: `{:ok, map} | :none | {:error, _}`."
  def fetch_snapshot(node_id) do
    case fetch_snapshot_row(node_id) do
      {:ok, {_state, snapshot}} -> {:ok, snapshot}
      other -> other
    end
  end

  @doc "`{:ok, {state_column, snapshot_map}} | :none | {:error, _}`."
  def fetch_snapshot_row(node_id) do
    if enabled?() do
      case query(
             "SELECT state, snapshot FROM continuum_snapshots WHERE node_id = #{lit(node_id)}"
           ) do
        {:ok, [[state, raw] | _]} ->
          case Jason.decode(raw) do
            {:ok, snapshot} -> {:ok, {state, snapshot}}
            {:error, _} -> {:error, :undecodable_snapshot}
          end

        {:ok, []} ->
          :none

        {:error, _} = error ->
          error
      end
    else
      :none
    end
  end

  @doc "The node's ledger rows, in seq order, as maps."
  def transitions(node_id) do
    case query(
           "SELECT seq, from_state, to_state, event, origin_state, evidence_ref, at, note " <>
             "FROM continuum_transitions WHERE node_id = #{lit(node_id)} ORDER BY seq"
         ) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [seq, from, to, event, origin, evidence, at, note] ->
           %{
             "seq" => to_int(seq),
             "from" => from,
             "to" => to,
             "event" => event,
             "origin" => origin,
             "evidence_ref" => evidence,
             "at" => at,
             "note" => note
           }
         end)}

      {:error, _} = error ->
        error
    end
  end

  @doc "All node ids under a prefix, from transitions ∪ snapshots (the reconciler's node set)."
  def nodes_under_prefix(prefix) do
    like = lit(prefix <> "%")

    with {:ok, from_transitions} <-
           query(
             "SELECT node_id FROM continuum_transitions WHERE node_id LIKE #{like} GROUP BY node_id"
           ),
         {:ok, from_snapshots} <-
           query("SELECT node_id FROM continuum_snapshots WHERE node_id LIKE #{like}") do
      nodes =
        (from_transitions ++ from_snapshots)
        |> Enum.map(fn [node_id] -> node_id end)
        |> Enum.uniq()
        |> Enum.sort()

      {:ok, nodes}
    end
  end

  @doc "Held + gated nodes under a prefix — the board (SPEC §2: both are waits in place)."
  def held_gated(prefix) do
    case query(
           "SELECT node_id, state, gate_question, hold_reason, hold_origin FROM continuum_snapshots " <>
             "WHERE node_id LIKE #{lit(prefix <> "%")} AND state IN ('held', 'gated') ORDER BY node_id"
         ) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [node_id, state, gate_question, hold_reason, hold_origin] ->
           %{
             "node_id" => node_id,
             "state" => state,
             "gate_question" => gate_question,
             "hold_reason" => hold_reason,
             "hold_origin" => hold_origin
           }
         end)}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Receipt reads + the receipt check (Wave 5: the harness's layer-2
  # LAND guard and the desk's lead_receipt_check share this validator)

  @doc """
  One receipt row by id: `{:ok, map} | :none | {:error, _}`.
  """
  def fetch_receipt(receipt_id) do
    if enabled?() do
      case query(
             "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
               "FROM continuum_receipts WHERE receipt_id = #{lit(receipt_id)}"
           ) do
        {:ok, [[id, ts, correlation, caller, tool, outcome, detail] | _]} ->
          {:ok,
           %{
             "receipt_id" => id,
             "ts" => ts,
             "correlation_id" => correlation,
             "caller" => caller,
             "tool" => tool,
             "outcome" => outcome,
             "detail" => detail
           }}

        {:ok, []} ->
          :none

        {:error, _} = error ->
          error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  @doc """
  The receipt check (the host's form of `lead_receipt_check`): a
  `ledger://receipts/<id>` ref passes only when it resolves AND the
  row it resolves to is a real receipt — a tool and an outcome, both
  present. A verdict value alone never passes; the row must exist.
  """
  def receipt_check(ref) when is_binary(ref) do
    case resolve_evidence(ref) do
      {:ok, receipt_id} ->
        case fetch_receipt(receipt_id) do
          {:ok, %{"tool" => tool, "outcome" => outcome} = receipt}
          when is_binary(tool) and tool != "" and is_binary(outcome) and outcome != "" ->
            {:ok, receipt}

          {:ok, _} ->
            {:error, "receipt fails validation: tool/outcome missing"}

          :none ->
            {:error, "receipt row vanished after resolve"}

          {:error, _} = error ->
            error
        end

      :unresolvable ->
        {:error, "evidence ref does not resolve"}
    end
  end

  def receipt_check(_), do: {:error, "evidence ref does not resolve"}

  @doc "Receipts under one correlation, newest first."
  def receipts_for_correlation(correlation, limit \\ 100) do
    case query(
           "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
             "FROM continuum_receipts WHERE correlation_id = #{lit(correlation)} " <>
             "ORDER BY ts DESC LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &receipt_row/1)}
      {:error, _} = error -> error
    end
  end

  @doc """
  The newest receipts whose id starts with `prefix` (the K13
  telemetry read-back path: prefix "tele-").
  """
  def recent_receipts_by_prefix(prefix, limit \\ 50) do
    case query(
           "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
             "FROM continuum_receipts WHERE receipt_id LIKE " <>
             lit(to_string(prefix) <> "%") <> " ORDER BY ts DESC LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &receipt_row/1)}
      {:error, _} = error -> error
    end
  end

  def recent_receipts(limit \\ 50) do
    case query(
           "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
             "FROM continuum_receipts ORDER BY ts DESC LIMIT #{limit}"
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &receipt_row/1)}
      {:error, _} = error -> error
    end
  end

  defp receipt_row([id, ts, correlation, caller, tool, outcome, detail]) do
    %{
      "receipt_id" => id,
      "ts" => ts,
      "correlation_id" => correlation,
      "caller" => caller,
      "tool" => tool,
      "outcome" => outcome,
      "detail" => detail
    }
  end

  @doc "All registered graphs."
  def graphs do
    case query(
           "SELECT graph_id, title, owner, kernel_version, machine_version, created_at " <>
             "FROM continuum_graphs ORDER BY graph_id"
         ) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn [id, title, owner, kernel, machine, created] ->
           %{
             "graph_id" => id,
             "title" => title,
             "owner" => owner,
             "kernel_version" => kernel,
             "machine_version" => machine,
             "created_at" => created
           }
         end)}

      {:error, _} = error ->
        error
    end
  end

  @doc "Ledger table counts — the durable journal's shape."
  def counts do
    tables = [
      "continuum_graphs",
      "continuum_transitions",
      "continuum_snapshots",
      "continuum_receipts"
    ]

    Enum.reduce_while(tables, {:ok, %{}}, fn table, {:ok, acc} ->
      case query("SELECT count() FROM " <> table) do
        {:ok, [[n] | _]} -> {:cont, {:ok, Map.put(acc, table, to_int(n))}}
        {:ok, []} -> {:cont, {:ok, Map.put(acc, table, 0)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: trunc(n)
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
end
