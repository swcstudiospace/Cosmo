defmodule CosmoHost.Agent.BlobStore do
  @moduledoc """
  A content-addressed store for oversized tool outputs and media.

      config :cosmo_host, :agent_blob_dir, "~/.omega-host/blobs"

  Every blob is named by the lower-case hex SHA-256 of its bytes and written
  under `blob_dir/<first two hex>/<digest>`, mode 0600, directories 0700. Two
  identical payloads share one file. Journal records reference a blob instead of
  carrying its bytes:

      %{
        "kind" => "tool_result",
        "content" => "[externalized blob sha256:<digest> bytes:<n>]",
        "blob" => %{"sha256" => "<digest>", "bytes" => n}
      }

  `content/1` and `restore/1` read the bytes back; a missing or damaged blob
  degrades to the stored marker rather than raising. The threshold is
  `:agent_blob_threshold_bytes` (default 131_072, above the kernel's 65_536-byte
  result cap so ordinary shaped tool results stay inline).
  """

  @threshold 131_072
  @max_blob 64 * 1_048_576
  @digest ~r/\A[0-9a-f]{64}\z/

  @doc "The blob directory."
  @spec root() :: String.t()
  def root do
    Application.get_env(:cosmo_host, :agent_blob_dir) ||
      Path.expand("~/.omega-host/blobs")
  end

  @doc "The size above which a record's content is externalized."
  @spec threshold() :: non_neg_integer()
  def threshold do
    case Application.get_env(:cosmo_host, :agent_blob_threshold_bytes, @threshold) do
      n when is_integer(n) and n >= 0 -> n
      _other -> @threshold
    end
  end

  @doc "The SHA-256 digest of `data`, lower-case hex."
  @spec digest(binary()) :: String.t()
  def digest(data) when is_binary(data),
    do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  @doc "Whether `digest` is a valid SHA-256 hex digest."
  @spec digest?(term()) :: boolean()
  def digest?(digest), do: is_binary(digest) and Regex.match?(@digest, digest)

  @doc "The path of `digest` in the store."
  @spec path(String.t()) :: String.t()
  def path(digest) do
    Path.join([root(), String.slice(digest, 0, 2), digest])
  end

  @doc "Whether `digest` exists in the store."
  @spec exists?(String.t()) :: boolean()
  def exists?(digest), do: digest?(digest) and File.regular?(path(digest))

  @doc """
  Store `data` content-addressed. An existing identical blob is reused and
  never rewritten; the write is atomic and durable.
  """
  @spec put(binary(), keyword()) ::
          {:ok, %{String.t() => term()}} | {:error, term()}
  def put(data, opts \\ [])

  def put(data, _opts) when is_binary(data) do
    cond do
      byte_size(data) > @max_blob ->
        {:error, :blob_too_large}

      true ->
        sha = digest(data)
        file = path(sha)

        case File.stat(file) do
          {:ok, %{type: :regular, size: size}} when size == byte_size(data) ->
            {:ok, blob(sha, byte_size(data))}

          {:ok, %{type: :regular}} ->
            write(data, sha)

          {:ok, _other} ->
            {:error, :unsafe_path}

          {:error, :enoent} ->
            write(data, sha)

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  def put(_data, _opts), do: {:error, :invalid_blob}

  defp write(data, sha) do
    file = path(sha)
    dir = Path.dirname(file)
    draft = file <> ".new." <> Integer.to_string(System.unique_integer([:positive]))

    with :ok <- mkdir(dir),
         :ok <- File.write(draft, data, [:exclusive, :sync]),
         :ok <- File.chmod(draft, 0o600),
         :ok <- File.rename(draft, file),
         :ok <- sync_dir(dir) do
      {:ok, blob(sha, byte_size(data))}
    else
      {:error, _} = error ->
        _ = File.rm(draft)
        error
    end
  end

  defp mkdir(dir) do
    with :ok <- File.mkdir_p(Path.dirname(dir)),
         :ok <- File.chmod(root(), 0o700),
         :ok <- File.mkdir_p(dir),
         do: File.chmod(dir, 0o700)
  end

  defp sync_dir(dir) do
    case :file.open(dir, [:read, :raw, :directory]) do
      {:ok, fd} ->
        result = :file.sync(fd)
        _ = :file.close(fd)
        result

      {:error, _} = error ->
        error
    end
  end

  @doc "Read a blob's bytes by digest."
  @spec get(String.t()) :: {:ok, binary()} | {:error, :invalid_digest | term()}
  def get(sha) when is_binary(sha) do
    if digest?(sha), do: File.read(path(sha)), else: {:error, :invalid_digest}
  end

  def get(_sha), do: {:error, :invalid_digest}

  @doc "Remove one blob from the store."
  @spec delete(String.t()) :: :ok | {:error, term()}
  def delete(sha) when is_binary(sha) do
    if digest?(sha) do
      case File.rm(path(sha)) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        {:error, _} = error -> error
      end
    else
      {:error, :invalid_digest}
    end
  end

  def delete(_sha), do: {:error, :invalid_digest}

  @doc """
  Externalize `record["content"]` when it is a binary larger than the threshold
  (or `:threshold` in `opts`), returning the record with a `"blob"` reference.
  Small content, non-binary content and failures leave the record unchanged.
  """
  @spec maybe_externalize(map(), keyword()) :: map()
  def maybe_externalize(%{} = record, opts \\ []) do
    threshold = Keyword.get(opts, :threshold, threshold())
    content = record["content"]

    cond do
      is_map(record["blob"]) ->
        record

      is_binary(content) and byte_size(content) > threshold ->
        case put(content) do
          {:ok, %{"sha256" => sha, "bytes" => bytes}} ->
            record
            |> Map.put("content", marker(sha, bytes))
            |> Map.put("blob", %{"sha256" => sha, "bytes" => bytes})

          {:error, _reason} ->
            record
        end

      true ->
        record
    end
  end

  @doc "Force externalization of `record[\"content\"]`, whatever its size."
  @spec externalize(map(), keyword()) :: {:ok, map()} | {:error, term()}
  def externalize(%{} = record, _opts \\ []) do
    content = record["content"]

    if is_binary(content) do
      case put(content) do
        {:ok, %{"sha256" => sha, "bytes" => bytes}} ->
          {:ok,
           record
           |> Map.put("content", marker(sha, bytes))
           |> Map.put("blob", %{"sha256" => sha, "bytes" => bytes})}

        error ->
          error
      end
    else
      {:ok, record}
    end
  end

  @doc "The stored bytes of a record, read back from its blob when it has one."
  @spec content(map() | binary() | term()) :: binary()
  def content(%{"blob" => %{"sha256" => sha}} = record) do
    case get(sha) do
      {:ok, data} ->
        data

      _error ->
        case record["content"] do
          text when is_binary(text) -> text
          _other -> ""
        end
    end
  end

  def content(%{"spill" => %{"sha256" => sha}} = record) do
    # The reference is record-controlled: only a well-formed digest is
    # ever resolved against the store (as Spill.reference?/1 does);
    # anything else, and any lookup failure, falls back to the inline
    # reference text the record carries.
    if digest?(sha) do
      case get(sha) do
        {:ok, data} ->
          data

        _error ->
          case record["content"] do
            text when is_binary(text) -> text
            _other -> ""
          end
      end
    else
      case record["content"] do
        text when is_binary(text) -> text
        _other -> ""
      end
    end
  end

  def content(%{"content" => content}) when is_binary(content), do: content
  def content(content) when is_binary(content), do: content
  def content(_other), do: ""

  @doc "The record with its externalized content restored, when a blob exists."
  @spec restore(map()) :: map()
  def restore(%{"blob" => %{"sha256" => sha}} = record) do
    case get(sha) do
      {:ok, data} -> Map.put(record, "content", data)
      _error -> record
    end
  end

  def restore(%{} = record), do: record

  @doc "The digest a record references, or `nil`."
  @spec digest_of(map()) :: String.t() | nil
  def digest_of(%{"blob" => %{"sha256" => sha}}), do: sha
  def digest_of(_record), do: nil

  defp marker(sha, bytes), do: "[externalized blob sha256:#{sha} bytes:#{bytes}]"
  defp blob(sha, bytes), do: %{"sha256" => sha, "bytes" => bytes, "path" => path(sha)}
end
