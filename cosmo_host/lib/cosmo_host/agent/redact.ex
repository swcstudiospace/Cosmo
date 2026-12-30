defmodule CosmoHost.Agent.Redact do
  @moduledoc """
  Masks secrets of a known shape in tool output (`native/cosmo_redact`).

  Every byte of a secret becomes `*` except line breaks, so length, byte
  offsets and line numbers are unchanged. Scrubbing twice changes nothing.
  """

  use Rustler, otp_app: :cosmo_host, crate: "cosmo_redact"

  @doc "`data` itself when nothing is masked. It need not be UTF-8."
  @spec scrub(binary()) :: binary()
  def scrub(_data), do: :erlang.nif_error(:nif_not_loaded)

  @secret_key ~r/token|secret|password|authorization|api_?key/i

  @doc """
  `scrub/1` over every binary of a term. The text under a key that names a
  secret is masked whole: its shape alone need not give it away.
  """
  @spec deep(term()) :: term()
  def deep(data) when is_binary(data), do: scrub(data)
  def deep([head | tail]), do: [deep(head) | deep(tail)]
  def deep(data) when is_tuple(data), do: data |> Tuple.to_list() |> deep() |> List.to_tuple()

  def deep(%{} = data) do
    :maps.map(fn key, value -> if secret?(key), do: mask(value), else: deep(value) end, data)
  end

  def deep(data), do: data

  defp secret?(key) when is_binary(key), do: key =~ @secret_key
  defp secret?(key) when is_atom(key), do: secret?(Atom.to_string(key))
  defp secret?(_key), do: false

  # Numbers stay: `max_turn_tokens` and its like are limits, not secrets.
  defp mask(value) when is_binary(value), do: String.duplicate("*", byte_size(value))
  defp mask([head | tail]), do: [mask(head) | mask(tail)]
  defp mask(%{} = value), do: :maps.map(fn _key, value -> mask(value) end, value)
  defp mask(value), do: value
end
