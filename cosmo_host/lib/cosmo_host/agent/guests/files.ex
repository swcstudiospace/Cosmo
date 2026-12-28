defmodule CosmoHost.Agent.Guests.Files do
  @moduledoc """
  The file operations of `CosmoHost.Agent.Workspace` on a session's guest. Each gives what the
  `fs_*` NIF of the host's workspace gives, so that paths, hashes, shown lines and messages are the
  same in both. Confinement to the work tree is the executor's and the guest's.
  """

  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Guests.Client

  @max_read 1_048_576
  @max_entries 10_000
  @kinds %{"file" => :regular, "directory" => :directory, "link" => :symlink, "other" => :other}

  @doc "As `Native.fs_read/3`; the mode is the executor's to keep."
  def read(session_id, parts, max) do
    limit = min(max, @max_read)
    fields = %{"path" => path(parts), "limit" => limit}

    case request(session_id, "read", fields) do
      {:ok, %{"size" => size}} when is_integer(size) and size > limit ->
        {:error, {:too_large, size}}

      {:ok, %{"size" => size, "data_b64" => data}} when is_integer(size) and is_binary(data) ->
        with {:ok, bytes} <- decode(data),
             true <- byte_size(bytes) == size do
          {:ok, {bytes, 0o644}}
        else
          _ -> {:error, {:io, "the guest gave an answer that cannot be read"}}
        end

      other ->
        fault(other, :changed)
    end
  end

  defp decode(data) do
    case Base.decode64(data) do
      {:ok, bytes} -> {:ok, bytes}
      :error -> :error
    end
  end

  @doc "As `Native.fs_list/2`."
  def list(session_id, parts) do
    fields = %{"path" => path(parts), "limit" => @max_entries}

    case request(session_id, "list", fields) do
      {:ok, %{"truncated" => true}} ->
        {:error, {:io, "the directory has more than #{@max_entries} entries"}}

      {:ok, %{"entries" => entries}} ->
        {:ok,
         for(
           %{"name" => name, "kind" => kind} = entry <- entries,
           do: {name, Map.get(@kinds, kind, :other), Map.get(entry, "size", 0)}
         )}

      other ->
        fault(other, :changed)
    end
  end

  @doc "As `Native.fs_create/4`: a new file with its directories."
  def create(session_id, parts, content), do: write(session_id, parts, content, "absent", :exists)

  @doc "As `Native.fs_replace/5`: compare-and-swap on the content read."
  def replace(session_id, parts, content, expected) do
    hash = :crypto.hash(:sha256, expected) |> Base.encode16(case: :lower)
    write(session_id, parts, content, hash, :changed)
  end

  defp write(session_id, parts, content, expect, conflict) do
    fields = %{
      "path" => path(parts),
      "data_b64" => Base.encode64(content),
      "expect_hash" => expect
    }

    case request(session_id, "write", fields) do
      {:ok, _} -> {:ok, :done}
      other -> fault(other, conflict)
    end
  end

  defp path([]), do: "."
  defp path(parts), do: Enum.join(parts, "/")

  defp request(session_id, op, fields) do
    case Guests.ensure(session_id) do
      {:ok, guest} -> Client.request(guest, op, fields, timeout: 20_000)
      {:error, message} -> {:error, "unavailable", message}
    end
  end

  defp fault({:error, "conflict", _}, conflict), do: {:error, conflict}
  defp fault({:error, "not_a_file", _}, _), do: {:error, :not_regular}
  defp fault({:error, "not_a_directory", _}, _), do: {:error, :not_directory}
  defp fault({:error, "outside_tree", _}, _), do: {:error, :symlink}
  defp fault({:error, _code, message}, _), do: {:error, {:io, message}}
  defp fault(_other, _), do: {:error, {:io, "the guest gave an answer that cannot be read"}}
end
