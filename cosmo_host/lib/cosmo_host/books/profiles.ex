defmodule CosmoHost.Books.Profiles do
  @moduledoc """
  Print profiles as data (DESIGN §3): versioned profile rows, never
  code constants in the composer. The composer reads trim, bleed,
  page-count bounds and DPI floor from here (mirrored to the
  `books_print_profiles` ledger table by `CosmoHost.Books.Tables`).

  Verification state is carried per profile in `verified_against`:
  the KDP figures were re-verified at W3 build time (2026-12-29)
  against KDP's published page-count limits as corroborated by
  multiple independent guides checked against kdp.amazon.com in
  December 2026 — premium colour paperback minimum 24 pages (24–590
  at 8.5×8.5in, 24–828 at 8×10in), standard colour unavailable below
  72 pages, hardcover minimum 75 pages, B&W at 8.5×11in 24–590.
  The BookVault / Lulu / hardcover-partner figures remain `assumed`
  until the W5 gate obtains live partner quotes.
  """

  @kdp_verified "KDP page-count limits re-verified 2026-12-29 (guides checked against kdp.amazon.com, Dec 2026): premium colour 24pp min, standard colour 72pp min, hardcover 75pp min"
  @assumed "assumed — live partner verification is a W5 gate"

  @profiles [
    %{
      "profile_id" => "kdp_premium_85x85",
      "profile_version" => 1,
      "channel" => "KDP",
      "trim" => "8.5x8.5in",
      "trim_w_in" => 8.5,
      "trim_h_in" => 8.5,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.375,
        "outside_in" => 0.25,
        "top_in" => 0.25,
        "bottom_in" => 0.25
      },
      "page_min" => 24,
      "page_max" => 590,
      "colour_model" => "premium_colour",
      "dpi_floor" => 300,
      "verified_against" => @kdp_verified
    },
    %{
      "profile_id" => "kdp_premium_8x10",
      "profile_version" => 1,
      "channel" => "KDP",
      "trim" => "8x10in",
      "trim_w_in" => 8.0,
      "trim_h_in" => 10.0,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.375,
        "outside_in" => 0.25,
        "top_in" => 0.25,
        "bottom_in" => 0.25
      },
      "page_min" => 24,
      "page_max" => 828,
      "colour_model" => "premium_colour",
      "dpi_floor" => 300,
      "verified_against" => @kdp_verified
    },
    %{
      "profile_id" => "kdp_bw_8511_colouring",
      "profile_version" => 1,
      "channel" => "KDP",
      "trim" => "8.5x11in",
      "trim_w_in" => 8.5,
      "trim_h_in" => 11.0,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.375,
        "outside_in" => 0.25,
        "top_in" => 0.25,
        "bottom_in" => 0.25
      },
      "page_min" => 24,
      "page_max" => 590,
      "colour_model" => "bw",
      "dpi_floor" => 300,
      "verified_against" => @kdp_verified
    },
    %{
      "profile_id" => "bookvault_au_pb_85x85",
      "profile_version" => 1,
      "channel" => "BookVault AU",
      "trim" => "8.5x8.5in",
      "trim_w_in" => 8.5,
      "trim_h_in" => 8.5,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.375,
        "outside_in" => 0.25,
        "top_in" => 0.25,
        "bottom_in" => 0.25
      },
      "page_min" => 24,
      "page_max" => 64,
      "colour_model" => "colour",
      "dpi_floor" => 300,
      "verified_against" => @assumed
    },
    %{
      "profile_id" => "lulu_au_pb",
      "profile_version" => 1,
      "channel" => "Lulu AU",
      "trim" => "8.5x8.5in",
      "trim_w_in" => 8.5,
      "trim_h_in" => 8.5,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.375,
        "outside_in" => 0.25,
        "top_in" => 0.25,
        "bottom_in" => 0.25
      },
      "page_min" => 24,
      "page_max" => 64,
      "colour_model" => "colour",
      "dpi_floor" => 300,
      "verified_against" => @assumed
    },
    %{
      "profile_id" => "pod_hardcover_gift",
      "profile_version" => 1,
      "channel" => "POD partner (IngramSpark/Lulu/BookVault)",
      "trim" => "8.5x8.5in",
      "trim_w_in" => 8.5,
      "trim_h_in" => 8.5,
      "bleed_in" => 0.125,
      "margin_table" => %{
        "inside_min_in" => 0.5,
        "outside_in" => 0.375,
        "top_in" => 0.375,
        "bottom_in" => 0.375
      },
      "page_min" => 24,
      "page_max" => 64,
      "colour_model" => "colour",
      "dpi_floor" => 300,
      "verified_against" => @assumed <> "; never KDP (KDP hardcover minimum is 75 pages)"
    }
  ]

  @doc "All seeded print profiles (DESIGN §3, v1)."
  def list, do: @profiles

  @doc "One profile by id."
  @spec get(String.t()) :: {:ok, map()} | {:error, String.t()}
  def get(profile_id) do
    case Enum.find(@profiles, &(&1["profile_id"] == profile_id)) do
      nil -> {:error, "unknown print profile: #{profile_id}"}
      profile -> {:ok, profile}
    end
  end

  @doc "The full-bleed page size in points for a profile (trim + 2×bleed)."
  @spec page_pt(map()) :: {float(), float()}
  def page_pt(profile) do
    {(profile["trim_w_in"] + 2 * profile["bleed_in"]) * 72.0,
     (profile["trim_h_in"] + 2 * profile["bleed_in"]) * 72.0}
  end
end
