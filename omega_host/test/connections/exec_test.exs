defmodule OmegaHost.Connections.ExecTest do
  @moduledoc """
  Pins the positional-parameter contract of `Exec.shell/3`: `:args`
  values arrive as `"$1"`, `"$2"`, ... and nothing shifts for callers
  that pass no `:args`. `$0` is `sh` — exactly as it is for any
  `sh -c` invocation — so a script written for the pre-`:args` form
  reads the same `$0` and the same (empty) `$1` it always did.
  """

  use ExUnit.Case, async: true

  alias OmegaHost.Connections.Exec

  test "without :args, $0 is sh and $1 is empty, as for any sh -c call" do
    assert {:ok, "sh||\n"} =
             Exec.shell(~S(printf '%s|%s|\n' "$0" "$1"), 10)
  end

  test ":args values arrive in order as $1, $2, with $0 still sh" do
    assert {:ok, "sh|one|two\n"} =
             Exec.shell(~S(printf '%s|%s|%s\n' "$0" "$1" "$2"), 10,
               args: ["one", "two"]
             )
  end

  test ":args values are data, never parsed by the shell" do
    payload = "$(printf PWNED); `printf PWNED`"

    assert {:ok, out} = Exec.shell(~S(printf '%s\n' "$1"), 10, args: [payload])
    assert out == payload <> "\n"
  end

  test "a failing script returns its exit code and output tail" do
    assert {:error, %{exit: 7, output: "boom"}} =
             Exec.shell("echo boom; exit 7", 10)
  end
end
