defmodule CosmoHost.Agent.Tools.Workspace do
  @moduledoc """
  The file tools over the agent workspace. They exist only when a workspace is
  configured; the two that change files wait for the operator.
  """

  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Workspace

  @timeout_ms 30_000

  @spec tools() :: [Tools.tool()]
  def tools do
    if Workspace.root(), do: all(), else: []
  end

  defp all do
    string = %{"type" => "string"}
    integer = %{"type" => "integer", "minimum" => 1}

    [
      tool(
        "workspace_read",
        "read",
        "allow",
        "Read a workspace file: numbered lines and the sha256 of the whole file. " <>
          "offset is the first line (1-based), limit the number of lines (default 2000).",
        %{"path" => string, "offset" => integer, "limit" => integer},
        ["path"],
        &read/2
      ),
      tool(
        "workspace_list",
        "read",
        "allow",
        "List one workspace directory (\".\" is the root).",
        %{"path" => string},
        ["path"],
        &list/2
      ),
      tool(
        "workspace_search",
        "read",
        "allow",
        "Search workspace text files for a regular expression, optionally under path " <>
          "and limited to files matching glob (e.g. *.ex or lib/**/*.{ex,exs}).",
        %{"pattern" => string, "path" => string, "glob" => string},
        ["pattern"],
        &search/2
      ),
      tool(
        "workspace_edit",
        "write",
        "ask",
        "Change lines of a file you have read. hash is its sha256 from workspace_read. " <>
          "edits are [start, end, text] in file order: 1-based inclusive lines shown to " <>
          "you, replaced by text (\"\" deletes); end = start - 1 inserts before start.",
        %{
          "path" => string,
          "hash" => string,
          "edits" => %{"type" => "array", "items" => %{"type" => "array"}}
        },
        ["path", "hash", "edits"],
        &edit/2
      ),
      tool(
        "workspace_write",
        "write",
        "ask",
        "Create a file (hash \"absent\") or replace a whole file whose every line you " <>
          "have read (hash is its sha256). For larger files prefer workspace_edit.",
        %{"path" => string, "hash" => string, "content" => string},
        ["path", "hash", "content"],
        &write/2
      )
    ]
  end

  defp tool(name, class, decision, description, properties, required, run) do
    %{
      name: name,
      class: class,
      decision: decision,
      interruptible: false,
      ends_turn: false,
      required: required,
      description: description,
      schema: %{"type" => "object", "properties" => properties, "required" => required},
      timeout_ms: @timeout_ms,
      run: run
    }
  end

  defp read(%{"path" => path} = args, context) do
    offset = Map.get(args, "offset", 1)
    limit = Map.get(args, "limit")

    if positive?(offset) and (is_nil(limit) or positive?(limit)),
      do: Workspace.read(context.session_id, path, offset, limit),
      else: {:error, "offset and limit must be positive integers"}
  end

  defp read(_args, _context), do: {:error, "path is required"}

  defp positive?(value), do: is_integer(value) and value >= 1

  defp list(%{"path" => path}, _context), do: Workspace.list(path)
  defp list(_args, _context), do: {:error, "path is required"}

  defp search(%{"pattern" => pattern} = args, _context),
    do: Workspace.search(pattern, Map.get(args, "path") || ".", Map.get(args, "glob"))

  defp search(_args, _context), do: {:error, "pattern is required"}

  defp edit(%{"_truncated" => true}, _context), do: truncated()

  defp edit(%{"path" => path, "hash" => hash, "edits" => edits}, context) when is_binary(hash),
    do: Workspace.edit(context.session_id, path, hash, edits)

  defp edit(_args, _context), do: {:error, "path, hash and edits are required"}

  defp write(%{"_truncated" => true}, _context), do: truncated()

  defp write(%{"path" => path, "hash" => hash, "content" => content}, context)
       when is_binary(hash) and is_binary(content),
       do: Workspace.write(context.session_id, path, hash, content)

  defp write(_args, _context), do: {:error, "path, hash and content are required"}

  defp truncated,
    do: {:error, "refused: the arguments were too large and were cut; change less at a time"}
end
