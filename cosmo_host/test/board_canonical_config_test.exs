defmodule CosmoHost.BoardCanonicalConfigTest do
  # The environment is process-global.
  use ExUnit.Case, async: false

  @env "COSMO_BOARD_CANONICAL"
  @runtime Path.expand("../config/runtime.exs", __DIR__)

  setup do
    previous = System.get_env(@env)

    on_exit(fn ->
      if previous, do: System.put_env(@env, previous), else: System.delete_env(@env)
    end)
  end

  defp configured(value) do
    if value, do: System.put_env(@env, value), else: System.delete_env(@env)

    @runtime
    |> Config.Reader.read!(env: :dev)
    |> get_in([:cosmo_host, CosmoHost.Board, :canonical])
  end

  test "COSMO_BOARD_CANONICAL names the side that owns the board" do
    assert configured("host") == :host
    assert configured("space") == :space
    assert configured(nil) == nil
  end

  test "any other value stops the boot" do
    assert_raise RuntimeError, ~r/#{@env}/, fn -> configured("hots") end
  end
end
