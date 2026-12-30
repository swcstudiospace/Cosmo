defmodule CosmoHost.Agent.Tools.Shell do
  @moduledoc """
  `shell` and the background job tools, run by `CosmoHost.Agent.Jobs` in its
  jail. They exist only with a workspace and a working `bwrap`, or with guests
  configured, where they run in the session's own guest. Starting a command
  waits for the operator.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Jobs
  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Workspace

  @shell_timeout_ms 120_000
  @max_shell_timeout_ms 600_000
  @job_timeout_ms 3_600_000
  @max_job_timeout_ms 86_400_000
  @wait_ms 30_000
  @max_wait_ms 600_000
  @max_command 65_536

  @spec tools() :: [Tools.tool()]
  def tools do
    if Guests.enabled?() or Workspace.allowed() != [] do
      with root when is_binary(root) <- probe_root(),
           {:ok, _bwrap} <- Jobs.sandbox(root) do
        all()
      else
        _ -> []
      end
    else
      []
    end
  end

  # The directory the sandbox probe runs in: the default root, else the first
  # allowed one.
  defp probe_root do
    cond do
      Guests.enabled?() ->
        Guests.work()

      root = root() ->
        root

      true ->
        case Workspace.allowed() do
          [%{path: path} | _] -> path
          [] -> nil
        end
    end
  end

  defp all do
    string = %{"type" => "string"}
    integer = %{"type" => "integer", "minimum" => 0}

    [
      tool(
        "shell",
        "execute",
        "ask",
        "Run a shell command in the workspace and wait for it: no network, only the " <>
          "workspace is writable. timeout_ms defaults to 2 minutes, at most 10.",
        %{"command" => string, "timeout_ms" => integer},
        ["command"],
        &shell/2
      ),
      tool(
        "job_start",
        "execute",
        "ask",
        "Start a shell command in the background, in the same sandbox as shell. You are " <>
          "told when it ends. timeout_ms defaults to 1 hour, at most 24.",
        %{"command" => string, "timeout_ms" => integer},
        ["command"],
        &job_start/2
      ),
      %{
        tool(
          "job_wait",
          "read",
          "allow",
          "Wait for a background job (wait_ms defaults to 30 seconds, at most 10 minutes) " <>
            "and get its status and the output you have not read.",
          %{"id" => string, "wait_ms" => integer},
          ["id"],
          &job_wait/2
        )
        | interruptible: true
      },
      tool(
        "job_kill",
        "execute",
        "allow",
        "Kill one of your background jobs.",
        %{"id" => string},
        ["id"],
        &job_kill/2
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
      # Past the longest the command or the wait may take.
      timeout_ms: @max_shell_timeout_ms + 60_000,
      run: run
    }
  end

  defp shell(args, context) do
    with {:ok, root, command} <- prepare(args, context),
         {:ok, timeout} <- duration(args, "timeout_ms", @shell_timeout_ms, @max_shell_timeout_ms),
         {:ok, result} <-
           Jobs.run(context.session_id, root, command, max(timeout, 1), stream_opts(context)) do
      text =
        Jobs.describe(result.status) <>
          "\n" <>
          Jobs.section("stdout", result.stdout) <> Jobs.section("stderr", result.stderr)

      if result.status == {:exit, 0}, do: {:ok, text}, else: {:error, text}
    end
  end

  defp job_start(args, context) do
    with {:ok, root, command} <- prepare(args, context),
         {:ok, timeout} <- duration(args, "timeout_ms", @job_timeout_ms, @max_job_timeout_ms),
         {:ok, id} <-
           Jobs.start(context.session_id, root, command, max(timeout, 1), stream_opts(context)) do
      # So that a restart that loses the job can say so.
      _ = Agent.job_started(context.session_id, id, command)
      {:ok, "started #{id}"}
    end
  end

  defp job_wait(%{"id" => id} = args, context) when is_binary(id) do
    with {:ok, wait} <- duration(args, "wait_ms", @wait_ms, @max_wait_ms),
         {:ok, result} <- Jobs.wait(context.session_id, id, wait) do
      {:ok,
       "#{result.id}: #{Jobs.describe(result.status)}\n" <>
         Jobs.section("stdout", result.stdout) <> Jobs.section("stderr", result.stderr)}
    end
  end

  defp job_wait(_args, _context), do: {:error, "id is required"}

  defp job_kill(%{"id" => id}, context) when is_binary(id) do
    with :ok <- Jobs.kill(context.session_id, id) do
      _ = Agent.job_ended(context.session_id, id, nil)
      {:ok, "killed #{id}"}
    end
  end

  defp job_kill(_args, _context), do: {:error, "id is required"}

  # The tool call id, when the context carries one: ToolStream keys its streams
  # by it. Absent, the job runner uses the job's own id.
  defp stream_opts(context) do
    case Map.get(context, :call_id) do
      id when is_binary(id) and id != "" -> [call_id: id]
      _ -> []
    end
  end

  defp prepare(%{"command" => command}, context)
       when is_binary(command) and command != "" and byte_size(command) <= @max_command do
    cond do
      String.contains?(command, <<0>>) -> {:error, "command must not contain NUL"}
      root = root(context) -> {:ok, root, command}
      true -> {:error, "no workspace is configured"}
    end
  end

  defp prepare(_args, _context), do: {:error, "command must be a non-empty string"}

  # The calling session's own workspace, unless guests give each one its guest.
  defp root(context) when is_map(context) do
    if Guests.enabled?(),
      do: Guests.work(),
      else: Workspace.root_for(Map.get(context, :session_id))
  end

  defp root(_context), do: root()

  defp root, do: if(Guests.enabled?(), do: Guests.work(), else: Workspace.root())

  # A longer request than the limit is given the limit.
  defp duration(args, key, default, most) do
    case Map.get(args, key) do
      nil -> {:ok, default}
      value when is_integer(value) and value >= 0 -> {:ok, min(value, most)}
      _ -> {:error, "#{key} must be a non-negative integer"}
    end
  end
end
