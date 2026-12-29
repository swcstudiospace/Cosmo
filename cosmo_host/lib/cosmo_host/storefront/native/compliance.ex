defmodule CosmoHost.Storefront.Native.Compliance do
  @moduledoc """
  Rustler binding over `native/storefront_compliance` (DESIGN §3):
  provenance-tier derivation, mandatory-standards checklist
  definitions and evaluation, gate arithmetic, content screens, the
  DDP red flag and the condition guard. The crate evaluates recorded
  facts; it never creates or edits a document (§3.4.1).
  """

  use Rustler, otp_app: :cosmo_host, crate: "storefront_compliance"

  @doc "Derive a provenance tier from document metadata (JSON in/out)."
  @spec derive_tier(binary()) :: binary()
  def derive_tier(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Gate-configurability arithmetic (JSON in/out)."
  @spec gate_arithmetic(binary()) :: binary()
  def gate_arithmetic(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Evaluate recorded checklist items (JSON in/out)."
  @spec evaluate_checklist(binary()) :: binary()
  def evaluate_checklist(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The §3.3 checklist class/item definitions as JSON data."
  @spec checklist_template() :: binary()
  def checklist_template, do: :erlang.nif_error(:nif_not_loaded)

  @doc "Screen listing text for disease claims / restricted keywords."
  @spec screen_text(binary()) :: binary()
  def screen_text(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The DDP undervaluation red-flag rule (JSON in/out)."
  @spec ddp_flag(binary()) :: binary()
  def ddp_flag(_request_json), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The condition-mapping guard (JSON in/out)."
  @spec condition_guard(binary()) :: binary()
  def condition_guard(_request_json), do: :erlang.nif_error(:nif_not_loaded)
end
