defmodule CosmoHost.Storefront.Native.Tags do
  @moduledoc """
  Rustler binding over `native/storefront_tags` (DESIGN §9): facet
  algebra over tag assignments, bundle-pair generation and
  variation-gap detection. The vocabulary is ledger-owned data; the
  crate computes over assignments it is given.
  """

  use Rustler, otp_app: :cosmo_host, crate: "storefront_tags"

  @doc "Facet-algebra match over assignment records (JSON in/out)."
  @spec facet_match(binary()) :: binary()
  def facet_match(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Bundle-pair candidate generation (JSON in/out)."
  @spec bundle_pairs(binary()) :: binary()
  def bundle_pairs(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Variation-gap detection (JSON in/out)."
  @spec variation_gaps(binary()) :: binary()
  def variation_gaps(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The v1 tag vocabulary as JSON data."
  @spec vocabulary() :: binary()
  def vocabulary, do: :erlang.nif_error(:nif_not_loaded)
end
