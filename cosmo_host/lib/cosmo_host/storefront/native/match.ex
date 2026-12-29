defmodule CosmoHost.Storefront.Native.Match do
  @moduledoc """
  Rustler binding over `native/storefront_match` (DESIGN §5):
  UPC/EAN→ASIN match scoring, spreadsheet-row normalisation,
  MOQ-reality arithmetic and chargeable-weight maths.
  """

  use Rustler, otp_app: :cosmo_host, crate: "storefront_match"

  @doc "Normalise one spreadsheet row (JSON in/out)."
  @spec normalise_row(binary()) :: binary()
  def normalise_row(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Score a candidate↔catalogue match (JSON in/out)."
  @spec match_score(binary()) :: binary()
  def match_score(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "MOQ-reality arithmetic (JSON in/out)."
  @spec moq_reality(binary()) :: binary()
  def moq_reality(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Chargeable-weight maths (JSON in/out)."
  @spec chargeable_weight(binary()) :: binary()
  def chargeable_weight(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Title similarity in [0, 1]."
  @spec title_similarity(binary(), binary()) :: float()
  def title_similarity(_a, _b), do: :erlang.nif_error(:nif_not_loaded)

  @doc "8×8 byte-grid average hash of image bytes."
  @spec image_phash(binary()) :: integer()
  def image_phash(_data), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Hamming distance between two image hashes."
  @spec hamming(integer(), integer()) :: integer()
  def hamming(_a, _b), do: :erlang.nif_error(:nif_not_loaded)
end
