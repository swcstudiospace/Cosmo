defmodule CosmoHost.Agent.ToolResult do
  @moduledoc """
  Shaping of large tool results before the model or journal sees them.

  Output within the configured cap is returned unchanged. Above it the result
  keeps a 40% head and a 60% tail, with a marker stating the total and kept
  sizes, and the full text is written to a spillover file outside the
  workspace. The spill path is derived from hashed session and call ids, so a
  hostile or secret-bearing id can never escape the spill directory or appear
  in the path. Directory and file permissions are 0700 and 0600; if the write
  fails the shaped text is returned without a path.

  `shape/1` uses `:agent_result_bytes` (else `Frame.result_cap/0`) and
  `:agent_tool_spill_dir` (else `~/.omega-host/tool-results`). `shape/2` takes
  those, or `:cap`, `:dir`, `:session_id`, `:call_id`, `:workspace`, `:spill`
  and `:write` as options.
  """

  alias CosmoHost.Agent.Frame

  @head_ratio 4
  @total_ratio 10
  @default_dir "~/.omega-host/tool-results"

  @doc "The configured result cap: `:agent_result_bytes`, else `Frame.result_cap/0`."
  @spec cap() :: pos_integer()
  def cap do
    case Application.get_env(:cosmo_host, :agent_result_bytes) do
      limit when is_integer(limit) and limit > 0 -> limit
      _other -> Frame.result_cap()
    end
  end

  @doc "The configured spill directory, outside the workspace by default."
  @spec spill_dir() :: String.t()
  def spill_dir do
    case Application.get_env(:cosmo_host, :agent_tool_spill_dir) do
      dir when is_binary(dir) and dir != "" -> dir
      _other -> Path.expand(@default_dir)
    end
  end

  @doc "Shapes `output` with the configured cap and spill directory."
  @spec shape(binary()) :: String.t()
  def shape(output), do: shape(output, [])

  @doc """
  Shapes `output` to at most `cap` bytes. See the module doc for options.
  """
  @spec shape(binary(), keyword()) :: String.t()
  def shape(output, opts) when is_binary(output) do
    output = String.replace_invalid(output)
    cap = cap(opts)

    if byte_size(output) <= cap do
      output
    else
      path = spill(output, cap, opts)
      layout(output, cap, path)
    end
  end

  defp cap(opts) do
    case Keyword.get(opts, :cap) do
      limit when is_integer(limit) and limit > 0 -> limit
      _other -> cap()
    end
  end

  # The full output outside the workspace, or nil when it cannot be written.
  defp spill(output, _cap, opts) do
    if Keyword.get(opts, :spill) == false do
      nil
    else
      base = Path.expand(Keyword.get(opts, :dir) || spill_dir())
      workspace = Keyword.get(opts, :workspace)

      if inside?(base, workspace), do: nil, else: write(base, output, opts)
    end
  end

  defp write(base, output, opts) do
    session = hash([Keyword.get(opts, :session_id) || "default"])
    call = hash([Keyword.get(opts, :call_id) || "call", Integer.to_string(byte_size(output))])
    body = hash([output])

    dir = Path.join(base, "s-" <> binary_part(session, 0, 16))

    path =
      Path.join(
        dir,
        "r-" <> binary_part(call, 0, 16) <> "-" <> binary_part(body, 0, 16) <> ".txt"
      )

    writer =
      Keyword.get(opts, :write, fn file, content ->
        with :ok <- File.mkdir_p(Path.dirname(file)),
             :ok <- File.chmod(Path.dirname(file), 0o700),
             :ok <- File.write(file, content, [:binary]),
             :ok <- File.chmod(file, 0o600) do
          :ok
        end
      end)

    case safe_write(writer, path, output) do
      :ok -> path
      _other -> nil
    end
  end

  defp safe_write(writer, path, output) do
    writer.(path, output)
  rescue
    _ -> {:error, :spill_failed}
  catch
    _, _ -> {:error, :spill_failed}
  end

  defp inside?(_dir, workspace) when not is_binary(workspace), do: false

  defp inside?(dir, workspace) do
    workspace = Path.expand(workspace)
    dir == workspace or String.starts_with?(dir, workspace <> "/")
  end

  defp hash(parts) do
    :crypto.hash(:sha256, Enum.join(parts, <<0>>)) |> Base.encode16(case: :lower)
  end

  # A cut never splits a UTF-8 character. The head drops a partial trailing
  # character; the tail starts at the next character boundary.
  defp layout(output, cap, path) do
    suffix = Frame.result_marker()
    build(output, cap, path, suffix, 0, 8)
  end

  defp build(output, cap, path, suffix, kept, tries) do
    marker = marker(byte_size(output), kept, path)
    room = cap - byte_size(marker) - byte_size(suffix)

    cond do
      room <= 0 ->
        plain_cut(output, cap)

      true ->
        head_budget = div(room * @head_ratio, @total_ratio)
        tail_budget = room - head_budget
        head = whole_head(binary_part(output, 0, head_budget))
        tail = whole_tail(binary_part(output, byte_size(output) - tail_budget, tail_budget))
        actual = byte_size(head) + byte_size(tail)

        cond do
          actual == kept ->
            head <> marker <> tail <> suffix

          tries == 0 ->
            overflow =
              byte_size(head) + byte_size(marker) + byte_size(tail) + byte_size(suffix) - cap

            tail =
              if overflow > 0,
                do: whole_head(binary_part(tail, 0, max(byte_size(tail) - overflow, 0))),
                else: tail

            head <> marker <> tail <> suffix

          true ->
            build(output, cap, path, suffix, actual, tries - 1)
        end
    end
  end

  defp marker(total, kept, path) do
    saved =
      if is_binary(path),
        do: "; full output saved at #{path}",
        else: "; full output not saved"

    "\n[... truncated: total #{total} bytes, #{kept} bytes kept (40% head, 60% tail)#{saved} ...]\n"
  end

  defp plain_cut(output, cap) do
    marker = Frame.result_marker()
    room = max(cap - byte_size(marker), 0)
    kept = whole_head(binary_part(output, 0, min(room, byte_size(output))))
    kept = if byte_size(kept) + byte_size(marker) <= cap, do: kept <> marker, else: kept
    kept
  end

  defp whole_head(""), do: ""

  defp whole_head(part) do
    if String.valid?(part), do: part, else: whole_head(binary_part(part, 0, byte_size(part) - 1))
  end

  defp whole_tail(""), do: ""

  defp whole_tail(part) do
    if String.valid?(part) do
      part
    else
      case part do
        <<_byte, rest::binary>> -> whole_tail(rest)
        _other -> ""
      end
    end
  end
end
