defmodule CosmoHostWeb.HarnessController do
  @moduledoc """
  The harness surface of the host (Wave 5): the continuum operations
  (kernel vocabulary verbatim), the HITL relay's answer leg, the
  kept tools, skills-as-data reads, Swarm workpools, and the
  dispatch-wait surface — over the host's existing HTTP surface, the
  same surface Waves 3–4 proved against. No new channel to the
  owner is built here: a gate answer arrives at
  `POST /harness/gate-answer` exactly as an answer delivered through
  the session-provider seam dispatch surface (the
  `:agent_muse_session` channel) is consumed by the harness.
  """

  use CosmoHostWeb, :controller

  require Logger

  alias CosmoHost.{Dispatch, DispatchWait, Harness, KeptTools, SafeText, Skills, Workpool}

  # ------------------------------------------------------------------
  # Continuum operations

  def op(conn, %{"op" => op} = params) do
    # Principal comes only from the authenticated assign, never
    # params. Absent assign refuses 401 here: forwarding no opt
    # would let Harness default to "operator" (auth bypass, F-5).
    case principal_opts(conn) do
      {:ok, opts} -> do_op(conn, op, params, opts)
      :error -> conn |> put_status(401) |> json(%{ok: false, error: "unauthorized"})
    end
  end

  defp do_op(conn, op, params, opts) do
    result =
      case op do
        "propose" ->
          Harness.propose(
            params["graph_id"],
            params["node_name"],
            params["title"] || "",
            params["owner"] || "",
            opts
          )

        "activate" ->
          Harness.activate(params["node_id"], opts)

        "gate" ->
          Harness.gate(params["node_id"], params["question"] || "", opts)

        "hold" ->
          Harness.hold(params["node_id"], params["reason"] || "", opts)

        "block" ->
          Harness.block(params["node_id"], params["reason"] || "", opts)

        "resume" ->
          Harness.resume(params["node_id"], opts)

        "repropose" ->
          Harness.repropose(params["node_id"], params["note"] || "", opts)

        "land" ->
          Harness.land(params["node_id"], params["evidence_ref"], opts)

        "steer" ->
          Harness.steer_intent(params["node_id"], params["intent"] || "", opts)

        other ->
          {:error, "unknown continuum operation: #{other}"}
      end

    respond(conn, result)
  end

  def gate_answer(conn, %{"node_id" => node_id, "decision" => decision} = params) do
    case principal_opts(conn) do
      {:ok, opts} ->
        respond(conn, Harness.answer_gate(node_id, decision, params["note"] || "", opts))

      :error ->
        conn |> put_status(401) |> json(%{ok: false, error: "unauthorized"})
    end
  end

  # Absent or invalid assign is :error (caller refuses 401, F-5/F-9):
  # forwarding no opt would let Harness default to "operator", and a
  # present-but-nil assign must not bypass that. Only a non-empty
  # binary or a non-nil/non-boolean atom principal is forwarded.
  defp principal_opts(conn) do
    case Map.fetch(conn.assigns, :principal) do
      {:ok, principal} when is_binary(principal) and principal != "" ->
        {:ok, [principal: principal]}

      {:ok, principal}
      when is_atom(principal) and not is_nil(principal) and not is_boolean(principal) ->
        {:ok, [principal: principal]}

      _ ->
        :error
    end
  end

  def graphs(conn, _params) do
    respond(conn, Harness.graphs())
  end

  def node(conn, %{"node_id" => node_id}) do
    respond(conn, Harness.node(node_id))
  end

  def receipts(conn, %{"prefix" => prefix} = params) do
    with {:ok, limit} <- parse_limit(Map.get(params, "limit", "50")),
         {:ok, rows} <- CosmoHost.Continuum.Ledger.recent_receipts_by_prefix(prefix, limit) do
      json(conn, %{"ok" => true, "result" => rows})
    else
      :invalid_limit ->
        conn
        |> put_status(400)
        |> json(%{"ok" => false, "error" => "limit must be an integer from 1 to 500"})

      {:error, reason} ->
        json(conn, %{"ok" => false, "error" => SafeText.reason(reason)})
    end
  end

  def receipts(conn, %{"correlation" => correlation}) do
    respond(conn, Harness.receipts(correlation))
  end

  def health(conn, _params) do
    json(conn, Harness.health())
  end

  # ------------------------------------------------------------------
  # Work orders

  def dispatches(conn, _params), do: dispatch_result(conn, Dispatch.list())

  def cancel_dispatch(conn, %{"id" => id} = params) do
    case principal_opts(conn) do
      {:ok, _opts} ->
        reason =
          case params["reason"] do
            text when is_binary(text) and text != "" -> SafeText.reason(text)
            _ -> "cancelled by the operator"
          end

        dispatch_result(conn, Dispatch.cancel(id, reason))

      :error ->
        conn |> put_status(401) |> json(%{ok: false, error: "unauthorized"})
    end
  end

  defp dispatch_result(conn, {:ok, result}), do: json(conn, %{ok: true, result: result})

  defp dispatch_result(conn, {:error, reason}) do
    {status, message} =
      case reason do
        :not_found -> {404, "no such work order"}
        :terminal -> {409, "the work order is already over"}
        :ledger_disabled -> {503, "the continuum ledger is disabled"}
        other -> {422, SafeText.reason(other)}
      end

    conn |> put_status(status) |> json(%{ok: false, error: message})
  end

  # ------------------------------------------------------------------
  # Kept tools

  def tools(conn, _params) do
    json(conn, %{"tools" => KeptTools.tools()})
  end

  def run_tool(conn, %{"tool" => tool} = params) do
    # Kept-tool outputs are enveloped by the structured-output hook
    # in KeptTools.run/2 (W4) — this surface renders the envelope
    # itself, not the generic harness responder below, so no served
    # tool output escapes the envelope through this controller.
    case KeptTools.run(tool, params["args"] || %{}) do
      # jsonable/1 even for envelopes: a caller bypassing
      # KeptTools must not crash Jason on unshaped maps. A
      # non-envelope {:ok, value} is NOT wrapped unshaped: it
      # falls through to the unexpected-shape 500 below.
      {:ok, envelope} ->
        if KeptTools.ok_envelope?(envelope) do
          json(conn, KeptTools.jsonable(envelope))
        else
          # Generated near-budget envelopes re-walk bounded (see
          # ConnectorController) instead of 500ing on strict failure.
          # Walk once (F-30).
          {walked, truncated_flag} = KeptTools.jsonable_with_flag(envelope)

          # Render the walked value only when its xml twin
          # survived the shared-budget walk intact (== the
          # proven original): a sliced xml ("...", no </event>)
          # is malformed. Genuine near-budget envelopes (F-33,
          # see ConnectorController) whose xml was sliced fall
          # back to a small note envelope instead.
          cond do
            envelope_shaped?(envelope) and walked_envelope?(walked) and
                walked["xml"] == envelope["xml"] ->
              case render_stamped(walked, truncated_flag) do
                nil ->
                  conn
                  |> put_status(422)
                  |> json(%{
                    "tool" => walked["tool"],
                    ok: false,
                    error: "tool output exceeded the response size budget and was truncated"
                  })

                stamped ->
                  json(conn, stamped)
              end

            envelope_shaped?(envelope) ->
              # Keep the walked result (F-11): re-render xml from
              # it; explicit 422 if even that cannot render.
              # Stamp first (F-9) so xml carries truncated too.
              case render_stamped(walked, true) do
                nil ->
                  conn
                  |> put_status(422)
                  |> json(%{
                    "tool" => walked["tool"],
                    ok: false,
                    error: "tool output exceeded the response size budget and was truncated"
                  })

                refreshed ->
                  json(conn, refreshed)
              end

            true ->
              Logger.warning(
                "harness: unexpected KeptTools result shape: #{SafeText.bounded_inspect({:ok, envelope})}"
              )

              conn
              |> put_status(500)
              |> json(%{ok: false, error: "tool error: unexpected result shape"})
          end
        end

      {:error, %{} = envelope} ->
        if KeptTools.error_envelope?(envelope) do
          conn |> put_status(422) |> json(KeptTools.jsonable(envelope))
        else
          conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(envelope)})
        end

      {:error, reason} ->
        conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(reason)})
    end
  end

  defp envelope_shaped?(%{"tool" => tool, "ok" => true, "result" => result, "xml" => xml} = e)
       when is_binary(tool) and is_binary(xml) and is_map(result) do
    map_size(e) == 4 and
      CosmoHost.Dispatch.tool_envelope_xml?(xml, tool, Map.delete(e, "xml"))
  end

  defp envelope_shaped?(_other), do: false

  # Shape only (keys/types): the walked value is bounded and
  # JSON-safe by construction, so strict ok_envelope?/1 byte
  # accounting must not be re-applied to it (F-33).
  defp walked_envelope?(%{"tool" => tool, "ok" => true, "result" => result, "xml" => xml} = e)
       when is_binary(tool) and is_binary(xml) and is_map(result),
       do: map_size(e) == 4

  defp walked_envelope?(_other), do: false

  # Re-render xml from the walked payload (F-11): keeps the
  # walked result, never replaces it with a generic note.
  defp refreshed_envelope(%{"tool" => tool} = walked) when is_binary(tool) do
    case CosmoHost.Dispatch.xml_tool_envelope(tool, Map.delete(walked, "xml")) do
      {:ok, xml} -> Map.put(walked, "xml", xml)
      _other -> nil
    end
  end

  defp refreshed_envelope(_other), do: nil

  # Stamp truncated into result BEFORE rendering xml (F-9), so
  # JSON and XML twins represent the same value.
  defp render_stamped(walked, true), do: walked |> stamp_truncated(true) |> refreshed_envelope()
  defp render_stamped(walked, _flag), do: walked

  defp stamp_truncated(%{"result" => result} = walked, true) when is_map(result) do
    Map.put(walked, "result", Map.put(result, "truncated", true))
  end

  defp stamp_truncated(walked, _flag), do: walked

  # ------------------------------------------------------------------
  # Skills as data

  def skills(conn, _params) do
    case Skills.counts() do
      {:ok, counts} ->
        {:ok, entries} = Skills.list()
        json(conn, %{"counts" => counts, "entries" => entries})

      {:error, reason} ->
        conn |> put_status(422) |> json(%{error: SafeText.reason(reason)})
    end
  end

  def skill(conn, %{"name" => name}) do
    name = if is_list(name), do: Enum.join(name, "/"), else: name

    case Skills.read(name) do
      {:ok, %{"entry" => entry, "content" => content}} ->
        json(conn, %{
          name: entry["name"],
          pack: entry["pack"],
          sha256_manifest: entry["sha256"],
          sha256_served: Skills.sha256(content),
          bytes: byte_size(content),
          content: content
        })

      {:error, reason} ->
        conn |> put_status(404) |> json(%{error: SafeText.reason(reason)})
    end
  end

  # ------------------------------------------------------------------
  # Workpools

  def workpool_open(conn, %{"manifest" => manifest}) do
    respond(conn, Workpool.open_pool(manifest))
  end

  def workpool_claim(conn, %{"manifest" => manifest, "binding" => binding}) do
    respond(conn, Workpool.claim(manifest, binding))
  end

  def workpool_block(conn, %{"manifest" => manifest, "binding" => binding} = params) do
    respond(conn, Workpool.block(manifest, binding, params["reason"] || "blocked by omega-host"))
  end

  def workpool_release(conn, %{"manifest" => manifest, "binding" => binding} = params) do
    respond(
      conn,
      Workpool.release(manifest, binding, params["reason"] || "released by omega-host")
    )
  end

  def workpool_complete(conn, %{"manifest" => manifest, "binding" => binding, "result" => result}) do
    respond(conn, Workpool.complete(manifest, binding, result))
  end

  # ------------------------------------------------------------------
  # Dispatch-wait

  def dispatch_wait(conn, %{"prompt" => prompt} = params) do
    case CosmoHost.SessionProvider.resolve_provider(params["provider"]) do
      {:ok, :muse} ->
        opts = [
          window_ms: parse_window(params["window_ms"]),
          title: params["title"] || "omega-host W5 dispatch-wait hello"
        ]

        respond(conn, DispatchWait.start_wait(prompt, opts))

      {:ok, provider} ->
        opts = [
          window_ms: parse_window(params["window_ms"]),
          title: params["title"] || "omega-host W5 dispatch-wait hello",
          provider: provider
        ]

        respond(conn, DispatchWait.start_wait(prompt, opts))

      {:error, {:unknown_provider, bad}} ->
        conn |> put_status(400) |> json(%{error: "unknown provider: #{inspect(bad)}"})
    end
  end

  def dispatch_wait_status(conn, %{"node_id" => node_id}) do
    case DispatchWait.status(node_id) do
      nil -> conn |> put_status(404) |> json(%{error: "no such wait: #{node_id}"})
      wait -> json(conn, wait)
    end
  end

  # A form-encoded request sends digits as a string; anything else is left for
  # DispatchWait to refuse. Floats are refused on purpose: a float wait was
  # skipped on rebuild and could never expire.
  defp parse_window(nil), do: 600_000

  defp parse_window(value) when is_binary(value) do
    case Integer.parse(value) do
      {ms, ""} -> ms
      _ -> value
    end
  end

  defp parse_window(value), do: value

  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {limit, ""} when limit in 1..500 -> {:ok, limit}
      _ -> :invalid_limit
    end
  end

  defp parse_limit(_), do: :invalid_limit

  # ------------------------------------------------------------------
  # Result presentation: harness results are {:ok, map} |
  # {:refused, why} | {:error, reason}; JSON gets them faithfully.

  defp respond(conn, {:ok, value}) do
    json(conn, %{ok: true, result: present(value)})
  end

  defp respond(conn, {:refused, why}) do
    conn |> put_status(422) |> json(%{ok: false, refused: safe_error(why)})
  end

  defp respond(conn, {:error, reason}) do
    conn |> put_status(422) |> json(%{ok: false, error: safe_error(reason)})
  end

  # Pre-W4 compat for non-tool harness callers: any other result
  # shape (bare maps, etc.) renders as ok:true with present/1 —
  # succeeding internally must not fail at this HTTP surface.
  # Kept-tool outputs do not reach here (run_tool/2 above keeps
  # the enveloped-or-500 invariant for tools).
  defp respond(conn, other) do
    json(conn, %{ok: true, result: present(other)})
  end

  # Non-tool harness errors go through the same bounded/sanitized
  # SafeText.reason/1 as tool errors: present/1 (jsonable/1) left
  # invalid UTF-8 (Jason raise) and unbounded (600+ char) reasons
  # on this surface, contradicting the SafeText bounding goal.
  defp safe_error(reason), do: SafeText.reason(reason)

  # Pre-W4 presentation restored (F-5): structs are ordinary maps
  # including "__struct__" (%DateTime{} stays an object with its
  # fields, not an ISO string). Deliberately NOT
  # KeptTools.jsonable/1 — its struct/temporal conversion is the
  # tool-envelope shape only; non-tool harness wire shape is unchanged.
  @present_max_depth 100
  @present_max_nodes 100_000
  @present_max_bytes 16_000_000

  # F-16: depth alone does not bound total work (wide/shared-DAG
  # terms at depth <=100 expand fully). Thread node+byte budgets
  # like KeptTools.jsonable/1; exhausted subtrees collapse to "...".
  defp present(value) do
    {result, _nodes, _bytes} =
      present_bounded(value, 0, @present_max_nodes, @present_max_bytes)

    result
  end

  defp present_bounded(value, depth, nodes, bytes) when is_list(value) do
    if depth > @present_max_depth,
      do: {"...", nodes, bytes},
      else: present_list_bounded(value, depth, nodes - 1, bytes)
  end

  defp present_bounded(_value, depth, nodes, bytes) when depth > @present_max_depth,
    do: {"...", nodes, bytes}

  defp present_bounded(_value, _depth, nodes, bytes) when nodes <= 0,
    do: {"...", nodes, bytes}

  defp present_bounded(value, depth, nodes, bytes) when is_map(value) do
    # Drop a forged non-atom __struct__ (F-15) so its value never
    # materialises as a huge "__struct__" field; genuine structs
    # (atom module) keep pre-W4 shape.
    value =
      if Map.has_key?(value, :__struct__) and not is_atom(value[:__struct__]),
        do: Map.delete(value, :__struct__),
        else: value

    {entries, nodes, bytes} =
      Enum.reduce(value, {[], nodes - 1, bytes}, fn {k, v}, {acc, nodes, bytes} ->
        if nodes <= 0 do
          {acc, nodes, bytes}
        else
          {key, bytes} = present_key_bounded(k, bytes)
          {[{key, v} | acc], nodes - 1, bytes}
        end
      end)

    entries = Enum.reverse(entries)
    reserved = MapSet.new(entries, fn {k, _v} -> k end)

    Enum.reduce(entries, {%{}, nodes, bytes}, fn {k, v}, {acc, nodes, bytes} ->
      {bv, nodes, bytes} = present_bounded(v, depth + 1, nodes, bytes)
      {Map.put(acc, unique_present_key(acc, reserved, k), bv), nodes, bytes}
    end)
  end

  defp present_bounded(value, depth, nodes, bytes) when is_tuple(value),
    do: present_bounded(Tuple.to_list(value), depth + 1, nodes - 1, bytes)

  defp present_bounded(value, _depth, nodes, bytes)
       when is_atom(value) and not is_nil(value) and not is_boolean(value) do
    raw = Atom.to_string(value)
    take = min(byte_size(raw), max(bytes, 0))
    text = raw |> binary_part(0, take) |> SafeText.sanitize_binary()
    {text, nodes - 1, max(bytes - byte_size(text), 0)}
  end

  defp present_bounded(value, _depth, nodes, bytes) when is_binary(value) do
    take = min(byte_size(value), max(bytes, 0))
    text = value |> binary_part(0, take) |> SafeText.sanitize_binary()
    {text, nodes - 1, max(bytes - byte_size(text), 0)}
  end

  defp present_bounded(value, _depth, nodes, bytes) when is_integer(value) do
    if present_integer_over_budget?(value, bytes),
      do: {"...", nodes - 1, max(bytes - 3, 0)},
      else: {value, nodes - 1, max(bytes - byte_size(Integer.to_string(value)), 0)}
  end

  defp present_bounded(value, _depth, nodes, bytes) when is_float(value) do
    # Charge the exact encoded length (F-32): finite floats use
    # the same :short cost KeptTools charges (max ~24, not a fixed
    # 21); non-finite charge their inspect text. Over-budget
    # floats collapse like integers instead of emitting free.
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>

    if exp == 2047 do
      text = inspect(value)
      cost = byte_size(text)

      if cost > bytes,
        do: {"...", nodes - 1, max(bytes - 3, 0)},
        else: {text, nodes - 1, bytes - cost}
    else
      cost = byte_size(:erlang.float_to_binary(value, [:short]))

      if cost > bytes,
        do: {"...", nodes - 1, max(bytes - 3, 0)},
        else: {value, nodes - 1, bytes - cost}
    end
  end

  defp present_bounded(value, _depth, nodes, bytes) when is_boolean(value) or is_nil(value) do
    cost = if value == false, do: 5, else: 4

    if cost > bytes,
      do: {"...", nodes - 1, max(bytes - 3, 0)},
      else: {value, nodes - 1, bytes - cost}
  end

  defp present_bounded(value, _depth, nodes, bytes) do
    # Slice to the remaining byte budget like the binary/atom clauses
    # above (F-7): bounded_inspect/1 alone emits up to its cap per leaf
    # even after the budget is exhausted. Sanitize after slicing.
    raw = SafeText.bounded_inspect(value)
    take = min(byte_size(raw), max(bytes, 0))
    text = raw |> binary_part(0, take) |> SafeText.sanitize_binary()
    {text, nodes - 1, max(bytes - byte_size(text), 0)}
  end

  defp present_list_bounded([], _depth, nodes, bytes), do: {[], nodes, bytes}

  defp present_list_bounded(_rest, _depth, nodes, bytes) when nodes <= 0,
    do: {["..."], nodes, bytes}

  defp present_list_bounded([head | tail], depth, nodes, bytes) when is_list(tail) do
    {bv, nodes, bytes} = present_bounded(head, depth + 1, nodes, bytes)
    {rest, nodes, bytes} = present_list_bounded(tail, depth, nodes, bytes)
    {[bv | rest], nodes, bytes}
  end

  defp present_list_bounded([head | _tail], depth, nodes, bytes) do
    {bv, nodes, bytes} = present_bounded(head, depth + 1, nodes, bytes)
    {[bv, "..."], nodes, bytes}
  end

  defp present_integer_over_budget?(term, budget) do
    budget <= 0 or div(present_integer_bit_length(abs(term)) * 30103, 100_000) > budget
  end

  # O(size): one C-level binary_encode_unsigned pass, then the
  # leading byte — never repeated 20-bit bsr copies of a huge bignum.
  defp present_integer_bit_length(0), do: 1

  defp present_integer_bit_length(n) do
    bin = :binary.encode_unsigned(n)
    <<first::8, _rest::binary>> = bin
    (byte_size(bin) - 1) * 8 + present_small_bit_length(first)
  end

  defp present_small_bit_length(0), do: 1
  defp present_small_bit_length(n), do: present_small_bit_length(n, 0)
  defp present_small_bit_length(0, acc), do: acc
  defp present_small_bit_length(n, acc), do: present_small_bit_length(Bitwise.bsr(n, 1), acc + 1)

  # Keys are sliced to the remaining byte budget BEFORE any
  # sanitize/List.to_string copy (F-8): a huge charlist/binary key
  # must not materialise unbounded bytes before charging. Charlist
  # scan is capped at 5_000 codepoints (as KeptTools/Dispatch) and
  # at the remaining byte budget; beyond either, only the bounded
  # prefix (valid charlist) or bounded_inspect fallback is built.
  @present_charlist_max 5_000

  defp present_key_bounded(key, bytes) when is_binary(key), do: bounded_key_text(key, bytes)
  defp present_key_bounded(nil, bytes), do: {"", max(bytes, 0)}

  defp present_key_bounded(key, bytes) when is_atom(key),
    do: bounded_key_text(Atom.to_string(key), bytes)

  defp present_key_bounded(key, bytes) when is_list(key) do
    limit = min(@present_charlist_max, max(bytes, 0))

    case bounded_charlist_prefix(key, limit, []) do
      {:ok, cps} -> bounded_key_text(List.to_string(cps), bytes)
      :not_charlist -> bounded_key_text(SafeText.bounded_inspect(key), bytes)
    end
  end

  defp present_key_bounded(key, bytes), do: bounded_key_text(SafeText.bounded_inspect(key), bytes)

  defp bounded_key_text(raw, bytes) do
    take = min(byte_size(raw), max(bytes, 0))
    text = raw |> binary_part(0, take) |> SafeText.sanitize_binary()
    {text, max(bytes - byte_size(text), 0)}
  end

  # Walks at most `limit` elements; returns accumulated prefix on
  # budget/cap exhaustion (caller slices to the same budget) or
  # :not_charlist on any invalid/improper element seen first.
  defp bounded_charlist_prefix([], _limit, acc), do: {:ok, Enum.reverse(acc)}

  defp bounded_charlist_prefix([cp | _tail], 0, acc) when is_integer(cp),
    do: {:ok, Enum.reverse(acc)}

  defp bounded_charlist_prefix([cp | tail], limit, acc)
       when is_integer(cp) and cp >= 0 and cp <= 0x10FFFF and cp not in 0xD800..0xDFFF and
              is_list(tail),
       do: bounded_charlist_prefix(tail, limit - 1, [cp | acc])

  defp bounded_charlist_prefix(_other, _limit, _acc), do: :not_charlist

  defp unique_present_key(acc, reserved, key), do: unique_present_key(acc, reserved, key, 1)

  defp unique_present_key(acc, reserved, key, 1) do
    if Map.has_key?(acc, key), do: unique_present_key(acc, reserved, key, 2), else: key
  end

  defp unique_present_key(acc, reserved, key, n) do
    candidate = key <> "#" <> Integer.to_string(n)

    if Map.has_key?(acc, candidate) or MapSet.member?(reserved, candidate),
      do: unique_present_key(acc, reserved, key, n + 1),
      else: candidate
  end
end
