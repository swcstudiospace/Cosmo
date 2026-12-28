defmodule CosmoHost.Agent.Redact do
  @moduledoc """
  Masks secrets of a known shape in tool output (`native/cosmo_redact`).

  Every byte of a secret becomes `*` except line breaks, so length, byte
  offsets and line numbers are unchanged. Scrubbing twice changes nothing.
  """

  use Rustler, otp_app: :cosmo_host, crate: "cosmo_redact"

  @doc "`data` itself when nothing is masked. It need not be UTF-8."
  @spec scrub(binary()) :: binary()
  def scrub(_data), do: :erlang.nif_error(:nif_not_loaded)
end
