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

  @doc """
  The kernel's edit check on a file of `total` lines: may the `edits` be applied
  when the runs of lines in `shown` were shown? Lines count from 0 and each
  `{first, past_last}` leaves its end out; `first == past_last` inserts. A
  refusal is `{reason, edit, line}`, both counted from 0.
  """
  @spec edit_check(
          non_neg_integer(),
          [{non_neg_integer(), non_neg_integer()}],
          [{non_neg_integer(), non_neg_integer()}]
        ) ::
          {:ok, :accepted}
          | {:error,
             {:no_edits | :too_many | :out_of_range | :unseen_lines | :overlap, non_neg_integer(),
              non_neg_integer()}}
  def edit_check(_total, _shown, _edits), do: :erlang.nif_error(:nif_not_loaded)

  @typedoc "One turn of the proved turn kernel, held and locked by the native side."
  @opaque turn :: reference()

  @doc "A turn that is not open yet."
  @spec turn_new() :: turn()
  def turn_new, do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Answers one protocol frame's payload (`kernel/docs/PROTOCOL.md`). `:reply`
  carries the core's frames in order, `:echo` the payload itself, `:fatal` the
  one error frame after which the turn cannot go on.
  """
  @spec turn_frame(turn(), binary()) :: {:reply | :echo | :fatal, [binary()]}
  def turn_frame(_turn, _payload), do: :erlang.nif_error(:nif_not_loaded)
end
