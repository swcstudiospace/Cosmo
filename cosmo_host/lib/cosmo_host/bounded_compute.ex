defmodule CosmoHost.BoundedCompute do
  @moduledoc """
  The bounded-compute tools behind the Wave 3 restored surface
  (Cosmo tool re-port, Wave 3 — NIF bounded compute): pure, local,
  deterministic native work in `cosmo_host/native/cosmo_native`
  (`compute.rs`), wrapped here in Elixir. The behaviour contracts
  are the shelved Python build's (tag
  `python-build-final-2026-12-23`): `omega_prime/agent/omp_tools.py`
  (`AstGrep` / `AstEdit` / `CheckpointManager`), `omega_prime/tools/
  solana_anchor.py` + `omega_prime/agent/anchor_payload.py`, and
  `omega_prime/tools/mobile.py` (the `mob_*` compute four). The
  vessel ruling (owner, 2026-12-29): Elixir-first with the ruled
  NIF exception for exactly this bounded-compute family.

    * `ast_grep` / `ast_edit` — structural search and rewrite over
      tree-sitter syntax trees (grammars wired and tested: Python,
      Elixir, JavaScript, Rust — no other language is claimed).
      `$NAME` binds one node, `$$$NAME` binds a run of sibling
      nodes, `$_` is the anonymous wildcard, and a repeated
      metavariable must capture identical code. Honest label (the
      scoping record's OD-11 note): these are *new builds informed
      by a ported behaviour spec* — the Python classes were never
      wired into a served roster. `ast_edit` is a pure transform,
      exactly as the Python `AstEdit.replace` was: it returns the
      rewritten source and never writes a file; applying the result
      is the caller's own edit path. The Python edit rejections ride
      along: a protected path (state store / skill path /
      enforcement module, per `CosmoHost.CheckpointPolicy`) is
      refused, and a path-less edit is judged by content.
    * `checkpoint` — named snapshots of a caller-supplied file set
      under the workspace root: `capture`, `status`, `list`,
      `rewind`. The NIF core is confined file mechanics (content
      hashing, snapshot/diff/restore, symlinks refused, the store
      itself untrackable); every path a capture or rewind would
      touch is checked by `CosmoHost.CheckpointPolicy` first, and a
      protected path refuses the whole operation before anything
      moves. One served tool with an `action` argument: the Python
      item was one class with `checkpoint()` / `rewind()` methods,
      and the scoping record counts it as one build item.
      Approval-required — the surface rewrites and deletes
      workspace files on `rewind`; it has no catalogue contract
      (never served), so the gate is this host's own ruling,
      recorded in the wave record.
    * `substrate_solana_anchor_construct` / `verify` — the
      canonical anchor payload (allowlisted fields, JSON with
      sorted keys and no insignificant whitespace) and its SHA-256
      anchor hash; verify re-derives and compares. Construct +
      verify only — there is no submit path in this wave (submit
      stays behind the owner's W64 activation switch). Devnet state
      can reset; an anchor is evidence of submission, not
      permanence.
    * `mob_artifact_size_delta`, `mob_lint_baseline_diff`,
      `mob_entitlements_diff`, `mob_review_risk_check` — the
      mobile compute four: byte deltas between build artefacts,
      lint baseline diffs, entitlement/usage-description diffs and
      an added-line App Review risk scan. The git reads that feed
      the diff tools are this wrapper's (argv-form `git` under the
      workspace root, exactly as the Python original shelled to
      git); the compute over the texts is the NIF's.

  The workspace root for the file and git tools is the repo root
  (the parent of the host's `:app_root`, the `DeskCore`
  convention). Every function takes the tool's args map and
  returns `{:ok, result_map}` or `{:error, reason}` in the
  kept-tool shape: structured errors, never silent drops, bounded
  outputs.
  """

  alias CosmoHost.CheckpointPolicy
  alias CosmoHost.Connections.Exec
  alias CosmoHost.Native

  @store_dir ".cosmo-checkpoints"
  @max_matches 100
  @max_list 200
  # The NIF source bound (compute.rs MAX_SOURCE_BYTES).
  @max_source_bytes 4 * 1024 * 1024
  # The NIF diff bound (compute.rs MAX_DIFF_BYTES): texts past it
  # are a structured error here, not a NIF badarg.
  @max_diff_bytes 16 * 1024 * 1024
  @artifact_suffixes [".apk", ".aab", ".ipa"]
  @anchor_fields ~w(payload_version content_hash timestamp correlation_id task_id programme_id)

  # ------------------------------------------------------------------
  # Roots

  defp app_root, do: Application.get_env(:cosmo_host, :app_root) || File.cwd!()
  defp repo_root, do: Path.dirname(app_root())
  defp store_root, do: Path.join(repo_root(), @store_dir)

  # ------------------------------------------------------------------
  # ast_grep / ast_edit

  @doc """
  Structural search (the Python `AstGrep.search`, tree-sitter
  backed here). Required: `pattern`, `language` (`python`,
  `elixir`, `javascript`, `rust`), and `source` (inline text) or
  `path` (a repo-relative file under the workspace root). Matches
  carry 1-based `row` (the Python `AstMatch.lineno` convention),
  0-based `column`, byte span, node kind, text and captures.
  `count` reports the matches the core returned; `truncated` is
  true when either this page size or the core's own 10,000-match
  cap cut the result — the core reports the cap case exactly, so
  an exact-fit 10,000th match is not a truncation (review
  F-2/F-40).
  """
  def ast_search(args) do
    with {:ok, pattern} <- req_string("ast_grep", args, "pattern"),
         {:ok, language} <- req_string("ast_grep", args, "language"),
         {:ok, source} <- take_source("ast_grep", args) do
      case Native.ast_search(source, pattern, language) do
        {:ok, {matches, core_truncated}} ->
          {:ok,
           %{
             "language" => language,
             "pattern" => pattern,
             "count" => length(matches),
             "truncated" => core_truncated or length(matches) > @max_matches,
             "matches" => matches |> Enum.take(@max_matches) |> Enum.map(&shape_match/1)
           }}

        {:error, reason} ->
          {:error, "ast_grep: " <> reason}
      end
    end
  end

  defp shape_match({start_byte, end_byte, row, column, kind, text, captures}) do
    %{
      "start_byte" => start_byte,
      "end_byte" => end_byte,
      "row" => row + 1,
      "column" => column,
      "kind" => kind,
      "text" => text,
      "captures" =>
        Enum.map(captures, fn {name, many, captured} ->
          %{"name" => name, "many" => many, "text" => captured}
        end)
    }
  end

  @doc """
  Structural rewrite (the Python `AstEdit.replace`): replace every
  topmost match of `pattern` with the rendered `replacement`;
  returns the new source and the replacement count. Required:
  `pattern`, `replacement`, `language`, and `source` or `path`.
  A protected `path` is refused before any work, and a path-less
  edit is judged by content — the Python rejections, via
  `CosmoHost.CheckpointPolicy`.
  """
  def ast_edit(args) do
    with {:ok, pattern} <- req_string("ast_edit", args, "pattern"),
         {:ok, replacement} <- req_string("ast_edit", args, "replacement", allow_empty: true),
         {:ok, language} <- req_string("ast_edit", args, "language"),
         {:ok, source} <- take_source("ast_edit", args),
         :ok <- edit_policy(args, source),
         :ok <- edit_replacement_policy(replacement) do
      case Native.ast_rewrite(source, pattern, replacement, language) do
        {:ok, {new_source, count}} ->
          {:ok,
           %{
             "language" => language,
             "pattern" => pattern,
             "replacements" => count,
             "source" => new_source
           }}

        {:error, reason} ->
          {:error, "ast_edit: " <> reason}
      end
    end
  end

  # The Python AstEdit rejections, hardened per review F-14: with a
  # path, the path's own classification (plus the state-store
  # content rule on the bytes being edited); the content check
  # (enforcement markers, a skill tag, JSON content) now runs in
  # both branches — an innocent path must not launder enforcement
  # content past the rejection the path-less form applies.
  defp edit_policy(args, source) do
    with :ok <- edit_path_policy(args, source) do
      case CheckpointPolicy.edit_content_check(source) do
        :ok -> :ok
        {:error, reason} -> {:error, "ast_edit: " <> reason}
      end
    end
  end

  defp edit_path_policy(args, source) do
    case args["path"] do
      path when is_binary(path) ->
        case CheckpointPolicy.protection(path, source) do
          nil -> :ok
          category -> {:error, "ast_edit: " <> CheckpointPolicy.refusal(path, category)}
        end

      _ ->
        :ok
    end
  end

  # The replacement is judged too (review F-14): it must not carry
  # protected content into the output.
  defp edit_replacement_policy(replacement) do
    case CheckpointPolicy.edit_replacement_check(replacement) do
      :ok -> :ok
      {:error, reason} -> {:error, "ast_edit: " <> reason}
    end
  end

  # ------------------------------------------------------------------
  # checkpoint

  @doc """
  Named file-set snapshots. Required: `action` — `capture`
  (with `label` and a non-empty `paths` list of repo-relative
  files/directories), `status` (with `label`), `list`, or
  `rewind` (with `label`). Capture and rewind check every path
  they would touch against `CosmoHost.CheckpointPolicy` first; a
  protected path refuses the whole operation.
  """
  def checkpoint(args) do
    case args["action"] do
      "capture" ->
        checkpoint_capture(args)

      "status" ->
        checkpoint_status(args)

      "list" ->
        checkpoint_list()

      "rewind" ->
        checkpoint_rewind(args)

      other ->
        {:error, "checkpoint: unknown action #{inspect(other)} — capture, status, list or rewind"}
    end
  end

  defp checkpoint_capture(args) do
    with {:ok, label} <- take_label(args),
         {:ok, paths} <- take_paths(args),
         {:ok, expanded} <- nif_expand(paths),
         :ok <- check_live_paths(expanded) do
      case Native.ckpt_capture(repo_root(), store_root(), label, paths) do
        {:ok, {count, total}} ->
          {:ok,
           %{
             "action" => "capture",
             "label" => label,
             "files" => count,
             "bytes" => total,
             "paths" => expanded
           }}

        {:error, reason} ->
          {:error, "checkpoint: " <> reason}
      end
    end
  end

  defp checkpoint_status(args) do
    with {:ok, label} <- take_label(args) do
      case Native.ckpt_status(repo_root(), store_root(), label) do
        {:ok, {files, same, changed, missing, added}} ->
          {:ok,
           %{
             "action" => "status",
             "label" => label,
             "counts" => %{
               "files" => length(files),
               "same" => length(same),
               "changed" => length(changed),
               "missing" => length(missing),
               "added" => length(added)
             },
             "files" => cap(files),
             "same" => cap(same),
             "changed" => cap(changed),
             "missing" => cap(missing),
             "added" => cap(added),
             "lists_truncated" =>
               Enum.any?([files, same, changed, missing, added], &(length(&1) > @max_list))
           }}

        {:error, reason} ->
          {:error, "checkpoint: " <> reason}
      end
    end
  end

  defp checkpoint_list do
    case Native.ckpt_list(store_root()) do
      {:ok, labels} -> {:ok, %{"action" => "list", "labels" => labels, "count" => length(labels)}}
      {:error, reason} -> {:error, "checkpoint: " <> reason}
    end
  end

  defp checkpoint_rewind(args) do
    with {:ok, label} <- take_label(args),
         {:ok, {files, _same, _changed, _missing, added}} <-
           nif_status(label),
         :ok <- check_restore_paths(label, files),
         :ok <- check_live_paths(added) do
      case Native.ckpt_restore(repo_root(), store_root(), label) do
        {:ok, {restored, removed}} ->
          {:ok,
           %{
             "action" => "rewind",
             "label" => label,
             "restored" => restored,
             "removed" => removed
           }}

        {:error, reason} ->
          {:error, "checkpoint: " <> reason}
      end
    end
  end

  defp nif_expand(paths) do
    case Native.ckpt_expand(repo_root(), paths) do
      {:ok, expanded} -> {:ok, expanded}
      {:error, reason} -> {:error, "checkpoint: " <> reason}
    end
  end

  defp nif_status(label) do
    case Native.ckpt_status(repo_root(), store_root(), label) do
      {:ok, status} -> {:ok, status}
      {:error, reason} -> {:error, "checkpoint: " <> reason}
    end
  end

  # Capture checks each tracked file's classification with its
  # current content as the last input (the Python checkpoint()).
  # The same live-path check judges a rewind's *added* files — the
  # ones the rewind is about to delete: an added file at a
  # protected path (a state store created inside a tracked
  # directory after the snapshot) refuses the whole rewind before
  # anything is removed (review F-1/F-12).
  defp check_live_paths(paths) do
    root = repo_root()

    case CheckpointPolicy.check_paths(paths, fn rel ->
           CheckpointPolicy.read_content(Path.join(root, rel))
         end) do
      :ok ->
        :ok

      {:error, {rel, category}} ->
        {:error, "checkpoint: " <> CheckpointPolicy.refusal(rel, category)}
    end
  end

  # Rewind: the Python rewind() checks each manifest path against
  # both the snapshot's bytes and the current bytes — a state store
  # on either side refuses. Snapshot bytes are read back from the
  # store's content-addressed blobs (the manifest's own hashes).
  defp check_restore_paths(label, files) do
    root = repo_root()
    store = store_root()
    hashes = manifest_hashes(store, label)

    Enum.reduce_while(files, :ok, fn rel, :ok ->
      blob =
        case hashes[rel] do
          nil -> nil
          hash -> CheckpointPolicy.read_content(Path.join([store, label, "blobs", hash]))
        end

      current = CheckpointPolicy.read_content(Path.join(root, rel))

      category =
        CheckpointPolicy.protection(rel) || CheckpointPolicy.protection(rel, blob) ||
          CheckpointPolicy.protection(rel, current)

      case category do
        nil -> {:cont, :ok}
        category -> {:halt, {:error, "checkpoint: " <> CheckpointPolicy.refusal(rel, category)}}
      end
    end)
  end

  # The store manifest's path → blob-hash map (the NIF core's
  # manifest.txt: `F <hex path> <sha256> <size>` lines). An
  # unreadable manifest yields no hashes — the restore itself
  # will refuse the unknown label through the NIF.
  defp manifest_hashes(store, label) do
    case File.read(Path.join([store, label, "manifest.txt"])) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.reduce(%{}, fn line, acc ->
          case String.split(line, " ") do
            ["F", hex, hash, _size] ->
              case Base.decode16(hex, case: :lower) do
                {:ok, rel} -> Map.put(acc, rel, hash)
                :error -> acc
              end

            _ ->
              acc
          end
        end)

      {:error, _} ->
        %{}
    end
  end

  defp take_label(args) do
    case args["label"] do
      label when is_binary(label) ->
        if Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/, label) do
          {:ok, label}
        else
          {:error,
           "checkpoint: label must be 1–128 characters of letters, digits, '.', '_' or '-', starting with a letter or digit"}
        end

      _ ->
        {:error, "checkpoint: label is required"}
    end
  end

  defp take_paths(args) do
    case args["paths"] do
      paths when is_list(paths) and paths != [] ->
        if Enum.all?(paths, &is_binary/1) do
          {:ok, paths}
        else
          {:error, "checkpoint: paths must be a list of path strings"}
        end

      _ ->
        {:error, "checkpoint: paths must be a non-empty list of repo-relative paths"}
    end
  end

  # ------------------------------------------------------------------
  # Solana anchor construct / verify

  @doc """
  Build a canonical anchor payload and its SHA-256 anchor hash
  (the Python `substrate_solana_anchor_construct`). Required:
  `content_hash` (64 lowercase hex), `timestamp`,
  `correlation_id`, `task_id`, `programme_id` — all non-empty
  strings. Returns the record (`payload` + `anchor_hash`) that
  `substrate_solana_anchor_verify` consumes, plus the canonical
  form itself.
  """
  def anchor_construct(args) do
    with {:ok, fields} <- take_anchor_fields("substrate_solana_anchor_construct", args) do
      {content_hash, timestamp, correlation_id, task_id, programme_id} = fields

      case Native.anchor_build(content_hash, timestamp, correlation_id, task_id, programme_id) do
        {:ok, {canonical, hash}} ->
          {:ok,
           %{
             "payload" => %{
               "payload_version" => 1,
               "content_hash" => content_hash,
               "timestamp" => timestamp,
               "correlation_id" => correlation_id,
               "task_id" => task_id,
               "programme_id" => programme_id
             },
             "canonical_json" => canonical,
             "anchor_hash" => hash
           }}

        {:error, reason} ->
          {:error, "substrate_solana_anchor_construct: " <> reason}
      end
    end
  end

  @doc """
  Verify an anchor record by re-deriving its canonical form and
  hash (the Python `substrate_solana_anchor_verify`). Required:
  `record` — an object with a `payload` object and an
  `anchor_hash` string (`hash` is accepted as the expected-hash
  key, as in the Python original). Optional `freshness` (`live`
  default; a record read from the warehouse mirror must be passed
  as `mirror` or `stale`, never `live`) is carried into the
  result. A mismatch is a result with `verified: false`, not an
  error — the check ran; the record failed it.
  """
  def anchor_verify(args) do
    with {:ok, record} <- take_record(args),
         {:ok, freshness} <- take_freshness(args),
         {:ok, payload} <- take_payload(record),
         {:ok, expected} <- take_expected(record),
         {:ok, fields} <- payload_fields(payload) do
      {content_hash, timestamp, correlation_id, task_id, programme_id} = fields

      case Native.anchor_verify(
             content_hash,
             timestamp,
             correlation_id,
             task_id,
             programme_id,
             expected
           ) do
        {:ok, {verified, derived, canonical}} ->
          {:ok,
           %{
             "verified" => verified,
             "anchor_hash" => derived,
             "expected" => expected,
             "canonical_json" => canonical,
             "payload" => payload,
             "freshness" => freshness
           }}

        {:error, reason} ->
          {:error, "substrate_solana_anchor_verify: " <> reason}
      end
    end
  end

  defp take_record(args) do
    case args["record"] do
      record when is_map(record) ->
        {:ok, record}

      _ ->
        {:error, "substrate_solana_anchor_verify: record must be an object with a payload object"}
    end
  end

  defp take_freshness(args) do
    case args["freshness"] || "live" do
      freshness when freshness in ["live", "mirror", "stale"] -> {:ok, freshness}
      _ -> {:error, "substrate_solana_anchor_verify: freshness must be live, mirror, or stale"}
    end
  end

  defp take_payload(record) do
    case record["payload"] do
      payload when is_map(payload) ->
        {:ok, payload}

      _ ->
        {:error, "substrate_solana_anchor_verify: record must be an object with a payload object"}
    end
  end

  defp take_expected(record) do
    case record["anchor_hash"] || record["hash"] do
      expected when is_binary(expected) and expected != "" -> {:ok, expected}
      _ -> {:error, "substrate_solana_anchor_verify: record must carry an anchor_hash string"}
    end
  end

  # The payload allowlist (anchor_payload.py): unknown fields are
  # rejected, never silently dropped; every field is required;
  # payload_version must be 1; the five values must be strings
  # (their shapes are the NIF's to judge).
  defp payload_fields(payload) do
    keys = Map.keys(payload)
    unknown = keys -- @anchor_fields
    missing = @anchor_fields -- keys

    cond do
      unknown != [] ->
        {:error,
         "substrate_solana_anchor_verify: unknown field(s) rejected: #{Enum.join(Enum.sort(unknown), ", ")}"}

      missing != [] ->
        {:error,
         "substrate_solana_anchor_verify: missing field(s): #{Enum.join(Enum.sort(missing), ", ")}"}

      payload["payload_version"] != 1 ->
        {:error,
         "substrate_solana_anchor_verify: payload_version must be 1, got #{inspect(payload["payload_version"])}"}

      not Enum.all?(~w(content_hash timestamp correlation_id task_id programme_id), fn field ->
        is_binary(payload[field])
      end) ->
        {:error, "substrate_solana_anchor_verify: payload fields must be strings"}

      true ->
        {:ok,
         {payload["content_hash"], payload["timestamp"], payload["correlation_id"],
          payload["task_id"], payload["programme_id"]}}
    end
  end

  defp take_anchor_fields(tool, args) do
    fields = ~w(content_hash timestamp correlation_id task_id programme_id)

    if Enum.all?(fields, fn field -> is_binary(args[field]) end) do
      {:ok,
       {args["content_hash"], args["timestamp"], args["correlation_id"], args["task_id"],
        args["programme_id"]}}
    else
      missing = Enum.reject(fields, fn field -> is_binary(args[field]) end)
      {:error, "#{tool}: required string field(s) missing: #{Enum.join(missing, ", ")}"}
    end
  end

  # ------------------------------------------------------------------
  # mob_* compute four

  @doc """
  Byte delta between two artefact files under the workspace root
  (the Python `mob_artifact_size_delta`). Required: `before_path`,
  `after_path` — repo-relative paths of `.apk` / `.aab` / `.ipa`
  files.
  """
  def mob_artifact_delta(args) do
    with {:ok, before_path} <- req_string("mob_artifact_size_delta", args, "before_path"),
         {:ok, after_path} <- req_string("mob_artifact_size_delta", args, "after_path"),
         :ok <- artifact_path("mob_artifact_size_delta", before_path),
         :ok <- artifact_path("mob_artifact_size_delta", after_path) do
      case Native.mob_artifact_delta(repo_root(), before_path, after_path) do
        {:ok, {before_bytes, after_bytes, delta_bytes, delta_pct}} ->
          {:ok,
           %{
             "before_bytes" => before_bytes,
             "after_bytes" => after_bytes,
             "delta_bytes" => delta_bytes,
             "delta_pct" => delta_pct
           }}

        {:error, reason} ->
          {:error, "mob_artifact_size_delta: " <> reason}
      end
    end
  end

  defp artifact_path(tool, path) do
    suffix = path |> Path.extname() |> String.downcase()

    cond do
      not repo_relative?(path) ->
        {:error, "#{tool}: paths must be repo-relative"}

      suffix not in @artifact_suffixes ->
        {:error, "#{tool}: #{Path.basename(path)} is not an APK/AAB/IPA under this root"}

      true ->
        :ok
    end
  end

  @doc """
  Lint baseline growth across two refs (the Python
  `mob_lint_baseline_diff`). Required: `baseline_path`
  (repo-relative), `base_ref`, `head_ref`. A baseline absent at a
  ref reads as empty, as in the Python original (its `git show`
  failure became `\"\"`). The result adds `removed_ids` to the
  Python shape — the NIF computes it; nothing is hidden.
  """
  def mob_lint_diff(args) do
    with {:ok, baseline_path} <- req_string("mob_lint_baseline_diff", args, "baseline_path"),
         :ok <- check_repo_relative("mob_lint_baseline_diff", "baseline_path", baseline_path),
         {:ok, base_ref} <- take_ref("mob_lint_baseline_diff", args, "base_ref"),
         {:ok, head_ref} <- take_ref("mob_lint_baseline_diff", args, "head_ref") do
      base_text = git_show(base_ref, baseline_path) || ""
      head_text = git_show(head_ref, baseline_path) || ""

      if byte_size(base_text) > @max_diff_bytes or byte_size(head_text) > @max_diff_bytes do
        {:error, "mob_lint_baseline_diff: baseline exceeds the 16 MiB diff bound"}
      else
        {before, after_, new_ids, removed_ids} = Native.mob_lint_diff(base_text, head_text)
        grew = after_ > before

        {:ok,
         %{
           "baseline" => baseline_path,
           "issues_before" => before,
           "issues_after" => after_,
           "grew" => grew,
           "new_ids" => new_ids,
           "removed_ids" => removed_ids,
           "verdict" =>
             if(grew,
               do: "a baseline that grows hides a finding",
               else: "baseline did not grow"
             )
         }}
      end
    end
  end

  @doc """
  Entitlement and usage-description changes across two refs (the
  Python `mob_entitlements_diff`). Required: `base_ref`,
  `head_ref`. Optional `target_dir` (default `\"ios\"`): only
  changed `.entitlements` / `Info.plist` / `.plist` files under
  it are diffed.
  """
  def mob_entitlements_diff(args) do
    with {:ok, base_ref} <- take_ref("mob_entitlements_diff", args, "base_ref"),
         {:ok, head_ref} <- take_ref("mob_entitlements_diff", args, "head_ref"),
         {:ok, target_dir} <- take_target_dir(args),
         {:ok, names} <- git_diff_names("mob_entitlements_diff", base_ref, head_ref) do
      relevant =
        Enum.filter(names, fn name ->
          String.starts_with?(name, target_dir <> "/") and
            (String.ends_with?(name, ".entitlements") or
               String.ends_with?(name, "Info.plist") or String.ends_with?(name, ".plist"))
        end)

      with {:ok, diff} <- git_diff("mob_entitlements_diff", base_ref, head_ref, relevant) do
        {usage_added, usage_removed, ent_added, ent_removed} = Native.mob_entitlements_scan(diff)

        {:ok,
         %{
           "files" => relevant,
           "usage_descriptions_added" => usage_added,
           "usage_descriptions_removed" => usage_removed,
           "entitlements_added" => ent_added,
           "entitlements_removed" => ent_removed,
           "paragraph" =>
             if(relevant == [],
               do: "no entitlement change",
               else: "entitlement or usage-description files changed; list them in the report"
             )
         }}
      end
    end
  end

  @doc """
  App Review risks in added lines across two refs (the Python
  `mob_review_risk_check`). Required: `base_ref`, `head_ref`.
  Only changed `.swift` / `.m` / `.plist` / `.entitlements`
  files are scanned; the risk entries carry the Python original's
  detail sentences.
  """
  def mob_risk_check(args) do
    with {:ok, base_ref} <- take_ref("mob_review_risk_check", args, "base_ref"),
         {:ok, head_ref} <- take_ref("mob_review_risk_check", args, "head_ref"),
         {:ok, names} <- git_diff_names("mob_review_risk_check", base_ref, head_ref) do
      swift =
        Enum.filter(names, fn name ->
          String.ends_with?(name, ".swift") or String.ends_with?(name, ".m") or
            String.ends_with?(name, ".plist") or String.ends_with?(name, ".entitlements")
        end)

      with {:ok, diff} <- git_diff("mob_review_risk_check", base_ref, head_ref, swift) do
        risks = diff |> Native.mob_risk_scan() |> Enum.map(&risk_entry/1)

        {:ok,
         %{
           "files_checked" => swift,
           "risks" => risks,
           "verdict" => if(risks == [], do: "none", else: "flag before submission")
         }}
      end
    end
  end

  defp risk_entry(key) do
    detail =
      case key do
        "permission" ->
          "a usage description was added or changed; confirm the string matches the code path and the prompt appears in context"

        "private_api" ->
          "dynamic selector or dlopen usage added; a compile that succeeds does not prove the symbol is public"

        "purchases" ->
          "StoreKit code changed; digital goods must go through StoreKit and the flow needs LEAD's attention"

        "account_deletion" ->
          "account UI changed; account deletion must stay reachable"

        "always_location" ->
          "always-on location needs a justification a reviewer can read"

        other ->
          other
      end

    %{"risk" => key, "detail" => detail}
  end

  defp take_target_dir(args) do
    case args["target_dir"] || "ios" do
      dir when is_binary(dir) ->
        if repo_relative?(dir) do
          {:ok, dir}
        else
          {:error, "mob_entitlements_diff: target_dir must be repo-relative"}
        end

      _ ->
        {:error, "mob_entitlements_diff: target_dir must be a string"}
    end
  end

  # ------------------------------------------------------------------
  # git reads (the wrapper's half of the mob diff tools)

  # --no-textconv / --no-ext-diff on every git read (review F-34):
  # a workspace .gitattributes textconv driver or a configured
  # external diff driver must never execute from a read tool.
  defp git_show(ref, path) do
    case Exec.cmd(
           "git",
           ["show", "--no-textconv", "--no-ext-diff", "#{ref}:#{path}"],
           30,
           cd: repo_root()
         ) do
      {:ok, out} -> out
      {:error, _} -> nil
    end
  end

  defp git_diff_names(tool, base_ref, head_ref) do
    case Exec.cmd(
           "git",
           ["diff", "--no-textconv", "--no-ext-diff", "--name-only", base_ref, head_ref],
           30,
           cd: repo_root()
         ) do
      {:ok, out} -> {:ok, String.split(out, "\n", trim: true)}
      {:error, %{output: output}} -> {:error, "#{tool}: git diff failed: #{output}"}
    end
  end

  defp git_diff(_tool, _base_ref, _head_ref, []), do: {:ok, ""}

  defp git_diff(tool, base_ref, head_ref, paths) do
    case Exec.cmd(
           "git",
           ["diff", "--no-textconv", "--no-ext-diff", base_ref, head_ref, "--" | paths],
           30,
           cd: repo_root()
         ) do
      {:ok, out} ->
        if byte_size(out) > @max_diff_bytes do
          {:error, "#{tool}: diff exceeds the 16 MiB diff bound"}
        else
          {:ok, out}
        end

      {:error, %{output: output}} ->
        {:error, "#{tool}: git diff failed: #{output}"}
    end
  end

  # ------------------------------------------------------------------
  # Shared argument helpers

  defp req_string(tool, args, key, opts \\ []) do
    case args[key] do
      value when is_binary(value) ->
        if value == "" and not Keyword.get(opts, :allow_empty, false) do
          {:error, "#{tool}: #{key} must be a non-empty string"}
        else
          {:ok, value}
        end

      _ ->
        {:error, "#{tool}: #{key} is required"}
    end
  end

  defp take_source(tool, args) do
    cond do
      is_binary(args["source"]) ->
        {:ok, args["source"]}

      is_binary(args["path"]) ->
        read_repo_file(tool, args["path"])

      true ->
        {:error, "#{tool}: source or path is required"}
    end
  end

  defp read_repo_file(tool, path) do
    if repo_relative?(path) do
      # The confined read refuses symlink components on the way
      # (review F-6): the lexical check alone would follow a
      # linked directory out of the root.
      case CheckpointPolicy.confined_read(repo_root(), path, @max_source_bytes) do
        {:ok, content} -> {:ok, content}
        {:error, message} -> {:error, "#{tool}: #{message}"}
      end
    else
      {:error, "#{tool}: path must be repo-relative"}
    end
  end

  defp check_repo_relative(tool, key, path) do
    if repo_relative?(path) do
      :ok
    else
      {:error, "#{tool}: #{key} must be repo-relative"}
    end
  end

  # A git ref as this surface accepts it: a name of ref-safe
  # characters, no `..`, never an option. (git's own rules are
  # stricter still; anything else git refuses rides the error.)
  defp take_ref(tool, args, key) do
    case args[key] do
      ref when is_binary(ref) ->
        if Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/, ref) and
             not String.contains?(ref, "..") do
          {:ok, ref}
        else
          {:error, "#{tool}: #{key} is not a usable git ref"}
        end

      _ ->
        {:error, "#{tool}: #{key} is required"}
    end
  end

  defp repo_relative?(path) when is_binary(path) do
    path != "" and not String.starts_with?(path, "/") and
      not (path |> String.split("/") |> Enum.any?(&(&1 in ["", ".", ".."])))
  end

  defp repo_relative?(_), do: false

  defp cap(list), do: Enum.take(list, @max_list)
end
