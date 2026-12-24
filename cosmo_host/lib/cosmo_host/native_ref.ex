defmodule CosmoHost.NativeRef do
  @moduledoc """
  Pure-Elixir reference implementations for every `CosmoHost.Native` NIF
  (ADR-001 §2: every NIF ships with an Elixir reference implementation;
  parity row P16 runs the equivalence corpus against this module).
  """

  @doc "Round-trip: returns the term unchanged."
  def echo(term), do: term

  @doc "SHA-256 of a binary, lowercase hex."
  def hash(binary) when is_binary(binary) do
    :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
  end

  @doc "Fibonacci, iterative — the same function `slow_fib/1` computes slowly."
  def slow_fib(n) when is_integer(n) and n >= 0 and n <= 45 do
    fib_iter(n, 0, 1)
  end

  defp fib_iter(0, a, _b), do: a
  defp fib_iter(n, a, b), do: fib_iter(n - 1, b, a + b)
end
