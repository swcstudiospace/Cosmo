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
  @max_name 128

  @doc "The largest input content or model text the host keeps."
  @spec cap_input(binary()) :: String.t()
  def cap_input(content), do: cap(content, @max_input)

  @doc "The largest tool output the host keeps."
  @spec cap_result(binary()) :: String.t()
  def cap_result(content), do: cap(content, @max_result)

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
      # kernel only needs to know that there is some.
      body = body |> replace("content", "") |> replace("text", ".")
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

  defp replace(body, key, value) when is_map(body) do
    body
    |> Enum.map(fn
      {^key, _} -> {key, value}
      {k, v} -> {k, replace(v, key, value)}
    end)
    |> Map.new()
  end

  defp replace(list, key, value) when is_list(list),
    do: Enum.map(list, &replace(&1, key, value))

  defp replace(other, _key, _value), do: other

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
