defmodule CosmoHost.Books.Native do
  @moduledoc """
  Rustler surface over the `books_compose` crate
  (`cosmo_host/native/books_compose`, DESIGN §8): deterministic PDF
  layout composition, PDF preflight inspection, variation-distance
  computation for the story engine's structural-personalisation rule,
  and line-art raster statistics for the colouring QA queue (the
  design's `books_colour_scan` folded into the one crate, per §8's
  build-time call). An argument of the wrong type raises
  `ArgumentError`; a panic on the Rust side is contained at the
  boundary.
  """

  use Rustler, otp_app: :cosmo_host, crate: "books_compose"

  @doc "Compose a print-ready PDF from a JSON page spec. Returns the PDF bytes."
  @spec compose_pdf(String.t()) :: binary()
  def compose_pdf(_spec_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Preflight a PDF against a JSON print profile. Returns a JSON verdict string."
  @spec preflight_pdf(binary(), String.t()) :: String.t()
  def preflight_pdf(_pdf, _profile_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Jaccard distance (0.0 identical, 1.0 disjoint) over two JSON token arrays."
  @spec variation_distance(String.t(), String.t()) :: float()
  def variation_distance(_a_json, _b_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Line-art raster statistics (JSON string). Flags for human QA; never passes art."
  @spec art_stats(binary()) :: String.t()
  def art_stats(_raster), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  W4 colouring scan (`books_colour_scan`, DESIGN §8): effective DPI
  at placed size plus line-art defect heuristics over a grayscale
  raster of exactly `width * height` bytes. Returns a JSON report
  string. Flags only — the scanner never passes art on its own.
  """
  @spec colour_scan(binary(), integer(), integer(), float(), float()) :: String.t()
  def colour_scan(_raster, _width, _height, _placed_w_in, _placed_h_in),
    do: :erlang.nif_error(:nif_not_loaded)
end
