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

  Every value placed in a statement built here passes through one
  literal function: `nil` is `NULL`, integers are bare, strings are
  escaped and quoted. A string holding a NUL byte, or a value of any
  other type, is refused with `{:error, :invalid_input}` before any
  statement is sent.
  """

  alias CosmoHost.Continuum

  @query_deadline_ms 120_000

  # ------------------------------------------------------------------
  # Configuration

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  @doc "Whether the ledger is enabled by configuration."
  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(cfg(), :enabled, true)

  defp url,
    do: System.get_env("OMEGA_DATABEND_URL") || Keyword.get(cfg(), :url, "http://127.0.0.1:18000")

  defp user, do: Keyword.get(cfg(), :user, "omega_prime")
  defp database, do: Keyword.get(cfg(), :database, "kanbanos_bridge")
  defp role, do: Keyword.get(cfg(), :role, "omega_plane")

  @doc "Where the ledger password is read from."
  @spec password_path() :: Path.t()
  def password_path do
    path =
      System.get_env("OMEGA_DATABEND_PASSWORD_PATH") ||
        Keyword.get(cfg(), :password_path, "~/.omega-bridge/databend-omega.pass")

    Path.expand(path)
  end

  # Fail fast without raising: a missing/unreadable password file
  # surfaces as {:error, {:password_read_failed, _, _}} per query/1's
  # contract — never as an empty-password query against Databend.
  defp password do
    path = password_path()

    case File.read(path) do
      {:ok, contents} -> {:ok, String.trim(contents)}
      {:error, reason} -> {:error, {:password_read_failed, reason, path}}
    end
  end

  # ------------------------------------------------------------------
  # Raw query surface

  @doc """
  Run one SQL statement. Returns `{:ok, rows}` for a succeeded query
  (rows are lists of JSON-decoded values, every result page followed),
  `{:error, reason}` otherwise.
  """
  @spec query(String.t()) :: {:ok, list()} | {:error, term()}
  def query(sql) do
    if enabled?() do
      do_query(sql)
    else
      {:error, :ledger_disabled}
    end
  end

  @doc "Run a statement that returns no rows of interest."
  @spec exec(String.t()) :: :ok | {:error, term()}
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
    deadline = System.monotonic_time(:millisecond) + @query_deadline_ms
    fetch(:post, request, headers, [], deadline)
  end

  # One response holds one page, possibly empty and possibly while the query is
  # still running: `next_uri` is followed until it is null. Only a query API path
  # is followed, so the credentials stay on the configured host.
  defp fetch(method, request, headers, pages, deadline) do
    case :httpc.request(method, request, [timeout: 60_000], body_format: :binary) do
      {:ok, {{_v, 200, _}, _resp_headers, resp_body}} ->
        case Jason.decode(resp_body) do
          {:ok, %{"error" => %{"message" => message}}} ->
            {:error, message}

          {:ok, %{"next_uri" => "/v1/query/" <> _ = next, "data" => rows}} ->
            if System.monotonic_time(:millisecond) < deadline do
              next_request = {String.to_charlist(url() <> next), headers}
              fetch(:get, next_request, headers, [rows | pages], deadline)
            else
              {:error, :query_timeout}
            end

          {:ok, %{"next_uri" => next} = other} when next not in [nil, ""] ->
            {:error, {:unexpected_response, other}}

          {:ok, %{"state" => "Succeeded", "data" => rows}} ->
            {:ok, Enum.concat(Enum.reverse([rows | pages]))}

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

  @doc "Escape a string literal for Databend SQL (the kernel driver's convention)."
  @spec esc(String.t()) :: String.t()
  def esc(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("'", "\\'")
  end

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
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/, receipt_id)
  end

  def valid_receipt_id?(_), do: false

  # A LIKE pattern matching `prefix` literally, then anything.
  defp like_prefix(prefix),
    do: String.replace(prefix, ["\\", "%", "_"], &("\\" <> &1)) <> "%"

  # The one path from a value to SQL text.
  defp lit(nil), do: {:ok, "NULL"}
  defp lit(value) when is_integer(value), do: {:ok, Integer.to_string(value)}
  defp lit(value) when is_atom(value), do: lit(Atom.to_string(value))

  defp lit(value) when is_binary(value) do
    case :binary.match(value, <<0>>) do
      :nomatch -> {:ok, "'" <> esc(value) <> "'"}
      _ -> {:error, :invalid_input}
    end
  end

  defp lit(_value), do: {:error, :invalid_input}

  defp lits([]), do: {:ok, []}

  defp lits([value | rest]) do
    with {:ok, head} <- lit(value),
         {:ok, tail} <- lits(rest) do
      {:ok, [head | tail]}
    end
  end

  # ------------------------------------------------------------------
  # Graph registry + receipts (SPEC §5)

  @doc "Register a graph if absent (idempotent, as the reference driver)."
  @spec register_graph(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def register_graph(graph_id, title, owner) do
    values = [
      graph_id,
      title,
      owner,
      Continuum.kernel_version(),
      Continuum.machine_version(),
      Continuum.iso_now()
    ]

    with {:ok, [id | _] = literals} <- lits(values),
         {:ok, []} <- query("SELECT graph_id FROM continuum_graphs WHERE graph_id = #{id}") do
      exec(
        "INSERT INTO continuum_graphs (graph_id, title, owner, kernel_version, machine_version, created_at) " <>
          "VALUES (#{Enum.join(literals, ", ")})"
      )
    else
      {:ok, _rows} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc "Seed (or re-seed) an evidence receipt — the reference driver's delete + insert."
  @spec seed_receipt(String.t(), String.t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, term()}
  def seed_receipt(receipt_id, tool, outcome, detail, correlation \\ "") do
    values = [receipt_id, Continuum.iso_now(), correlation, "omega-host", tool, outcome, detail]

    # One statement, so a failed write never leaves the previous receipt removed.
    with {:ok, literals} <- lits(values) do
      exec(
        "REPLACE INTO continuum_receipts (receipt_id, ts, correlation_id, caller, tool, outcome, detail) " <>
          "ON (receipt_id) VALUES (#{Enum.join(literals, ", ")})"
      )
    end
  end

  @doc """
  Layer 2 of the LAND evidence guard (SPEC §4.1/§6): a
  `ledger://receipts/<id>` ref resolves only to a real
  `continuum_receipts` row. Returns `{:ok, receipt_id}`,
  `:unresolvable` when there is no such row (or the ledger is
  disabled), or `{:error, reason}` when the ledger could not be asked.
  """
  @spec lookup_evidence(term()) :: {:ok, String.t()} | :unresolvable | {:error, term()}
  def lookup_evidence(ref) when is_binary(ref) do
    with [_, receipt_id] <- Regex.run(~r{^ledger://receipts/(.+)$}, ref),
         {:ok, id} <- lit(receipt_id) do
      case query("SELECT receipt_id FROM continuum_receipts WHERE receipt_id = #{id}") do
        {:ok, [_row | _]} -> {:ok, receipt_id}
        {:ok, []} -> :unresolvable
        {:error, :ledger_disabled} -> :unresolvable
        {:error, _} = error -> error
      end
    else
      _ -> :unresolvable
    end
  end

  def lookup_evidence(_), do: :unresolvable

  @doc "`lookup_evidence/1` for guards that only proceed on proof: an error is `:unresolvable`."
  @spec resolve_evidence(term()) :: {:ok, String.t()} | :unresolvable
  def resolve_evidence(ref) do
    case lookup_evidence(ref) do
      {:ok, _} = ok -> ok
      _ -> :unresolvable
    end
  end

  @doc """
  The refs that do not resolve, or `{:error, {:evidence_unavailable, reason}}`
  when the ledger could not be asked: an outage is not a verdict.
  """
  @spec unresolved_refs([term()]) ::
          {:ok, [term()]} | {:error, {:evidence_unavailable, term()}}
  def unresolved_refs(refs) do
    refs
    |> Enum.reduce_while({:ok, []}, fn ref, {:ok, broken} ->
      case lookup_evidence(ref) do
        {:ok, _} -> {:cont, {:ok, broken}}
        :unresolvable -> {:cont, {:ok, [ref | broken]}}
        {:error, reason} -> {:halt, {:error, {:evidence_unavailable, reason}}}
      end
    end)
    |> case do
      {:ok, broken} -> {:ok, Enum.reverse(broken)}
      error -> error
    end
  end

  # ------------------------------------------------------------------
  # Transitions + snapshots (SPEC §6)

  @doc "How many transition rows the ledger holds for a node."
  @spec ledger_count(String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def ledger_count(node_id) do
    with {:ok, node} <- lit(node_id) do
      case query("SELECT count() FROM continuum_transitions WHERE node_id = #{node}") do
        {:ok, [[n] | _]} -> {:ok, to_int(n)}
        {:ok, []} -> {:ok, 0}
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  Append one transition row (insert only — the ledger is append-only).
  `record` is the machine's transition record; `evidence_ref` is set
  on LAND and NULL otherwise, `origin_state` on transitions into held.

  Idempotent on `(node_id, seq)`: the same transition already there is
  `:ok`, a different one is `{:error, {:seq_conflict, seq}}`.
  """
  @spec insert_transition(String.t(), String.t(), integer(), map(), String.t() | nil) ::
          :ok | {:error, term()}
  def insert_transition(node_id, graph_id, seq, record, evidence_ref) when is_integer(seq) do
    values = [
      node_id,
      graph_id,
      seq,
      record["from"],
      record["to"],
      record["event"],
      record["origin"],
      if(evidence_ref == "", do: nil, else: evidence_ref),
      record["at"],
      record["note"] || ""
    ]

    with {:ok, [node, _graph, seq_lit | _] = literals} <- lits(values),
         {:ok, existing} <-
           query(
             "SELECT from_state, to_state, event, evidence_ref, note FROM continuum_transitions " <>
               "WHERE node_id = #{node} AND seq = #{seq_lit}"
           ) do
      [_, _, _, from, to, event, _origin, evidence, _at, note] = values

      cond do
        existing == [] ->
          exec(
            "INSERT INTO continuum_transitions (node_id, graph_id, seq, from_state, to_state, event, origin_state, evidence_ref, at, note) " <>
              "VALUES (#{Enum.join(literals, ", ")})"
          )

        [from, to, event, evidence, note] in existing ->
          :ok

        true ->
          {:error, {:seq_conflict, seq}}
      end
    end
  end

  def insert_transition(_node_id, _graph_id, _seq, _record, _evidence_ref),
    do: {:error, :invalid_input}

  @doc """
  Persist the node's snapshot (delete + insert, as the reference
  driver): a cache of the machine state, reproducible by replay —
  never the truth (SPEC §4.4).
  """
  @spec upsert_snapshot(String.t(), String.t(), map()) :: :ok | {:error, term()}
  def upsert_snapshot(node_id, graph_id, machine) do
    context = machine["context"]
    snapshot = machine |> Continuum.Machine.persisted_snapshot() |> Jason.encode!()

    values = [
      node_id,
      graph_id,
      machine["state"],
      context["gateQuestion"] || "",
      context["holdReason"] || "",
      context["holdOrigin"] || "",
      snapshot,
      Continuum.kernel_version() <> "/" <> Continuum.machine_version(),
      Continuum.iso_now()
    ]

    with {:ok, [node | _] = literals} <- lits(values),
         :ok <- exec("DELETE FROM continuum_snapshots WHERE node_id = #{node}") do
      exec(
        "INSERT INTO continuum_snapshots (node_id, graph_id, state, gate_question, hold_reason, hold_origin, snapshot, kernel_version, saved_at) " <>
          "VALUES (#{Enum.join(literals, ", ")})"
      )
    end
  end

  @doc "The persisted snapshot map for a node: `{:ok, map} | :none | {:error, _}`."
  @spec fetch_snapshot(String.t()) :: {:ok, map()} | :none | {:error, term()}
  def fetch_snapshot(node_id) do
    case fetch_snapshot_row(node_id) do
      {:ok, {_state, snapshot}} -> {:ok, snapshot}
      other -> other
    end
  end

  @doc "`{:ok, {state_column, snapshot_map}} | :none | {:error, _}`."
  @spec fetch_snapshot_row(String.t()) :: {:ok, {String.t(), map()}} | :none | {:error, term()}
  def fetch_snapshot_row(node_id) do
    if enabled?() do
      with {:ok, node} <- lit(node_id),
           {:ok, [[state, raw] | _]} <-
             query("SELECT state, snapshot FROM continuum_snapshots WHERE node_id = #{node}") do
        case Jason.decode(raw) do
          {:ok, snapshot} -> {:ok, {state, snapshot}}
          {:error, _} -> {:error, :undecodable_snapshot}
        end
      else
        {:ok, []} -> :none
        {:error, _} = error -> error
      end
    else
      :none
    end
  end

  @doc "The node's ledger rows, in seq order, as maps."
  @spec transitions(String.t()) :: {:ok, [map()]} | {:error, term()}
  def transitions(node_id) do
    with {:ok, node} <- lit(node_id),
         {:ok, rows} <-
           query(
             "SELECT seq, from_state, to_state, event, origin_state, evidence_ref, at, note " <>
               "FROM continuum_transitions WHERE node_id = #{node} ORDER BY seq"
           ) do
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
    end
  end

  @doc "All node ids under a prefix, from transitions ∪ snapshots (the reconciler's node set)."
  @spec nodes_under_prefix(String.t()) :: {:ok, [String.t()]} | {:error, term()}
  def nodes_under_prefix(prefix) do
    with {:ok, like} <- lit(like_prefix(prefix)),
         {:ok, from_transitions} <-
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
  @spec held_gated(String.t()) :: {:ok, [map()]} | {:error, term()}
  def held_gated(prefix) do
    with {:ok, like} <- lit(like_prefix(prefix)),
         {:ok, rows} <-
           query(
             "SELECT node_id, state, gate_question, hold_reason, hold_origin FROM continuum_snapshots " <>
               "WHERE node_id LIKE #{like} AND state IN ('held', 'gated') ORDER BY node_id"
           ) do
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
    end
  end

  # ------------------------------------------------------------------
  # Receipt reads + the receipt check (Wave 5: the harness's layer-2
  # LAND guard and the desk's lead_receipt_check share this validator)

  @doc """
  One receipt row by id: `{:ok, map} | :none | {:error, _}`.
  """
  @spec fetch_receipt(String.t()) :: {:ok, map()} | :none | {:error, term()}
  def fetch_receipt(receipt_id) do
    if enabled?() do
      with {:ok, id} <- lit(receipt_id),
           {:ok, [row | _]} <-
             query(
               "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
                 "FROM continuum_receipts WHERE receipt_id = #{id}"
             ) do
        {:ok, receipt_row(row)}
      else
        {:ok, []} -> :none
        {:error, _} = error -> error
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
  `{:error, {:ledger_unavailable, reason}}` means no verdict was
  reached.
  """
  @spec receipt_check(term()) :: {:ok, map()} | {:error, term()}
  def receipt_check(ref) when is_binary(ref) do
    case lookup_evidence(ref) do
      {:ok, receipt_id} ->
        case fetch_receipt(receipt_id) do
          {:ok, %{"tool" => tool, "outcome" => outcome} = receipt}
          when is_binary(tool) and tool != "" and is_binary(outcome) and outcome != "" ->
            {:ok, receipt}

          {:ok, _} ->
            {:error, "receipt fails validation: tool/outcome missing"}

          :none ->
            {:error, "receipt row vanished after resolve"}

          {:error, reason} ->
            {:error, {:ledger_unavailable, reason}}
        end

      :unresolvable ->
        {:error, "evidence ref does not resolve"}

      {:error, reason} ->
        {:error, {:ledger_unavailable, reason}}
    end
  end

  def receipt_check(_), do: {:error, "evidence ref does not resolve"}

  @doc "The newest receipt of one tool under a correlation."
  @spec latest_receipt(String.t(), String.t()) :: {:ok, map()} | :none | {:error, term()}
  def latest_receipt(correlation, tool) do
    with {:ok, [correlation_lit, tool_lit]} <- lits([correlation, tool]),
         {:ok, rows} <-
           select_receipts(
             "WHERE correlation_id = #{correlation_lit} AND tool = #{tool_lit} ORDER BY ts DESC",
             "1"
           ) do
      case rows do
        [receipt | _] -> {:ok, receipt}
        [] -> :none
      end
    end
  end

  @doc "Receipts under one correlation, newest first."
  @spec receipts_for_correlation(String.t(), integer()) :: {:ok, [map()]} | {:error, term()}
  def receipts_for_correlation(correlation, limit \\ 100)

  def receipts_for_correlation(correlation, limit) when is_integer(limit) and limit >= 0 do
    with {:ok, [correlation_lit, limit_lit]} <- lits([correlation, limit]) do
      select_receipts("WHERE correlation_id = #{correlation_lit} ORDER BY ts DESC", limit_lit)
    end
  end

  def receipts_for_correlation(_correlation, _limit), do: {:error, :invalid_input}

  @doc """
  The receipts one tool filed under a correlation, newest first. `limit`
  counts that tool's rows only, so other tools' receipts cannot push them
  out of the window.
  """
  @spec receipts_for_tool(String.t(), String.t(), pos_integer()) ::
          {:ok, [map()]} | {:error, term()}
  def receipts_for_tool(correlation, tool, limit) when is_integer(limit) and limit > 0 do
    with {:ok, [correlation_lit, tool_lit, limit_lit]} <- lits([correlation, tool, limit]) do
      select_receipts(
        "WHERE correlation_id = #{correlation_lit} AND tool = #{tool_lit} ORDER BY ts DESC",
        limit_lit
      )
    end
  end

  def receipts_for_tool(_correlation, _tool, _limit), do: {:error, :invalid_input}

  @doc "Receipts of `correlation` with an id after `after_id`, in id order (keyset paging)."
  @spec receipts_after(String.t(), String.t(), pos_integer()) ::
          {:ok, [map()]} | {:error, term()}
  def receipts_after(correlation, after_id, limit) when is_integer(limit) and limit > 0 do
    with {:ok, [correlation_lit, after_lit, limit_lit]} <- lits([correlation, after_id, limit]) do
      select_receipts(
        "WHERE correlation_id = #{correlation_lit} AND receipt_id > #{after_lit} " <>
          "ORDER BY receipt_id",
        limit_lit
      )
    end
  end

  @doc """
  The distinct correlations, after `after_correlation`, of receipts whose id
  starts with `prefix` (keyset paging).
  """
  @spec correlations_after(String.t(), String.t(), pos_integer()) ::
          {:ok, [String.t()]} | {:error, term()}
  def correlations_after(prefix, after_correlation, limit) when is_integer(limit) and limit > 0 do
    with {:ok, [like, after_lit, limit_lit]} <-
           lits([like_prefix(prefix), after_correlation, limit]),
         {:ok, rows} <-
           query(
             "SELECT DISTINCT correlation_id FROM continuum_receipts " <>
               "WHERE receipt_id LIKE #{like} AND correlation_id > #{after_lit} " <>
               "ORDER BY correlation_id LIMIT #{limit_lit}"
           ) do
      {:ok, Enum.map(rows, fn [correlation] -> correlation end)}
    end
  end

  @doc """
  The newest receipts whose id starts with `prefix` (the K13
  telemetry read-back path: prefix "tele-").
  """
  @spec recent_receipts_by_prefix(String.Chars.t(), integer()) ::
          {:ok, [map()]} | {:error, term()}
  def recent_receipts_by_prefix(prefix, limit \\ 50)

  def recent_receipts_by_prefix(prefix, limit) when is_integer(limit) and limit >= 0 do
    with {:ok, [like, limit_lit]} <- lits([like_prefix(to_string(prefix)), limit]) do
      select_receipts("WHERE receipt_id LIKE #{like} ORDER BY ts DESC", limit_lit)
    end
  end

  def recent_receipts_by_prefix(_prefix, _limit), do: {:error, :invalid_input}

  @doc "The newest receipts."
  @spec recent_receipts(integer()) :: {:ok, [map()]} | {:error, term()}
  def recent_receipts(limit \\ 50)

  def recent_receipts(limit) when is_integer(limit) and limit >= 0 do
    with {:ok, limit_lit} <- lit(limit) do
      select_receipts("ORDER BY ts DESC", limit_lit)
    end
  end

  def recent_receipts(_limit), do: {:error, :invalid_input}

  # `clause` is a constant or holds only `lit/1` output; `limit_lit` is one.
  defp select_receipts(clause, limit_lit) do
    case query(
           "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
             "FROM continuum_receipts #{clause} LIMIT #{limit_lit}"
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
  @spec graphs() :: {:ok, [map()]} | {:error, term()}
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

  # ------------------------------------------------------------------
  # Graph retirements (owner dispositions)

  @retirement_ddl """
  CREATE TABLE IF NOT EXISTS continuum_graph_retirements (
      graph_id   VARCHAR NOT NULL,
      retired_at VARCHAR,
      authority  VARCHAR,
      note       VARCHAR
  )
  """

  @doc "The retirement journal's DDL (additive only — the kernel schema rule)."
  def retirement_ddl, do: @retirement_ddl

  @doc "Create the retirement journal if absent (idempotent)."
  @spec ensure_retirement_table() :: :ok | {:error, term()}
  def ensure_retirement_table, do: exec(@retirement_ddl)

  @doc """
  Record a graph's retirement: an append-only disposition row naming
  the authority (the ruling that ordered it). History is never deleted
  or rewritten — the graph's transitions and snapshots stay exactly as
  they are; the row changes only the graph's disposition.

  Idempotent in effect: an already-retired graph returns
  `{:ok, existing}` and writes nothing. Databend gives this journal no
  uniqueness constraint, so two writers racing the same graph could
  journal two rows; readers take the earliest row per graph as the
  disposition, so a duplicate row changes nothing (see
  `graph_retirements/0`).

  Trust boundary: the authority is an audit citation, not an
  authentication factor. This write path is operator-plane only — it
  runs where the ledger's own credentials live, the same trust domain
  as every other ledger writer — and no tool surface exposes it.
  """
  @spec retire_graph(String.t(), String.t(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def retire_graph(graph_id, authority, note \\ "") do
    authority = if is_binary(authority), do: String.trim(authority), else: authority
    note = if is_nil(note), do: "", else: note

    cond do
      not Continuum.valid_graph_id?(graph_id) ->
        {:error, :invalid_input}

      not (is_binary(authority) and authority != "") ->
        {:error, :invalid_input}

      not is_binary(note) ->
        {:error, :invalid_input}

      true ->
        with :ok <- ensure_retirement_table(),
             {:ok, existing} <- graph_retirements() do
          case Enum.find(existing, &(&1["graph_id"] == graph_id)) do
            %{} = row ->
              {:ok, row}

            nil ->
              row = %{
                "graph_id" => graph_id,
                "retired_at" => Continuum.iso_now(),
                "authority" => authority,
                "note" => note
              }

              values = [row["graph_id"], row["retired_at"], row["authority"], row["note"]]

              with {:ok, literals} <- lits(values) do
                case exec(
                       "INSERT INTO continuum_graph_retirements (graph_id, retired_at, authority, note) " <>
                         "VALUES (#{Enum.join(literals, ", ")})"
                     ) do
                  :ok -> {:ok, row}
                  {:error, _} = error -> error
                end
              end
          end
        end
    end
  end

  @doc """
  Every recorded graph retirement — one row per graph, the earliest
  journaled (`{:ok, []}` until the first).
  """
  @spec graph_retirements() :: {:ok, [map()]} | {:error, term()}
  def graph_retirements do
    if enabled?() do
      case query(
             "SELECT graph_id, retired_at, authority, note FROM continuum_graph_retirements " <>
               "ORDER BY graph_id, retired_at"
           ) do
        {:ok, rows} ->
          {:ok,
           rows
           |> Enum.map(fn [graph_id, retired_at, authority, note] ->
             %{
               "graph_id" => graph_id,
               "retired_at" => retired_at,
               "authority" => authority,
               "note" => note
             }
           end)
           |> Enum.uniq_by(& &1["graph_id"])}

        {:error, reason} ->
          if no_such_table?(reason), do: {:ok, []}, else: {:error, reason}
      end
    else
      {:ok, []}
    end
  end

  @doc "The ids of graphs with a recorded retirement."
  @spec retired_graph_ids() :: {:ok, [String.t()]} | {:error, term()}
  def retired_graph_ids do
    case graph_retirements() do
      {:ok, rows} -> {:ok, Enum.map(rows, & &1["graph_id"])}
      {:error, _} = error -> error
    end
  end

  # Before the first retirement is recorded the journal table does not
  # exist; that is "no retirements", not an outage. The match names
  # this table specifically, so a missing database or schema — whose
  # error names that instead — still surfaces as an error.
  defp no_such_table?(reason) when is_binary(reason),
    do:
      String.contains?(reason, "continuum_graph_retirements") and
        String.contains?(reason, "does not exist")

  defp no_such_table?(_reason), do: false

  @doc "Ledger table counts — the durable journal's shape."
  @spec counts() :: {:ok, map()} | {:error, term()}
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
