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

  alias CosmoHost.{DispatchWait, Harness, KeptTools, Skills, Workpool}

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
      {:error, reason} -> json(conn, %{"ok" => false, "error" => reason})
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
      {:ok, envelope} when is_map(envelope) ->
        json(conn, present(envelope))

      {:ok, value} ->
        json(conn, %{ok: true, result: present(value)})

      {:error, envelope} when is_map(envelope) ->
        conn |> put_status(422) |> json(present(envelope))

      {:error, reason} ->
        conn |> put_status(422) |> json(%{ok: false, error: safe_error(reason)})

      other ->
        Logger.warning("harness: unexpected KeptTools result shape: #{inspect(other)}")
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
        conn |> put_status(422) |> json(%{error: reason})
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
        conn |> put_status(404) |> json(%{error: reason})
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

  defp respond(conn, other) do
    json(conn, %{ok: true, result: present(other)})
  end

  defp safe_error(reason) when is_binary(reason),
    do: reason |> sanitize_binary() |> String.slice(0, 500)

  defp sanitize_binary(value) when is_binary(value) do
    if String.valid?(value), do: value, else: String.replace_invalid(value, "?")
  end
  defp safe_error(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp safe_error(reason) when is_tuple(reason) or is_list(reason) do
    if safe_reason_parts?(reason), do: inspect(reason) |> String.slice(0, 500), else: "tool error"
  end

  defp safe_error(_reason), do: "tool error"

  defp safe_reason_parts?(value) when is_binary(value) or is_atom(value) or is_integer(value), do: true
  defp safe_reason_parts?(value) when is_tuple(value), do: safe_reason_parts?(Tuple.to_list(value))
  defp safe_reason_parts?(value) when is_list(value), do: Enum.all?(value, &safe_reason_parts?/1)
  defp safe_reason_parts?(_value), do: false

  # Tuples and atoms are not JSON: walk the value into JSON shape.
  defp present(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp present(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp present(%Date{} = value), do: Date.to_iso8601(value)
  defp present(%Time{} = value), do: Time.to_iso8601(value)
  defp present(%_{} = value), do: value |> Map.from_struct() |> present()

  defp present(value) when is_map(value) do
    Map.new(value, fn {k, v} -> {present_key(k), present(v)} end)
  end

  defp present(value) when is_list(value), do: Enum.map(value, &present/1)
  defp present(value) when is_tuple(value), do: value |> Tuple.to_list() |> present()

  defp present(value) when is_atom(value) and not is_nil(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp present(value) when is_float(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>
    if exp == 2047, do: inspect(value), else: value
  end

  defp present(value)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value),
       do: inspect(value)

  defp present(value) when is_binary(value), do: sanitize_binary(value)

  defp present(value) when is_integer(value) or is_boolean(value) or is_nil(value),
    do: value

  defp present(value), do: inspect(value)

  defp present_key(key) when is_binary(key), do: sanitize_binary(key)
  defp present_key(key) when is_atom(key), do: to_string(key)

  defp present_key(key) do
    to_string(key)
  rescue
    Protocol.UndefinedError -> inspect(key)
  end
end
