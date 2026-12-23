defmodule OmegaHost.Connections.Supervisor do
  @moduledoc """
  The connections supervisor (Wave 4): one
  `OmegaHost.Connections.Client` per connection, `one_for_one` — a
  dead client is raised again by itself, its siblings untouched. When
  the connections are disabled by config (the test env), the
  supervisor starts with no children.
  """

  use Supervisor

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    children =
      if OmegaHost.Connections.enabled?() do
        Enum.map(OmegaHost.Connections.clients(), fn {name, transport} ->
          {OmegaHost.Connections.Client, {name, transport}}
        end)
      else
        []
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
