defmodule CosmoHost.Connections.AcosHelper do
  @moduledoc """
  The demand-estimate port (DESIGN §7, "Jungle Scout — optional
  later integration only"): a behaviour for BSR→sales demand
  estimates, with a null implementation that returns `unavailable`.

  Jungle Scout's AccuSales model is genuinely useful for demand
  scoring, but (a) its own accuracy figures carry a 15.9% median
  error with independent checks at 30–40%+ under 200 units/mo, and
  (b) the licence for embedding its estimates in a tool used beyond
  the subscriber's own business is **unverified** — an enterprise
  confirmation is required before any integration ships. So this
  port exists, nothing in W3–W6 depends on it, and the null
  implementation is the only one: a later, licence-confirmed
  Jungle Scout connection can fill it without touching callers.
  (Helium 10 is not integrated at all — MCP-only, Diamond-gated.)
  """

  @doc "A demand estimate for an ASIN, or `:unavailable`."
  @callback estimate(asin :: binary()) ::
              {:ok, %{required(binary()) => term()}} | {:ok, :unavailable} | {:error, term()}

  @doc "The active implementation (the null one until a licence-confirmed connection exists)."
  def implementation, do: __MODULE__.Null

  @doc "Delegate to the active implementation."
  def estimate(asin), do: implementation().estimate(asin)
end

defmodule CosmoHost.Connections.AcosHelper.Null do
  @moduledoc "The null demand-estimate implementation: always `unavailable`, by design (see the port)."
  @behaviour CosmoHost.Connections.AcosHelper

  @impl true
  def estimate(_asin), do: {:ok, :unavailable}
end
