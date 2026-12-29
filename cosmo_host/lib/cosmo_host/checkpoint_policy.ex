defmodule CosmoHost.CheckpointPolicy do
  @moduledoc """
  The protected-path refusal policy around the checkpoint/rewind
  NIF core (Cosmo tool re-port, Wave 3).

  The Rust core (`native/cosmo_native/src/compute.rs`) is confined
  file mechanics — content hashing, snapshot, diff, restore under a
  root, symlinks refused. What a checkpoint may *touch* is policy,
  and policy lives here, exactly as the triage ruled (SCOPE §1/P4:
  "the protected-path refusal rules port as Elixir-side policy
  checks around the NIF core"). The rules are the shelved Python
  build's (`omega_prime/agent/omp_tools.py` at tag
  `python-build-final-2026-12-23`, `CheckpointManager` +
  `_is_state_store` + `_is_enforcement_module`), ported by
  category:

    * **State stores** — approval-gated state a rewind must never
      resurrect or delete: the named store basenames, every `.json`
      file, any path with a `cron` component, `.authkey` files,
      lock/authkey/tmp/bak/swp siblings of state, anything under a
      `state` / `secrets` / `.secrets` / `.state` directory, a base
      name that names state once state suffixes are stripped, and
      any file whose content parses as a JSON object or array.
      Fail closed by category, not by a finite shape list — the
      Python rule's own words.
    * **Skill paths** — a `SKILL.md` / `SKILL.json` basename or any
      path under a `skills` directory: skill changes ride the
      approval-gated skill surface, never a checkpoint.
    * **Enforcement modules** — the Python build's enforcement
      basenames and any path under a `providers` directory:
      approval-gated surfaces must not rewrite their own checks.
      (The basenames are the Python build's own modules; the
      category — the gate/approval machinery and the credential
      destinations — is what is protected.)

  The checkpoint store itself (`.cosmo-checkpoints` under the
  root) is refused by the NIF core before policy runs.

  Content is judged only where it is cheap and bounded: the
  JSON-content rule reads at most 4 MiB; a
  larger file is judged by its name rules alone (documented
  narrowing of the Python rule, which read whole files in memory —
  its snapshots were in-memory too, while this core's bound is
  64 MiB per file).

  The same module carries the content-side refusals the Python
  `AstEdit` applied to path-less edits (`_reject_skill_edit`,
  `_reject_enforcement_edit`, `_reject_state_store_edit` judged by
  content alone): enforcement content markers, a `<skill` tag, and
  JSON object/array content.
  """

  # The Python _STATE_STORE_NAMES set.
  @state_store_names ~w(state.json jobs.json rules.json cron.json session_rules.json
                        session-rules.json skills_state.json skills-state.json)

  # The Python _ENFORCEMENT_MODULES basenames.
  @enforcement_modules ~w(hermes_ops.py session_rules.py skills_manager.py cron_authoring.py
                          omp_tools.py loop_mechanics.py working_memory.py context_compression.py
                          context_engine.py codex_responses.py bedrock.py registry.py
                          tool_execution.py vertex.py gemini_connect.py)

  # The Python _ENFORCEMENT_MARKERS content markers (path-less edits).
  @enforcement_markers [
    "class ApprovalGate",
    "def _validate_approval",
    "class SkillsManager",
    "class SessionRules",
    "class CronAuthoring",
    "class SpeculativeRunner",
    "class WorkingMemory",
    "class ContextEngine",
    "def _scrub_text",
    "def _scrub_content",
    "def _scrub_message_content",
    "_INSTRUCTION_OVERRIDE_RE",
    "codex_responses",
    "OPENAI_CODEX",
    "codex_base_url",
    "official Codex endpoint",
    "validate_endpoint",
    "endpoint validation",
    "credential-destination"
  ]

  @state_suffixes ~w(.lock .authkey .tmp .bak .swp)
  @state_dirs ~w(cron state secrets .secrets .state)
  @content_cap 4 * 1024 * 1024

  @typedoc "Why a path is protected, or nil when it is not."
  @type protection :: :state_store | :skill_path | :enforcement | nil

  @doc """
  Classify one root-relative path, optionally with the file's
  content (the snapshot's bytes for a restore, the current bytes
  for a capture). Returns the protection category or `nil`.

  The path is judged on its components as given (the NIF core has
  already refused absolute paths, `..` and symlinks before policy
  is consulted on an expanded set).
  """
  @spec protection(String.t(), binary() | nil) :: protection()
  def protection(rel, content \\ nil) when is_binary(rel) do
    parts = String.split(rel, "/", trim: true)
    base = List.last(parts) || ""
    dirs = Enum.drop(parts, -1)

    # The Python checkpoint() precedence: enforcement, then skill
    # paths, then state stores; content is the last input.
    cond do
      enforcement?(base, parts) -> :enforcement
      skill_path?(base, dirs) -> :skill_path
      state_store?(base, dirs, parts) -> :state_store
      json_content?(content) -> :state_store
      true -> nil
    end
  end

  @doc """
  Check every path in a set; `{:ok}` when none is protected, else
  `{:error, {rel, category}}` for the first protected path (sets
  arrive sorted from the NIF core, so the refusal is
  deterministic). `content_fun` supplies a path's content lazily —
  it is only called for paths whose name rules pass, mirroring the
  Python rule's order (content is the last classification input).
  """
  @spec check_paths([String.t()], (String.t() -> binary() | nil)) ::
          :ok | {:error, {String.t(), :state_store | :skill_path | :enforcement}}
  def check_paths(paths, content_fun \\ fn _rel -> nil end) do
    Enum.reduce_while(paths, :ok, fn rel, :ok ->
      case protection(rel) do
        nil ->
          case protection(rel, content_fun.(rel)) do
            nil -> {:cont, :ok}
            category -> {:halt, {:error, {rel, category}}}
          end

        category ->
          {:halt, {:error, {rel, category}}}
      end
    end)
  end

  @doc "The refusal sentence for a protected path, per category."
  @spec refusal(String.t(), :state_store | :skill_path | :enforcement) :: String.t()
  def refusal(rel, :state_store),
    do:
      "refusing checkpoint of protected state store #{rel}; " <>
        "state changes require the approval-gated surface"

  def refusal(rel, :skill_path),
    do:
      "refusing checkpoint of protected skill path #{rel}; " <>
        "use the approval-gated skill surface"

  def refusal(rel, :enforcement),
    do:
      "refusing checkpoint of enforcement module #{rel}; " <>
        "approval-gated surfaces must not rewrite their own checks"

  @doc """
  The content-side refusal for a path-less AST edit (the Python
  `AstEdit` rejections judged by content alone): an enforcement
  content marker, a `<skill` tag, or content that parses as a JSON
  object/array (a state store's shape). `:ok` when the content is
  ordinary code.
  """
  @spec edit_content_check(binary()) :: :ok | {:error, String.t()}
  def edit_content_check(source) when is_binary(source) do
    cond do
      Enum.any?(@enforcement_markers, &String.contains?(source, &1)) ->
        {:error,
         "refusing generic AST edit of enforcement-module content; " <>
           "approval-gated surfaces must not rewrite their own checks"}

      Regex.match?(~r/<skill[\s>]/, source) ->
        {:error,
         "refusing generic AST edit of a skill document; " <>
           "use the approval-gated skill surface"}

      json_content?(source) ->
        {:error,
         "refusing generic AST edit of a protected state store; " <>
           "state changes require the approval-gated surface"}

      true ->
        :ok
    end
  end

  @doc """
  Read a file's content for the JSON-content rule: the bytes when
  the file is a regular file of at most the content cap, else
  `nil` (name rules alone judge it). Never raises.
  """
  @spec read_content(Path.t()) :: binary() | nil
  def read_content(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size <= @content_cap ->
        case File.read(path) do
          {:ok, bytes} -> bytes
          {:error, _} -> nil
        end

      _ ->
        nil
    end
  end

  # ----------------------------------------------------------------
  # The categories (the Python rules, in its order)

  # _is_state_store, name rules: the named stores, a `cron`
  # component anywhere, `.authkey`, every `.json`, state suffixes,
  # state directories, and a stripped base name that is a store,
  # ends `.json`, or names state.
  defp state_store?(base, dirs, parts) do
    cond do
      base in @state_store_names -> true
      "cron" in parts -> true
      String.ends_with?(base, ".authkey") -> true
      String.ends_with?(base, ".json") -> true
      Enum.any?(@state_suffixes, &String.ends_with?(base, &1)) -> true
      Enum.any?(dirs, &(&1 in @state_dirs)) -> true
      true -> stripped_state_name?(base)
    end
  end

  defp stripped_state_name?(base) do
    stripped =
      Enum.reduce(@state_suffixes, base, fn suffix, acc ->
        if String.ends_with?(acc, suffix),
          do: String.slice(acc, 0, byte_size(acc) - byte_size(suffix)),
          else: acc
      end)

    # The Python strips repeatedly until no suffix remains; one
    # pass per suffix in sequence differs only for stacked
    # suffixes in another order (e.g. `.bak.lock`), so repeat
    # until stable, bounded by the suffix count.
    if stripped != base and byte_size(stripped) > 0 do
      stripped_state_name?(stripped)
    else
      base in @state_store_names or String.ends_with?(base, ".json") or
        String.contains?(base, "state")
    end
  end

  # Skill paths: the skill document basenames (the host's format
  # is SKILL.json; the Python build's was SKILL.md — both are
  # refused) or anything under a `skills` directory.
  defp skill_path?(base, dirs) do
    base in ["SKILL.md", "SKILL.json"] or "skills" in dirs
  end

  # _is_enforcement_module: the basenames, or a `providers`
  # component anywhere (every provider module guards a credential
  # destination).
  defp enforcement?(base, parts) do
    base in @enforcement_modules or "providers" in parts
  end

  # The content fallback: bytes that parse as a JSON object or
  # array are a state store's shape. Text that is not UTF-8 JSON
  # is not — the Python rule decoded UTF-8 and failed closed only
  # on a successful parse.
  defp json_content?(nil), do: false

  defp json_content?(content) when is_binary(content) do
    trimmed = String.trim(content)

    if String.starts_with?(trimmed, "{") or String.starts_with?(trimmed, "[") do
      case Jason.decode(content) do
        {:ok, value} when is_map(value) or is_list(value) -> true
        _ -> false
      end
    else
      false
    end
  end
end
