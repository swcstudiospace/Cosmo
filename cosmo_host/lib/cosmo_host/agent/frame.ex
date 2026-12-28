defmodule CosmoHost.Agent.Frame do
  @moduledoc """
  The host side of the turn kernel's wire format (`kernel/docs/PROTOCOL.md`):
  event envelopes out, effect frames in.

  The kernel reads no content, so the host keeps what it stores within bounds
  and drops a payload from a frame that would pass the 1 MiB limit.
  """

  @max_frame 1_048_576
  @max_input 262_144
  @max_result 65_536
  @result_marker "\n[... truncated ...]"
  @max_name 128
  @max_args 65_536
  @max_arg_depth 16

  @doc "The largest input content or model text the host keeps."
  @spec cap_input(binary()) :: String.t()
  def cap_input(content), do: cap(content, @max_input)

  @doc """
  What the host keeps of a tool output: at most `result_cap/0` bytes, a cut one
  ending in `result_marker/0` (the delivery relation of `docs/verification.md`).
  """
  @spec cap_result(binary()) :: String.t()
  def cap_result(content) do
    content = String.replace_invalid(content)

    if byte_size(content) <= @max_result,
      do: content,
      else: cap(content, @max_result - byte_size(@result_marker)) <> @result_marker
  end

  @spec result_cap() :: pos_integer()
  def result_cap, do: @max_result

  @spec result_marker() :: String.t()
  def result_marker, do: @result_marker

  @doc """
  An id or tool name the protocol accepts: 1 to 128 bytes that JSON writes
  without a backslash. Anything else is replaced, an empty one by `fallback`.
  """
  @spec name(term(), String.t()) :: String.t()
  def name(value, fallback) when is_binary(value) do
    value = String.replace_invalid(value)

    case cap(String.replace(value, ~r/["\\\x00-\x1f]/, "_"), @max_name) do
      "" -> fallback
      name -> name
    end
  end

  def name(_value, fallback), do: fallback

  @doc "Encodes one event."
  @spec encode(non_neg_integer(), String.t(), String.t(), map()) ::
          {:ok, binary()} | {:error, :frame_too_large}
  def encode(seq, type, run_id, body) do
    payload = payload(seq, type, run_id, body)

    if byte_size(payload) <= @max_frame do
      {:ok, payload}
    else
      # Escaping can grow content sixfold. The host holds the real text; the
      # kernel only needs to know that there is some. Only the frame's own
      # prose fields are scrubbed: nested call args must reach the kernel
      # (and the tool) exactly as the model sent them.
      body = body |> scrub_top("content", "") |> scrub_top("text", ".")
      payload = payload(seq, type, run_id, body)

      if byte_size(payload) <= @max_frame,
        do: {:ok, payload},
        else: {:error, :frame_too_large}
    end
  end

  @doc "Decodes one effect frame into its type and body. Malformed frames decode to an error effect."
  @spec decode(binary()) :: {String.t(), map()}
  def decode(frame) when is_binary(frame) do
    case Jason.decode(frame) do
      {:ok, %{"type" => type, "body" => body}} when is_binary(type) and is_map(body) ->
        {type, body}

      _ ->
        {"error", %{"reason" => "malformed_frame"}}
    end
  rescue
    _ -> {"error", %{"reason" => "malformed_frame"}}
  end

  def decode(_frame), do: {"error", %{"reason" => "malformed_frame"}}

  defp payload(seq, type, run_id, body) do
    Jason.encode!(%{v: 1, seq: seq, type: type, run_id: run_id, body: body})
  end

  defp scrub_top(body, key, value) when is_map(body) do
    if Map.has_key?(body, key), do: Map.put(body, key, value), else: body
  end

  defp scrub_top(other, _key, _value), do: other

  @doc """
  Bounds model call args for journalling, broadcasting and tool execution:
  at most `#{65_536}` encoded bytes per call. String values and keys are
  truncated whole (never split mid-character), excess map entries and list
  elements are dropped, and non-JSON values become strings. A map that lost
  anything gains `"_truncated" => true`, and `CosmoHost.Agent.Tools.run/4` runs
  no tool but a read on it.
  """
  @spec cap_args(term()) :: map()
  def cap_args(args) do
    capped = cap_args(args, @max_args)

    if is_map(args) and capped != args and lossy?(args, capped),
      do: Map.put(capped, "_truncated", true),
      else: capped
  end

  # Atom keys or values that only changed their spelling lost nothing.
  defp lossy?(args, capped) do
    case Jason.encode(args) do
      {:ok, json} -> Jason.decode!(json) != capped
      {:error, _} -> true
    end
  end

  defp cap_args(_args, budget) when budget < 1024, do: %{}

  defp cap_args(args, budget) do
    {capped, _left} = cap_value(args, budget, 0)
    capped = if is_map(capped), do: capped, else: %{}

    case Jason.encode(capped) do
      # The margin is the room the truncation mark takes.
      {:ok, json} when byte_size(json) <= @max_args - 32 -> capped
      _ -> cap_args(args, div(budget, 2))
    end
  end

  defp cap_value(_value, budget, _depth) when budget <= 0, do: {nil, 0}

  defp cap_value(value, budget, _depth) when is_binary(value) do
    clean = String.replace_invalid(value)
    kept = if byte_size(clean) <= budget, do: clean, else: whole(binary_part(clean, 0, budget))
    {kept, budget - byte_size(kept)}
  end

  defp cap_value(value, budget, _depth)
       when is_number(value) or is_boolean(value) or is_nil(value) do
    cost = byte_size(inspect(value))
    if budget >= cost, do: {value, budget - cost}, else: {nil, 0}
  end

  defp cap_value(value, budget, _depth) when is_atom(value),
    do: cap_value(Atom.to_string(value), budget, 0)

  defp cap_value(map, budget, depth) when is_map(map) do
    if depth > @max_arg_depth do
      {%{}, max(budget - 2, 0)}
    else
      entries =
        map
        |> Enum.map(fn {k, v} -> {cap_key(k), v} end)
        |> Enum.sort_by(&elem(&1, 0))

      Enum.reduce(entries, {%{}, budget}, fn {k, v}, {acc, remaining} ->
        key_cost = byte_size(k) + 6

        cond do
          remaining <= key_cost ->
            {acc, 0}

          true ->
            {capped, left} = cap_value(v, remaining - key_cost, depth + 1)
            {Map.put(acc, k, capped), left}
        end
      end)
    end
  end

  defp cap_value(list, budget, depth) when is_list(list) do
    if depth > @max_arg_depth do
      {[], max(budget - 2, 0)}
    else
      {rev, left} =
        Enum.reduce(list, {[], budget}, fn item, {acc, remaining} ->
          cond do
            remaining <= 1 ->
              {acc, 0}

            true ->
              {capped, left} = cap_value(item, remaining - 2, depth + 1)
              {[capped | acc], left}
          end
        end)

      {Enum.reverse(rev), left}
    end
  end

  defp cap_value(value, budget, _depth),
    do:
      cap_value(
        value |> inspect(limit: 20, printable_limit: 500) |> String.slice(0, 1_000),
        budget,
        0
      )

  defp cap_key(key) when is_binary(key), do: cap(String.replace_invalid(key), @max_name)
  defp cap_key(key) when is_atom(key), do: cap_key(Atom.to_string(key))
  defp cap_key(key), do: cap_key(inspect(key, limit: 5, printable_limit: 200))

  defp cap(content, max) do
    content = String.replace_invalid(content)

    if byte_size(content) <= max,
      do: content,
      else: whole(binary_part(content, 0, max))
  end

  # A cut may split the last character: at most three bytes go.
  defp whole(part) do
    if String.valid?(part), do: part, else: whole(binary_part(part, 0, byte_size(part) - 1))
  end
end
