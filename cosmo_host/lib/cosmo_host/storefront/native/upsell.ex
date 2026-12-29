defmodule CosmoHost.Storefront.Native.Upsell do
  @moduledoc """
  Rustler binding over `native/storefront_upsell` (DESIGN §10):
  per-mechanic forecast maths, the bundle cannibalisation split and
  the promotion-overlap stacking guard. The planner plans; nothing
  here applies anything.
  """

  use Rustler, otp_app: :cosmo_host, crate: "storefront_upsell"

  @doc "Subscribe & Save forecast (JSON in/out)."
  @spec sns_forecast(binary()) :: binary()
  def sns_forecast(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "A+ cross-sell forecast (JSON in/out)."
  @spec aplus_forecast(binary()) :: binary()
  def aplus_forecast(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Virtual-bundle forecast with cannibalisation split (JSON in/out)."
  @spec bundle_forecast(binary()) :: binary()
  def bundle_forecast(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Coupon forecast (JSON in/out)."
  @spec coupon_forecast(binary()) :: binary()
  def coupon_forecast(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Promotion-overlap stacking guard (JSON in/out)."
  @spec overlap_check(binary()) :: binary()
  def overlap_check(_request_json), do: :erlang.nif_error(:nif_not_loaded)
end
