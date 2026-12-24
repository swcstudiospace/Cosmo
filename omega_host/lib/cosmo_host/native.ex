defmodule CosmoHost.Native do
  @moduledoc """
  Rust NIF surface (ADR-001 §2).

  Discipline: NIFs are pure, bounded and fast, or they run on a dirty
  scheduler. Rust code behind this boundary is panic-contained — a panic
  returns an error term, it never unwinds across the boundary and never
  takes the BEAM down. Every function here has a pure-Elixir reference
  implementation in `CosmoHost.NativeRef`; the P16 equivalence corpus
  (`test/cosmo_host/native_equivalence_test.exs`) proves they agree.
  """

  use Rustler, otp_app: :omega_host, crate: "omega_native"

  @doc "Round-trip: returns the term unchanged."
  def echo(_term), do: :erlang.nif_error(:nif_not_loaded)

  @doc "SHA-256 of a binary, lowercase hex — identical to the reference."
  def hash(_binary), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Deliberately slow bounded computation (naive recursive Fibonacci,
  `0 <= n <= 45`) on a dirty CPU scheduler: the caller is never blocked.
  """
  def slow_fib(_n), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Test-only path: panics inside the Rust side. The panic is contained at
  the boundary; the caller receives `{:error, reason}` and the VM stays up.
  """
  def panic_probe, do: :erlang.nif_error(:nif_not_loaded)
end
