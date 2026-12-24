defmodule CosmoHost.Native do
  @moduledoc """
  Rust NIF surface over the kernel twin (`native/cosmo_kernel`).

  Every function is a pure, bounded step on a regular scheduler. An argument of
  the wrong type raises `ArgumentError`; an unknown name is an error tuple. A
  panic on the Rust side is contained at the boundary and never takes the BEAM
  down.
  """

  use Rustler, otp_app: :cosmo_host, crate: "cosmo_native"

  @typedoc "An immutable deliberation cycle held by the native side."
  @opaque cycle :: reference()

  @type cycle_event ::
          {:open, %{branches: non_neg_integer()}}
          | {:score,
             %{
               branch: non_neg_integer(),
               truth: non_neg_integer(),
               beauty: non_neg_integer(),
               power: non_neg_integer(),
               power_veto: boolean()
             }}
          | {:collapse_choice, %{branch: non_neg_integer()}}
          | :collapse_surge
          | :emit
          | :archive

  @doc "The version of the loaded kernel twin."
  @spec kernel_version() :: String.t()
  def kernel_version, do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  One step of the phase machine. `origin` is `"none"`, `"active"` or `"gated"`.
  Returns `{:ok, {accepted, state, origin}}` (a refused event changes neither) or
  `{:error, reason}` for an unknown name.
  """
  @spec phase_step(String.t(), String.t(), String.t(), boolean()) ::
          {:ok, {boolean(), String.t(), String.t()}}
          | {:error, :unknown_state | :unknown_event | :unknown_origin}
  def phase_step(_state, _event, _origin, _evidence), do: :erlang.nif_error(:nif_not_loaded)

  @doc "A fresh cycle in the `observe` stage."
  @spec cycle_new() :: cycle()
  def cycle_new, do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  One step of the cycle machine. Returns
  `{accepted, cycle, stage, chosen, deadlocked}`; the given cycle is unchanged.
  """
  @spec cycle_step(cycle(), cycle_event()) ::
          {boolean(), cycle(), String.t(), non_neg_integer() | nil, boolean()}
  def cycle_step(_cycle, _event), do: :erlang.nif_error(:nif_not_loaded)
end
