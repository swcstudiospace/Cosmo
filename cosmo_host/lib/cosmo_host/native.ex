defmodule CosmoHost.Native do
  @moduledoc """
  Rust NIF surface over the kernel twin (`native/cosmo_kernel`).

  The kernel functions are pure, bounded steps; the `fs_*` functions are the
  workspace tools' file access and run on dirty IO schedulers. The Wave 3
  bounded-compute functions (`ast_*`, `anchor_*`, `ckpt_*`, `mob_*`) are the
  restored NIF-vessel tools' cores — see `CosmoHost.BoundedCompute`. An
  argument of the wrong type raises `ArgumentError`; an unknown name is an
  error tuple. A panic on the Rust side is contained at the boundary and
  never takes the BEAM down.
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

  # ----------------------------------------------------------------
  # Wave 3 bounded compute (compute.rs): the restored NIF-vessel
  # tools' native cores. Every function is bounded and returns
  # structured errors as strings; the mob text scans raise
  # ArgumentError past their byte bound instead (the Elixir
  # wrapper pre-checks it). See CosmoHost.BoundedCompute.

  @typedoc "One ast-grep match: byte span, 0-based row/column, node kind, text, and captures as {name, many?, joined text}."
  @type ast_match ::
          {non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer(), String.t(),
           String.t(), [{String.t(), boolean(), String.t()}]}

  @doc """
  Structural search: every node of `source` matching `pattern` in
  the named language (`python`, `elixir`, `javascript`, `rust`).
  `$NAME` binds one node, `$$$NAME` a run of siblings, `$_` is the
  anonymous wildcard; a repeated metavariable must capture
  identical code. Runs on a dirty CPU scheduler.
  """
  @spec ast_search(String.t(), String.t(), String.t()) ::
          {:ok, {[ast_match()], boolean()}} | {:error, String.t()}
  def ast_search(_source, _pattern, _language), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Structural rewrite: replace every topmost match of `pattern`
  with the rendered `replacement`; returns the new source and the
  replacement count. Runs on a dirty CPU scheduler.
  """
  @spec ast_rewrite(String.t(), String.t(), String.t(), String.t()) ::
          {:ok, {String.t(), non_neg_integer()}} | {:error, String.t()}
  def ast_rewrite(_source, _pattern, _replacement, _language),
    do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Build the Solana anchor canonical form and its SHA-256 anchor
  hash from the five payload fields; returns
  `{canonical_json, anchor_hash}`. Runs on a dirty CPU scheduler.
  """
  @spec anchor_build(String.t(), String.t(), String.t(), String.t(), String.t()) ::
          {:ok, {String.t(), String.t()}} | {:error, String.t()}
  def anchor_build(_content_hash, _timestamp, _correlation_id, _task_id, _programme_id),
    do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Re-derive an anchor's canonical form and hash and compare with
  `expected`; returns `{verified, derived_hash, canonical_json}`.
  Runs on a dirty CPU scheduler.
  """
  @spec anchor_verify(String.t(), String.t(), String.t(), String.t(), String.t(), String.t()) ::
          {:ok, {boolean(), String.t(), String.t()}} | {:error, String.t()}
  def anchor_verify(
        _content_hash,
        _timestamp,
        _correlation_id,
        _task_id,
        _programme_id,
        _expected
      ),
      do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Expand a checkpoint's tracked set under `root`: files stay
  files, directories walk recursively (sorted). The checkpoint
  store itself is refused. Runs on a dirty IO scheduler.
  """
  @spec ckpt_expand(String.t(), [String.t()]) :: {:ok, [String.t()]} | {:error, String.t()}
  def ckpt_expand(_root, _rel_paths), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Snapshot the tracked set under `label` in `store`
  (content-addressed blobs + manifest); returns
  `{file_count, total_bytes}`. An existing label is refused. Runs
  on a dirty IO scheduler.
  """
  @spec ckpt_capture(String.t(), String.t(), String.t(), [String.t()]) ::
          {:ok, {non_neg_integer(), non_neg_integer()}} | {:error, String.t()}
  def ckpt_capture(_root, _store, _label, _rel_paths), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The labels of every snapshot in the store, sorted. Runs on a dirty IO scheduler."
  @spec ckpt_list(String.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def ckpt_list(_store), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  One checkpoint's manifest paths plus its diff against the
  current tree: `{manifest_files, same, changed, missing, added}`,
  each sorted. Runs on a dirty IO scheduler.
  """
  @spec ckpt_status(String.t(), String.t(), String.t()) ::
          {:ok, {[String.t()], [String.t()], [String.t()], [String.t()], [String.t()]}}
          | {:error, String.t()}
  def ckpt_status(_root, _store, _label), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Restore the named checkpoint byte-for-byte: files that existed
  are rewritten, files absent at checkpoint time are removed.
  Returns `{restored, removed}`. Every blob is verified present
  before the tree is touched. Runs on a dirty IO scheduler.
  """
  @spec ckpt_restore(String.t(), String.t(), String.t()) ::
          {:ok, {non_neg_integer(), non_neg_integer()}} | {:error, String.t()}
  def ckpt_restore(_root, _store, _label), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Byte delta between two artefact files under `root`; returns
  `{before_bytes, after_bytes, delta_bytes, delta_pct | nil}`.
  Runs on a dirty IO scheduler.
  """
  @spec mob_artifact_delta(String.t(), String.t(), String.t()) ::
          {:ok, {non_neg_integer(), non_neg_integer(), integer(), float() | nil}}
          | {:error, String.t()}
  def mob_artifact_delta(_root, _before_rel, _after_rel),
    do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Lint baseline diff over two baseline texts: returns
  `{issues_before, issues_after, new_ids, removed_ids}`. Past the
  16 MiB bound an `ArgumentError` is raised (the wrapper
  pre-checks). Runs on a dirty CPU scheduler.
  """
  @spec mob_lint_diff(String.t(), String.t()) ::
          {non_neg_integer(), non_neg_integer(), [String.t()], [String.t()]}
  def mob_lint_diff(_base_text, _head_text), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Entitlement / usage-description diff over unified-diff text:
  returns `{usage_added, usage_removed, entitlements_added,
  entitlements_removed}`, each sorted. Past the 16 MiB bound an
  `ArgumentError` is raised. Runs on a dirty CPU scheduler.
  """
  @spec mob_entitlements_scan(String.t()) ::
          {[String.t()], [String.t()], [String.t()], [String.t()]}
  def mob_entitlements_scan(_diff_text), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  App Review risk scan over unified-diff text: the risk keys found
  in added lines, in the Python original's reporting order. Past
  the 16 MiB bound an `ArgumentError` is raised. Runs on a dirty
  CPU scheduler.
  """
  @spec mob_risk_scan(String.t()) :: [String.t()]
  def mob_risk_scan(_diff_text), do: :erlang.nif_error(:nif_not_loaded)

  @doc "A turn that is not open yet."
  @spec turn_new() :: turn()
  def turn_new, do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Answers one protocol frame's payload (`docs/kernel.md`). `:reply`
  carries the core's frames in order, `:echo` the payload itself, `:fatal` the
  one error frame after which the turn cannot go on.
  """
  @spec turn_frame(turn(), binary()) :: {:reply | :echo | :fatal, [binary()]}
  def turn_frame(_turn, _payload), do: :erlang.nif_error(:nif_not_loaded)
end
