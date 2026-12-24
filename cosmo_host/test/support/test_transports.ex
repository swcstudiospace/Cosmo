defmodule CosmoHost.TestTransport do
  @moduledoc "A stub connection transport for tests: always reachable."
  def read, do: {:ok, %{"tool" => "stub", "reachable" => true}}
end

defmodule CosmoHost.TestFailTransport do
  @moduledoc "A stub connection transport for tests: always failing."
  def read, do: {:error, "stub failure: nothing there"}
end
