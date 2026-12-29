defmodule CosmoHost.Storefront.Native.Margin do
  @moduledoc """
  Rustler binding over `native/storefront_margin` (DESIGN §2): the
  AU margin engine — cost stack, versioned fee tables, kill-rules,
  FX stress. Pure JSON in/out; see the crate docs for the request
  schema and the line-rounding convention.
  """

  use Rustler, otp_app: :cosmo_host, crate: "storefront_margin"

  @doc "Evaluate one margin request JSON document."
  @spec evaluate(binary()) :: binary()
  def evaluate(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "A paper-mode fees estimate from the versioned tables (JSON in/out)."
  @spec fees_estimate(binary()) :: binary()
  def fees_estimate(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The versioned AU fee tables as a JSON document."
  @spec fee_tables() :: binary()
  def fee_tables, do: :erlang.nif_error(:nif_not_loaded)
end
