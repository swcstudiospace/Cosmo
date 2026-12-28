defmodule CosmoHost.Native do
  @moduledoc """
  Rust NIF surface over the kernel twin (`native/cosmo_kernel`).

  The kernel functions are pure, bounded steps; the `fs_*` functions are the
  workspace tools' file access and run on dirty IO schedulers. An argument of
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

  @typedoc "Why a confined file operation was not done."
  @type fault ::
          :symlink
          | :not_directory
          | :not_regular
          | :exists
          | :changed
          | {:too_large, non_neg_integer()}
          | {:io, String.t()}

  @doc """
  A regular file of at most `max` bytes and its permission bits. In this and the
  other `fs_*` functions a path is the names in `parts` under `root`, none of
  them followed through a symlink.
  """
  @spec fs_read(String.t(), [binary()], non_neg_integer()) ::
          {:ok, {binary(), non_neg_integer()}} | {:error, fault()}
  def fs_read(_root, _parts, _max), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The entries of a directory with their kind and size, unsorted."
  @spec fs_list(String.t(), [binary()]) ::
          {:ok, [{binary(), :directory | :symlink | :regular | :other, non_neg_integer()}]}
          | {:error, fault()}
  def fs_list(_root, _parts), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Create a file and its missing directories; an existing name is kept."
  @spec fs_create(String.t(), [binary()], binary(), non_neg_integer()) ::
          {:ok, :done} | {:error, fault()}
  def fs_create(_root, _parts, _content, _mode), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Rename new content over a file that still holds `expected`."
  @spec fs_replace(String.t(), [binary()], binary(), non_neg_integer(), binary()) ::
          {:ok, :done} | {:error, fault()}
  def fs_replace(_root, _parts, _content, _mode, _expected),
    do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  The 12-byte header `<<size::32, size_crc::32, crc::32>>` that goes before
  `payload` in a session journal: its length, the CRC-32 of those four bytes and
  the CRC-32 of the payload. A payload is at most 16 MiB.
  """
  @spec journal_header(binary()) :: {:ok, binary()} | {:error, :too_large}
  def journal_header(_payload), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  The recovery scan of a journal: the payloads of its whole frames, the number
  of bytes they take, and whether what lies behind is the remains of a cut write
  (`:ok`) or damage (`{:corrupt, offset}`). Runs on a dirty CPU scheduler.
  """
  @spec journal_scan(binary()) ::
          {[binary()], non_neg_integer(), :ok | {:corrupt, non_neg_integer()}}
  def journal_scan(_bytes), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Whether an intact journal frame starts anywhere behind the offset `at`, which
  tells damage from a frame that is still being written. Runs on a dirty CPU
  scheduler.
  """
  @spec journal_followed(binary(), non_neg_integer()) :: boolean()
  def journal_followed(_bytes, _at), do: :erlang.nif_error(:nif_not_loaded)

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
