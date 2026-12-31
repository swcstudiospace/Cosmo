defmodule CosmoHost.Agent.Policy do
  @moduledoc """
  The argument-aware policy of tool calls.

  Built in: shell and job commands that delete the filesystem
  root, format disks, write raw devices or fork-bomb are denied; workspace writes under
  `.git/` or to `.env*` files are denied, and under `.github/` asked.

  `config :cosmo_host, :agent_policy` adds rules:

      %{tool: "shell" | :any, arg: "command", match: ~r/.../, action: :deny | :ask, reason: "..."}

  A malformed rule list denies every call that is not a read.

  A `tool_call` is also judged as the tool it names, with its `arguments`: by
  the built-in checks, these rules and the operator's `Policy.Rules`.

  Shell and `job_start` commands are parsed into clauses by
  `CosmoHost.Agent.Policy.ShellClauses`. Its hard-line floors (root and system
  directory deletion, disk formatting, raw device writes, fork bombs,
  recursive permission changes on system directories, host shutdown, writes
  into `/etc` or `/boot`, and downloads piped into a shell) always deny: an
  operator `ask` or `allow` rule cannot lift them. Ordering is explicit:
  hard-line deny wins; then operator deny; then the operator's rules are
  authoritative for non-hard-line calls; ask/allow otherwise apply in order.
  """

  alias CosmoHost.Agent.Policy.{Rules, ShellClauses}

  # Plan mode runs only reads. Writing the plan is what the mode is for, and it
  # touches only the session's own journal, so the core is told it is a read.
  @plan_tool "plan_write"
  @declared [:name, :class, :decision, :interruptible, :ends_turn, :required]

  @shell ["shell", "job_start"]
  @writes ["workspace_edit", "workspace_write"]

  @device ~S"/dev/(?:sd[a-z]|hd[a-z]|vd[a-z]|xvd[a-z]|nvme\d|mmcblk\d|md\d|dm-\d|mapper/|disk/)"

  @type verdict :: :allow | {:ask, String.t()} | {:deny, String.t()}

  @doc "What the core is told about a tool."
  @spec declaration(CosmoHost.Agent.Tools.tool()) :: map()
  def declaration(%{name: @plan_tool, class: "write"} = tool),
    do: %{Map.take(tool, @declared) | class: "read"}

  def declaration(tool), do: Map.take(tool, @declared)

  @doc "Whether a tool of this name and class runs in plan mode, as the core will decide it."
  @spec runs_in_plan?(String.t() | nil, String.t()) :: boolean()
  def runs_in_plan?(class, name),
    do: class == "read" or (class == "write" and name == @plan_tool)

  @spec decide(CosmoHost.Agent.Hook.call(), String.t()) :: verdict()
  def decide(call, _mode) do
    case hardline(call) do
      {:deny, _reason} = verdict ->
        verdict

      :allow ->
        rules = Rules.read(Application.get_env(:cosmo_host, :agent_rules))

        verdicts =
          [builtin(call) | configured(call)] ++
            bridged(call, rules) ++ operator_verdicts(call, rules)

        verdict = strongest(verdicts)

        cond do
          operator_deny?(call, rules) or configured_deny?(call) ->
            verdict

          explicit_operator_allow?(call, rules) and not configured_ask?(call) ->
            :allow

          true ->
            verdict
        end
    end
  end

  # The hard-line floors, which no operator rule can lift.
  defp hardline(%{name: name, args: %{"command" => command}})
       when name in @shell and is_binary(command) do
    case ShellClauses.hardline(command) || dangerous(command) do
      nil -> :allow
      what -> {:deny, "the command #{what}"}
    end
  end

  defp hardline(_call), do: :allow

  # What `tool_call` runs, judged before anyone is asked. An `allow` here never
  # lifts the ask of `tool_call` itself.
  defp bridged(%{name: "tool_call", args: %{"name" => name} = args} = call, rules)
       when is_binary(name) do
    arguments = if is_map(args["arguments"]), do: args["arguments"], else: %{}
    inner = %{call | name: name, args: arguments}

    [hardline(inner), builtin(inner), operator_rule(name, rules) | configured(inner)]
  end

  defp bridged(_call, _rules), do: []

  defp operator_verdicts(call, rules) do
    case operator_decision(call.name, rules) do
      {:decision, :deny, reason} -> [{:deny, reason}]
      {:decision, :ask, reason} -> [{:ask, reason}]
      _ -> []
    end
  end

  defp operator_rule(name, rules) do
    case operator_decision(name, rules) do
      {:decision, :deny, reason} -> {:deny, reason}
      {:decision, :ask, reason} -> {:ask, reason}
      _ -> :allow
    end
  end

  defp operator_decision(name, {:ok, rules}) do
    case Map.get(rules, name) do
      "deny" -> {:decision, :deny, "the agent rules deny #{name}"}
      "ask" -> {:decision, :ask, "the agent rules ask before #{name}"}
      "allow" -> {:decision, :allow, "the agent rules allow #{name}"}
      _other -> :none
    end
  end

  defp operator_decision(_name, {:error, _reason}),
    do: {:decision, :deny, "the agent rules cannot be read"}

  defp explicit_operator_allow?(call, rules) do
    case operator_decision(call.name, rules) do
      {:decision, :allow, _reason} -> true
      _ -> false
    end
  end

  defp operator_deny?(call, rules) do
    match?({:decision, :deny, _}, operator_decision(call.name, rules)) or
      bridged_operator_deny?(call, rules)
  end

  defp bridged_operator_deny?(%{name: "tool_call", args: %{"name" => name}}, rules)
       when is_binary(name) do
    match?({:decision, :deny, _}, operator_decision(name, rules))
  end

  defp bridged_operator_deny?(_call, _rules), do: false

  defp configured_ask?(call) do
    Enum.any?(configured(call), &match?({:ask, _}, &1)) or bridged_configured?(call, :ask)
  end

  defp configured_deny?(call) do
    Enum.any?(configured(call), &match?({:deny, _}, &1)) or bridged_configured?(call, :deny)
  end

  defp bridged_configured?(%{name: "tool_call", args: %{"name" => name} = args} = call, action)
       when is_binary(name) do
    arguments = if is_map(args["arguments"]), do: args["arguments"], else: %{}
    inner = %{call | name: name, args: arguments}

    Enum.any?(configured(inner), fn {verdict, _reason} -> verdict == action end)
  end

  defp bridged_configured?(_call, _action), do: false

  defp strongest(verdicts) do
    Enum.find(verdicts, &match?({:deny, _}, &1)) ||
      Enum.find(verdicts, :allow, &match?({:ask, _}, &1))
  end

  # ------------------------------------------------------------------
  # Built in

  defp builtin(%{name: name}) when name in @shell, do: :allow

  defp builtin(%{name: name, args: %{"path" => path}})
       when name in @writes and is_binary(path) do
    parts = path |> Path.expand("/") |> String.downcase() |> Path.split()

    cond do
      ".git" in parts ->
        {:deny, "writing under .git/ is not allowed"}

      String.starts_with?(List.last(parts), ".env") ->
        {:deny, "writing .env files is not allowed"}

      ".github" in parts ->
        {:ask, "writes under .github/"}

      true ->
        :allow
    end
  end

  defp builtin(_call), do: :allow

  defp dangerous(command) do
    command = unquoted(command)

    cond do
      Regex.match?(~r/([^\s;&|(){}]+)\s*\(\s*\)\s*\{\s*\1\s*\|\s*\1(?=[\s;&|}])/, command) ->
        "is a fork bomb"

      formats_disk?(command) ->
        "formats or repartitions a disk"

      writes_device?(command) ->
        "writes a raw device"

      command |> String.split(~r/[;&|\n()`]+/) |> Enum.any?(&deletes_root?/1) ->
        "deletes the filesystem root"

      true ->
        nil
    end
  end

  # What the shell makes of the words: `$IFS` separates them and quoting
  # (`"x"`, `'x'`, `$'x'`, `\x`) drops out.
  defp unquoted(command) do
    command
    |> String.replace(~r/\$\{IFS\}|\$IFS\b/, " ")
    |> String.replace(~r/\$(?=["'])|\\\n|["'\\]/, "")
  end

  defp formats_disk?(command) do
    Regex.match?(
      ~r/(?:^|[\s;&|(`\/])(?:mkfs(?:\.[a-z0-9]+)?|mke2fs|mkswap|wipefs)(?=\s|$)/,
      command
    ) or
      Regex.match?(
        ~r/(?:^|[\s;&|(`\/])(?:s?fdisk|cfdisk|s?gdisk|parted)\s[^;&|\n]*\/dev\//,
        command
      )
  end

  defp writes_device?(command) do
    # Every operand of these is written; `cp` and the like write only the last.
    before = ~S"(?:>\|?\s*|\bof=|\b(?:tee|shred|blkdiscard)[ \t]+(?:[^\s;&|]+[ \t]+)*)"
    copy = ~S"\b(?:cp|mv|install|rsync)[ \t]+(?:[^\s;&|]+[ \t]+)*"
    # Options and words that may expand to nothing can follow the destination.
    trailing = ~S"(?:(?:-S|--suffix)[ \t]+\S+|-\S+|\$\w+|\$\{\w+\}|\$\([^)]*\))"
    last = ~S"[^\s;&|()<>`]*(?=(?:[ \t]+" <> trailing <> ~S")*[ \t]*(?:$|[;&|)}\n`<>#]|\d+>))"

    Regex.match?(Regex.compile!(before <> @device), command) or
      Regex.match?(Regex.compile!(copy <> @device <> last), command)
  end

  defp deletes_root?(segment) do
    words = String.split(segment)
    rm_root?(words) or find_root?(words)
  end

  defp rm_root?(words) do
    case Enum.drop_while(words, &(Path.basename(&1) != "rm")) do
      [_rm | rest] ->
        "--no-preserve-root" in rest or
          (Enum.any?(rest, &recursive?/1) and Enum.any?(rest, &root?/1))

      [] ->
        false
    end
  end

  # A `find` from the root that deletes what it matches, itself or through `rm`.
  defp find_root?(words) do
    case Enum.drop_while(words, &(Path.basename(&1) != "find")) do
      [_find | rest] ->
        {starts, expression} =
          rest
          |> Enum.drop_while(&(&1 in ["-H", "-L", "-P"]))
          |> Enum.split_while(&(not String.starts_with?(&1, "-")))

        Enum.any?(starts, &root?/1) and deleting?(expression)

      [] ->
        false
    end
  end

  defp deleting?(expression) do
    "-delete" in expression or
      (Enum.any?(expression, &(&1 in ["-exec", "-execdir", "-ok", "-okdir"])) and
         Enum.any?(expression, &(Path.basename(&1) == "rm")))
  end

  defp recursive?(flag),
    do: flag == "--recursive" or Regex.match?(~r/\A-[a-zA-Z]*[rR]/, flag)

  # The operand names the root or only globs under it, once `.`, `..` and
  # extra slashes are resolved.
  defp root?("/" <> _ = path) do
    [_root | parts] = path |> Path.expand() |> Path.split()
    Enum.all?(parts, &Regex.match?(~r/\A\.?[*?]+\z/, &1))
  end

  defp root?(_word), do: false

  # ------------------------------------------------------------------
  # Configured

  defp configured(call) do
    rules = Application.get_env(:cosmo_host, :agent_policy) || []

    if is_list(rules) and Enum.all?(rules, &rule?/1) do
      for %{action: action, reason: reason} = rule <- rules, matches?(rule, call) do
        {action, reason}
      end
    else
      if call.class == "read",
        do: [],
        else: [{:deny, "the configured agent policy is malformed"}]
    end
  end

  defp rule?(%{tool: tool, arg: arg, match: %Regex{}, action: action, reason: reason}) do
    (tool == :any or is_binary(tool)) and (is_binary(arg) or (is_atom(arg) and arg != nil)) and
      action in [:deny, :ask] and is_binary(reason)
  end

  defp rule?(_rule), do: false

  defp matches?(%{tool: tool, arg: arg, match: match}, call) do
    (tool == :any or tool == call.name) and
      case Map.get(call.args, to_string(arg)) do
        nil -> false
        value when is_binary(value) -> Regex.match?(match, value)
        value -> Regex.match?(match, Jason.encode!(value))
      end
  end
end
