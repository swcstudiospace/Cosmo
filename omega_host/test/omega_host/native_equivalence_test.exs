defmodule OmegaHost.NativeEquivalenceTest do
  @moduledoc """
  P16 equivalence corpus (ADR-001 §2): every NIF function must return
  results identical to its Elixir reference implementation on the
  same inputs.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.{Native, NativeRef}

  @echo_corpus [
    42,
    -7,
    3.14,
    "hello",
    :an_atom,
    [1, 2, 3],
    {:tuple, 1, "two"},
    %{"k" => "v", "n" => [1, 2]},
    <<0, 1, 2, 255>>
  ]

  @hash_corpus [
    "",
    "omega",
    "Omega Prime — Session Provider hello",
    <<0, 1, 2, 255, 0, 0>>,
    String.duplicate("continuum-", 1_000)
  ]

  @fib_corpus [0, 1, 2, 3, 5, 10, 20, 30]

  test "echo/1 == reference on the corpus" do
    for input <- @echo_corpus do
      assert Native.echo(input) == NativeRef.echo(input),
             "echo mismatch for #{inspect(input)}"
    end
  end

  test "hash/1 == reference on the corpus" do
    for input <- @hash_corpus do
      assert Native.hash(input) == NativeRef.hash(input),
             "hash mismatch for input of #{byte_size(input)} bytes"
    end
  end

  test "slow_fib/1 == reference on the corpus" do
    for n <- @fib_corpus do
      assert Native.slow_fib(n) == NativeRef.slow_fib(n), "fib mismatch for n=#{n}"
    end
  end
end
