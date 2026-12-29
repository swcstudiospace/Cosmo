defmodule CosmoHost.Books.Artefacts do
  @moduledoc """
  Content-addressed persistence for composed PDF bytes (W5 —
  the runtime-proven gap in the W3 workflow proof: renders
  persisted only `pdf_ref` (a sha256 content address) + byte size,
  and the bytes themselves were dropped, so a fulfilment
  manifest's `file_ref` pointed at nothing retrievable).

  Persistence follows the codebase's existing artefact pattern
  (the colouring assembler's paper-mode export): bytes are held
  in the operational store for the session and written through,
  atomically (temp sibling + rename), to the artefact directory
  when one is configured — the `BOOKS_ARTEFACT_DIR` environment
  variable (or the `:books_artefact_dir` app env), under the
  content address as the filename (`<sha256-hex>.pdf`). Unset
  (the production default) nothing is written to disk; the
  in-session copy still makes the bytes retrievable by ref.

  Retrieval is integrity-checked on every path: bytes are only
  ever returned when their sha256 equals the requested ref. A
  ref with no bytes held, a missing file, or a hash mismatch is
  a structured error naming the failure — never silent, never
  substituted. Ledger replay cannot rebuild bytes (they are not
  a ledger field, DESIGN §9), so after a restart the disk
  write-through is the durable form; a render whose bytes exist
  in neither place reports `artefact_missing` honestly.
  """

  alias CosmoHost.Books.Store

  @ref_pattern ~r/^sha256:[0-9a-f]{64}$/

  @doc "The configured artefact directory, or nil when disk persistence is off."
  @spec dir() :: String.t() | nil
  def dir do
    case Application.get_env(:cosmo_host, :books_artefact_dir) ||
           System.get_env("BOOKS_ARTEFACT_DIR") do
      d when is_binary(d) and d != "" -> d
      _ -> nil
    end
  end

  @doc "The on-disk path a ref's bytes live at, or nil when disk persistence is off."
  @spec path_for(String.t()) :: String.t() | nil
  def path_for(ref) do
    case {dir(), valid_ref?(ref)} do
      {nil, _} -> nil
      {_, false} -> nil
      {d, true} -> Path.join(d, "#{hex(ref)}.pdf")
    end
  end

  @doc """
  Persist PDF bytes under their content address. Returns
  `{:ok, record}` with the ref, byte size, the disk path (nil
  when disk persistence is off), any write error (reported,
  never raised — the in-session copy still holds the bytes),
  and whether a corrupt on-disk copy was repaired by rewrite.
  """
  @spec persist(binary()) :: {:ok, map()}
  def persist(bytes) when is_binary(bytes) do
    ref = Store.content_ref(bytes)
    # The session copy is best-effort (review F-4): a Store
    # restart mid-render must not crash the render — the disk
    # write-through still runs, and the record says plainly
    # whether the session copy landed.
    session_copy =
      case safely(fn -> Store.put_artefact(ref, bytes) end) do
        {:ok, :ok} -> true
        _ -> false
      end

    {path, write_error, repaired} = write_through(ref, bytes)

    {:ok,
     %{
       "ref" => ref,
       "path" => path,
       "bytes" => byte_size(bytes),
       "verified" => Store.content_ref(bytes) == ref,
       "session_copy" => session_copy,
       "write_error" => write_error,
       "repaired" => repaired
     }}
  end

  @doc """
  Retrieve the bytes held under a content ref, hash-verified.
  The in-session store is checked first, then the disk
  write-through. `{:error, reason}` names the failure:
  `invalid_ref`, `artefact_missing`, or `artefact_integrity`.
  """
  @spec fetch(String.t()) :: {:ok, binary()} | {:error, String.t()}
  def fetch(ref) do
    if valid_ref?(ref) do
      case safely(fn -> Store.get_artefact(ref) end) do
        {:ok, {:ok, bytes}} ->
          case verify(ref, bytes) do
            {:ok, _} = ok ->
              ok

            {:error, _} = integrity_error ->
              # Session bytes that fail verification are never
              # served — but the disk write-through may hold the
              # genuine bytes (review F-13): fall through, and
              # only report the integrity failure when disk has
              # nothing verified either.
              case fetch_from_disk(ref) do
                {:ok, _} = ok -> ok
                {:error, _} -> integrity_error
              end
          end

        _ ->
          fetch_from_disk(ref)
      end
    else
      {:error, "invalid_ref: #{inspect(ref)} is not a sha256 content address"}
    end
  end

  @doc "Whether retrievable, verified bytes exist for a ref (never raises)."
  @spec held?(String.t()) :: boolean()
  def held?(ref), do: match?({:ok, _}, fetch(ref))

  @doc "A status view of one ref: held or not, where, and verified."
  @spec describe(String.t()) :: map()
  def describe(ref) do
    case fetch(ref) do
      {:ok, bytes} ->
        %{
          "ref" => ref,
          "held" => true,
          "verified" => true,
          "bytes" => byte_size(bytes),
          "path" => path_for(ref)
        }

      {:error, reason} ->
        %{"ref" => ref, "held" => false, "verified" => false, "error" => reason}
    end
  end

  # ------------------------------------------------------------------

  defp fetch_from_disk(ref) do
    case path_for(ref) do
      nil ->
        {:error,
         "artefact_missing: no bytes are held for #{ref} in this session and no artefact directory is configured — the render's bytes were not persisted (a pre-W5 render, or a restarted host without the write-through)"}

      path ->
        case File.read(path) do
          {:ok, bytes} -> verify(ref, bytes)
          {:error, _} -> {:error, "artefact_missing: no persisted bytes at #{path} for #{ref}"}
        end
    end
  end

  defp verify(ref, bytes) do
    if Store.content_ref(bytes) == ref do
      {:ok, bytes}
    else
      {:error,
       "artefact_integrity: bytes held for #{ref} hash to #{Store.content_ref(bytes)} — refusing to hand out bytes that do not match their content address"}
    end
  end

  defp write_through(ref, bytes) do
    case path_for(ref) do
      nil ->
        {nil, nil, false}

      path ->
        cond do
          match?({:ok, ^bytes}, File.read(path)) ->
            {path, nil, false}

          File.exists?(path) ->
            # A file exists at the content address but its bytes
            # differ — corrupt or truncated. Rewrite atomically
            # and report the repair; content addressing means the
            # correct bytes are known exactly.
            case atomic_write(path, bytes) do
              :ok -> {path, nil, true}
              {:error, reason} -> {nil, "artefact write failed: #{inspect(reason)}", false}
            end

          true ->
            case atomic_write(path, bytes) do
              :ok -> {path, nil, false}
              {:error, reason} -> {nil, "artefact write failed: #{inspect(reason)}", false}
            end
        end
    end
  end

  # Temp sibling + rename, the assembler's export discipline: a
  # crash mid-write never leaves a truncated artefact at the
  # final path.
  defp atomic_write(path, bytes) do
    tmp = path <> ".tmp-#{System.unique_integer([:positive])}"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, bytes),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end

  # Contain any raise/exit from a collaborator (a Store restart
  # mid-call surfaces as an exit): persistence and retrieval
  # degrade to the disk path, never crash the caller (review F-4).
  defp safely(fun) do
    {:ok, fun.()}
  rescue
    _ -> :raised
  catch
    _, _ -> :raised
  end

  defp valid_ref?(ref), do: is_binary(ref) and Regex.match?(@ref_pattern, ref)
  defp hex(ref), do: String.trim_leading(ref, "sha256:")
end
