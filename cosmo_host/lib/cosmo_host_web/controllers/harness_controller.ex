defmodule CosmoHostWeb.HarnessController do
  @moduledoc """
  The harness surface of the host (Wave 5): the continuum operations
  (kernel vocabulary verbatim), the HITL relay's answer leg, the
  kept tools, skills-as-data reads, Swarm workpools, and the
  dispatch-wait surface — over the host's existing HTTP surface, the
  same surface Waves 3–4 proved against. No new channel to the
  owner is built here: a gate answer arrives at
  `POST /harness/gate-answer` exactly as an answer delivered through
  the bridge/dispatch surface is consumed by the harness.
  """

  use CosmoHostWeb, :controller

  require Logger

  alias CosmoHost.{DispatchWait, Harness, KeptTools, SafeText, Skills, Workpool}

  # ------------------------------------------------------------------
  # Continuum operations

  def op(conn, %{"op" => op} = params) do
    opts = [principal: params["principal"] || "operator"]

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
    opts = [principal: params["principal"] || "operator"]
    respond(conn, Harness.answer_gate(node_id, decision, params["note"] || "", opts))
  end

  def graphs(conn, _params) do
    respond(conn, Harness.graphs())
  end

  def node(conn, %{"node_id" => node_id}) do
    respond(conn, Harness.node(node_id))
  end

  def receipts(conn, %{"prefix" => prefix} = params) do
    limit = String.to_integer(params["limit"] || "50")

    case CosmoHost.Continuum.Ledger.recent_receipts_by_prefix(prefix, limit) do
      {:ok, rows} -> json(conn, %{"ok" => true, "result" => rows})
      {:error, reason} -> json(conn, %{"ok" => false, "error" => SafeText.reason(reason)})
    end
  end

  def receipts(conn, %{"correlation" => correlation}) do
    respond(conn, Harness.receipts(correlation))
  end

  def health(conn, _params) do
    json(conn, Harness.health())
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
          Logger.warning("harness: unexpected KeptTools result shape: #{SafeText.bounded_inspect({:ok, envelope})}")
          conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
        end

      {:error, %{} = envelope} ->
        if KeptTools.error_envelope?(envelope) do
          conn |> put_status(422) |> json(KeptTools.jsonable(envelope))
        else
          conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(envelope)})
        end

      {:error, reason} ->
        conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(reason)})

      {:refused, why} ->
        conn |> put_status(422) |> json(%{ok: false, error: SafeText.reason(why)})

      other ->
        Logger.warning("harness: unexpected KeptTools result shape: #{SafeText.bounded_inspect(other)}")
        conn |> put_status(500) |> json(%{ok: false, error: "tool error: unexpected result shape"})
    end
  end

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
    opts = [
      window_ms: params["window_ms"] || 600_000,
      title: params["title"] || "omega-host W5 dispatch-wait hello"
    ]

    respond(conn, DispatchWait.start_wait(prompt, opts))
  end

  def dispatch_wait_status(conn, %{"node_id" => node_id}) do
    case DispatchWait.status(node_id) do
      nil -> conn |> put_status(404) |> json(%{error: "no such wait: #{node_id}"})
      wait -> json(conn, wait)
    end
  end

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

  # Bare :ok from harness operations is a success (mirrors
  # KeptTools.envelope/2's success shapes).
  defp respond(conn, :ok) do
    json(conn, %{ok: true, result: present(:ok)})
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

  defp present(value), do: present(value, 0)
  defp present(_value, depth) when depth > @present_max_depth, do: "..."

  # Collision-suffix sanitized keys (F-9, mirroring KeptTools
  # jsonable/1) so distinct keys collapsing to one string never
  # silently drop an entry in Map.new/2.
  defp present(value, depth) when is_map(value) do
    entries =
      Enum.map(value, fn {k, v} -> {present_key(k), present(v, depth + 1)} end)

    reserved = MapSet.new(entries, fn {k, _v} -> k end)

    Enum.reduce(entries, %{}, fn {k, v}, acc ->
      Map.put(acc, unique_present_key(acc, reserved, k), v)
    end)
  end

  defp present(value, depth) when is_list(value), do: Enum.map(value, &present(&1, depth + 1))

  defp present(value, depth) when is_tuple(value),
    do: value |> Tuple.to_list() |> present(depth + 1)

  defp present(value, _depth) when is_atom(value) and not is_nil(value) and not is_boolean(value),
    do: SafeText.sanitize_binary(Atom.to_string(value))

  defp present(value, _depth) when is_binary(value), do: SafeText.sanitize_binary(value)
  defp present(value, _depth) when is_integer(value), do: value

  defp present(value, _depth) when is_float(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>
    if exp == 2047, do: inspect(value), else: value
  end

  defp present(value, _depth) when is_boolean(value) or is_nil(value), do: value
  defp present(value, _depth), do: SafeText.bounded_inspect(value)

  defp present_key(key) when is_binary(key), do: SafeText.sanitize_binary(key)
  # Pre-W4 present/1 rendered keys via to_string/1 (nil -> ""), while
  # Atom.to_string(nil) is "nil"; nil keys keep the "" wire shape.
  defp present_key(nil), do: ""
  defp present_key(key) when is_atom(key), do: key |> Atom.to_string() |> SafeText.sanitize_binary()
  defp present_key(key), do: SafeText.bounded_inspect(key)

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
