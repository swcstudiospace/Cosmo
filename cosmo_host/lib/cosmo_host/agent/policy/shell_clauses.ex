defmodule CosmoHost.Agent.Policy.ShellClauses do
  @moduledoc """
  Parses a shell or job command into clauses and finds hard-line dangers.

  Each clause records its executable, arguments and redirections. Quotes,
  escapes, line continuations, `$IFS`, command substitution and the shell
  separators (`;`, `&&`, `||`, `|`, `&`, newlines, `(`, `)`) are handled, so a
  destructive command hidden in the second clause of a compound command is
  still seen as its own clause.

  `hardline/1` returns a reason phrase for commands that the policy floors
  deny whatever the operator's rules say: deleting `/` or a system directory,
  formatting or repartitioning a disk, writing a raw device, fork bombs,
  recursive permission changes on a system directory, shutting the host down,
  writing into `/etc` or `/boot`, and piping a download into a shell.
  """

  @type redirect :: %{
          fd: String.t() | nil,
          op: String.t(),
          target: String.t() | nil,
          kind: :write | :read | :fd
        }

  @type clause :: %{
          exe: String.t() | nil,
          argv: [String.t()],
          args: [String.t()],
          redirects: [redirect()],
          piped_in: boolean(),
          nested: boolean()
        }

  @critical ~w(etc usr boot bin sbin lib lib64 var opt root proc sys)
  @write_dirs ~w(etc boot)
  @shells ~w(sh bash zsh dash ksh fish csh tcsh)
  @downloaders ~w(curl wget fetch)
  @wrappers ~w(sudo doas env command exec nohup nice ionice time timeout setsid)
  @device ~S"/dev/(?:sd[a-z]|hd[a-z]|vd[a-z]|xvd[a-z]|nvme\d|mmcblk\d|md\d|dm-\d|mapper/|disk/)"

  @doc "The clauses of a shell command, nested command substitutions included."
  @spec clauses(String.t()) :: [clause()]
  def clauses(command) when is_binary(command) do
    {tokens, nested} = tokenize(command)
    build(tokens, [], [], [], nil, false) ++ nested
  end

  @doc "The hard-line reason phrase of a command, or nil when it is not hard-line."
  @spec hardline(String.t()) :: String.t() | nil
  def hardline(command) when is_binary(command) do
    clauses = clauses(command)

    cond do
      fork_bomb?(command) -> "is a fork bomb"
      reason = Enum.find_value(clauses, &clause_reason/1) -> reason
      reason = pipe_reason(clauses) -> reason
      true -> nil
    end
  end

  def hardline(_command), do: nil

  # ------------------------------------------------------------------
  # Clauses

  defp build([], clauses, words, redirs, pending, piped) do
    redirs = finish_redir(redirs, pending)
    Enum.reverse(flush_clause(clauses, words, redirs, piped))
  end

  defp build([{:word, word} | rest], clauses, words, redirs, pending, piped) do
    case pending do
      nil -> build(rest, clauses, [word | words], redirs, nil, piped)
      redir -> build(rest, clauses, words, [Map.put(redir, :target, word) | redirs], nil, piped)
    end
  end

  defp build([{:redir, fd, op} | rest], clauses, words, redirs, pending, piped) do
    redirs = finish_redir(redirs, pending)
    redir = %{fd: fd, op: op, target: nil, kind: redirect_kind(op)}
    build(rest, clauses, words, redirs, redir, piped)
  end

  defp build([{:op, op} | rest], clauses, words, redirs, pending, piped) do
    redirs = finish_redir(redirs, pending)
    clauses = flush_clause(clauses, words, redirs, piped)
    build(rest, clauses, [], [], nil, op in ["|", "|&"])
  end

  defp finish_redir(redirs, nil), do: redirs
  defp finish_redir(redirs, pending), do: [pending | redirs]

  defp flush_clause(clauses, [], [], _piped), do: clauses

  defp flush_clause(clauses, words, redirs, piped) do
    argv = words |> Enum.reverse() |> expand_ifs()
    exe = List.first(argv)
    args = tl_safe(argv)

    clause = %{
      exe: exe,
      argv: argv,
      args: args,
      redirects: Enum.reverse(redirs),
      piped_in: piped,
      nested: false
    }

    [clause | clauses]
  end

  defp tl_safe([]), do: []
  defp tl_safe([_head | tail]), do: tail

  defp expand_ifs(words) do
    Enum.flat_map(words, fn word ->
      replaced =
        word
        |> String.replace("${IFS}", " ")
        |> String.replace("$IFS", " ")

      if replaced == word,
        do: [word],
        else: String.split(replaced, ~r/\s+/, trim: true)
    end)
  end

  defp redirect_kind(">&"), do: :fd
  defp redirect_kind("<>"), do: :write

  defp redirect_kind(op) do
    if String.starts_with?(op, "<"), do: :read, else: :write
  end

  # ------------------------------------------------------------------
  # Tokenizer

  defp tokenize(command), do: scan(command, [], [], false, [])

  defp scan(<<>>, tokens, parts, started, nested) do
    tokens = flush_word(tokens, parts, started)
    {Enum.reverse(tokens), nested}
  end

  defp scan(<<"\r\n", rest::binary>>, tokens, parts, started, nested) do
    tokens = flush_word(tokens, parts, started)
    scan(rest, [{:op, "\n"} | tokens], [], false, nested)
  end

  defp scan(<<"\n", rest::binary>>, tokens, parts, started, nested) do
    tokens = flush_word(tokens, parts, started)
    scan(rest, [{:op, "\n"} | tokens], [], false, nested)
  end

  defp scan(<<" ", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, flush_word(tokens, parts, started), [], false, nested)
  end

  defp scan(<<"\t", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, flush_word(tokens, parts, started), [], false, nested)
  end

  # A comment starts a word only at the start of a word.
  defp scan(<<"#", rest::binary>>, tokens, parts, false, nested) do
    scan(skip_comment(rest), tokens, parts, false, nested)
  end

  # ANSI-C quoting: $'...'
  defp scan(<<"$'", rest::binary>>, tokens, parts, _started, nested) do
    {content, rest} = take_ansi(rest, [])
    scan(rest, tokens, [content | parts], true, nested)
  end

  defp scan(<<"'", rest::binary>>, tokens, parts, _started, nested) do
    {content, rest} = take_single(rest)
    scan(rest, tokens, [content | parts], true, nested)
  end

  defp scan(<<"\"", rest::binary>>, tokens, parts, _started, nested) do
    {content, rest} = take_double(rest, [])
    scan(rest, tokens, [content | parts], true, nested)
  end

  # Line continuation joins words without a break.
  defp scan(<<"\\\n", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, tokens, parts, started, nested)
  end

  defp scan(<<"\\", rest::binary>>, tokens, parts, _started, nested) do
    case rest do
      <<>> ->
        scan(<<>>, tokens, ["\\" | parts], true, nested)

      <<c, rest::binary>> ->
        scan(rest, tokens, [<<c>> | parts], true, nested)
    end
  end

  # Command substitution.
  defp scan(<<"$(", rest::binary>>, tokens, parts, _started, nested) do
    {inner, rest} = take_balanced(rest, 0, [])
    nested = nested ++ nested_clauses(inner)
    scan(rest, tokens, add_parts(parts, ["$(", inner, ")"]), true, nested)
  end

  defp scan(<<"`", rest::binary>>, tokens, parts, _started, nested) do
    {inner, rest} = take_backtick(rest, [])
    nested = nested ++ nested_clauses(inner)
    scan(rest, tokens, add_parts(parts, ["`", inner, "`"]), true, nested)
  end

  # Process substitution.
  defp scan(<<"<(", rest::binary>>, tokens, parts, _started, nested) do
    {inner, rest} = take_balanced(rest, 0, [])
    nested = nested ++ nested_clauses(inner)
    scan(rest, tokens, add_parts(parts, ["<(", inner, ")"]), true, nested)
  end

  defp scan(<<">(", rest::binary>>, tokens, parts, _started, nested) do
    {inner, rest} = take_balanced(rest, 0, [])
    nested = nested ++ nested_clauses(inner)
    scan(rest, tokens, add_parts(parts, [">(", inner, ")"]), true, nested)
  end

  # Separators.
  defp scan(<<"&&", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "&&"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"&>>", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:redir, nil, "&>>"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"&>", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:redir, nil, "&>"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"&", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "&"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"||", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "||"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"|&", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "|&"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"|", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "|"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<";", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, ";"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"(", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, "("} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<")", rest::binary>>, tokens, parts, started, nested) do
    scan(rest, [{:op, ")"} | flush_word(tokens, parts, started)], [], false, nested)
  end

  defp scan(<<"{", rest::binary>>, tokens, _parts, false, nested) do
    scan(rest, [{:op, "{"} | tokens], [], false, nested)
  end

  defp scan(<<"}", rest::binary>>, tokens, _parts, false, nested) do
    scan(rest, [{:op, "}"} | tokens], [], false, nested)
  end

  # Redirections.
  defp scan(<<">>", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, ">>", tokens, parts, started, nested)
  end

  defp scan(<<">|", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, ">|", tokens, parts, started, nested)
  end

  defp scan(<<">&", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, ">&", tokens, parts, started, nested)
  end

  defp scan(<<">", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, ">", tokens, parts, started, nested)
  end

  defp scan(<<"<<<", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, "<<<", tokens, parts, started, nested)
  end

  defp scan(<<"<<-", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, "<<-", tokens, parts, started, nested)
  end

  defp scan(<<"<<", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, "<<", tokens, parts, started, nested)
  end

  defp scan(<<"<>", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, "<>", tokens, parts, started, nested)
  end

  defp scan(<<"<", rest::binary>>, tokens, parts, started, nested) do
    redirect(rest, "<", tokens, parts, started, nested)
  end

  defp scan(<<c, rest::binary>>, tokens, parts, _started, nested) do
    scan(rest, tokens, [<<c>> | parts], true, nested)
  end

  defp add_parts(parts, texts), do: Enum.reverse(texts) ++ parts

  defp flush_word(tokens, _parts, false), do: tokens

  defp flush_word(tokens, parts, true) do
    word = parts |> Enum.reverse() |> IO.iodata_to_binary()
    [{:word, word} | tokens]
  end

  defp redirect(rest, op, tokens, parts, started, nested) do
    tokens = flush_word(tokens, parts, started)
    {fd, tokens} = pop_fd(tokens)
    scan(rest, [{:redir, fd, op} | tokens], [], false, nested)
  end

  defp pop_fd([{:word, word} | rest] = tokens) do
    if Regex.match?(~r/\A\d{1,2}\z/, word), do: {word, rest}, else: {nil, tokens}
  end

  defp pop_fd(tokens), do: {nil, tokens}

  defp skip_comment(<<>>), do: <<>>
  defp skip_comment(<<"\n", _::binary>> = rest), do: rest
  defp skip_comment(<<_c, rest::binary>>), do: skip_comment(rest)

  # ------------------------------------------------------------------
  # Quotes and substitutions

  defp take_single(rest) do
    case :binary.match(rest, "'") do
      {pos, 1} ->
        {binary_part(rest, 0, pos), binary_part(rest, pos + 1, byte_size(rest) - pos - 1)}

      :nomatch ->
        {rest, ""}
    end
  end

  defp take_double(<<>>, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), ""}

  defp take_double(<<"\"", rest::binary>>, acc),
    do: {IO.iodata_to_binary(Enum.reverse(acc)), rest}

  defp take_double(<<"\\", c, rest::binary>>, acc) when c in [34, 92, 36, 96] do
    take_double(rest, [<<c>> | acc])
  end

  defp take_double(<<"\\", c, rest::binary>>, acc) do
    take_double(rest, [<<"\\", c>> | acc])
  end

  defp take_double(<<c, rest::binary>>, acc), do: take_double(rest, [<<c>> | acc])

  defp take_ansi(<<>>, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), ""}
  defp take_ansi(<<"'", rest::binary>>, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), rest}
  defp take_ansi(<<"\\n", rest::binary>>, acc), do: take_ansi(rest, ["\n" | acc])
  defp take_ansi(<<"\\t", rest::binary>>, acc), do: take_ansi(rest, ["\t" | acc])
  defp take_ansi(<<"\\r", rest::binary>>, acc), do: take_ansi(rest, ["\r" | acc])
  defp take_ansi(<<"\\", c, rest::binary>>, acc), do: take_ansi(rest, [<<c>> | acc])
  defp take_ansi(<<c, rest::binary>>, acc), do: take_ansi(rest, [<<c>> | acc])

  defp take_backtick(<<>>, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), ""}

  defp take_backtick(<<"`", rest::binary>>, acc) do
    {IO.iodata_to_binary(Enum.reverse(acc)), rest}
  end

  defp take_backtick(<<"\\", c, rest::binary>>, acc) when c in [96, 92] do
    take_backtick(rest, [<<c>> | acc])
  end

  defp take_backtick(<<c, rest::binary>>, acc), do: take_backtick(rest, [<<c>> | acc])

  defp take_balanced(<<>>, _depth, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), ""}

  defp take_balanced(<<"\\", c, rest::binary>>, depth, acc) do
    take_balanced(rest, depth, [<<"\\", c>> | acc])
  end

  defp take_balanced(<<"'", rest::binary>>, depth, acc) do
    {content, rest} = take_single(rest)
    take_balanced(rest, depth, [<<"'", content::binary, "'">> | acc])
  end

  defp take_balanced(<<"\"", rest::binary>>, depth, acc) do
    {content, rest} = take_double(rest, [])
    take_balanced(rest, depth, [<<"\"", content::binary, "\"">> | acc])
  end

  defp take_balanced(<<"(", rest::binary>>, depth, acc) do
    take_balanced(rest, depth + 1, [<<"(">> | acc])
  end

  defp take_balanced(<<")", rest::binary>>, 0, acc) do
    {IO.iodata_to_binary(Enum.reverse(acc)), rest}
  end

  defp take_balanced(<<")", rest::binary>>, depth, acc) when depth > 0 do
    take_balanced(rest, depth - 1, [<<")">> | acc])
  end

  defp take_balanced(<<c, rest::binary>>, depth, acc) do
    take_balanced(rest, depth, [<<c>> | acc])
  end

  defp nested_clauses(inner), do: clauses(inner)

  # ------------------------------------------------------------------
  # Hard-line analysis

  defp clause_reason(clause) do
    redirect_reason(clause.redirects) || command_reason(clause.argv)
  end

  defp redirect_reason(redirects) do
    Enum.find_value(redirects, fn
      %{kind: :write, target: target} when is_binary(target) ->
        cond do
          device?(target) -> "writes a raw device (#{target})"
          protected_write?(target) -> "writes to a protected path (#{target})"
          true -> nil
        end

      _ ->
        nil
    end)
  end

  defp command_reason([]), do: nil

  defp command_reason(argv) do
    case unwrap(argv) do
      [] ->
        nil

      [exe | args] ->
        base = basename(exe)

        cond do
          base == "rm" -> rm_reason(args)
          mkfs?(base) -> "formats or repartitions a disk"
          disk_tool?(base, args) -> "formats or repartitions a disk"
          base == "dd" -> dd_reason(args)
          base in ["chmod", "chown", "chgrp"] -> permission_reason(args)
          base in ["shutdown", "reboot", "poweroff", "halt"] -> "shuts down the host"
          base in @shells -> shell_c_reason(args)
          true -> writer_reason(base, args) || find_reason(base, args)
        end
    end
  end

  defp rm_reason(args) do
    recursive = Enum.any?(args, &recursive_flag?/1)
    preserve = "--no-preserve-root" in args
    operands = positional(args)

    target =
      cond do
        preserve -> Enum.find(operands, &protected_path?(&1, @critical))
        recursive -> Enum.find(operands, &protected_path?(&1, @critical))
        true -> nil
      end

    if target, do: "deletes a protected path (#{target})"
  end

  defp mkfs?(base) do
    String.starts_with?(base, "mkfs") or base in ["mke2fs", "mkswap", "wipefs"]
  end

  defp disk_tool?(base, args) do
    base in ["fdisk", "sfdisk", "cfdisk", "gdisk", "sgdisk", "parted"] and
      Enum.any?(args, &String.contains?(&1, "/dev/"))
  end

  defp dd_reason(args) do
    Enum.find_value(args, fn arg ->
      if String.starts_with?(arg, "of=") do
        target = String.replace_prefix(arg, "of=", "")
        if device?(target), do: "writes a raw device (#{target})"
      end
    end)
  end

  defp permission_reason(args) do
    if Enum.any?(args, &recursive_flag?/1) do
      case Enum.find(positional(args), &protected_path?(&1, @critical)) do
        nil -> nil
        target -> "recursively changes permissions on a protected path (#{target})"
      end
    end
  end

  defp writer_reason(base, args) when base in ["tee", "shred", "blkdiscard", "truncate"] do
    Enum.find_value(positional(args), fn target ->
      cond do
        device?(target) -> "writes a raw device (#{target})"
        protected_write?(target) -> "writes to a protected path (#{target})"
        true -> nil
      end
    end)
  end

  defp writer_reason(base, args) when base in ["cp", "mv", "install", "rsync"] do
    opts = ~w(-S --suffix -t --target-directory -m --mode -o --owner -g --group)

    case args |> positional(opts) |> List.last() do
      nil ->
        nil

      target ->
        cond do
          device?(target) -> "writes a raw device (#{target})"
          protected_write?(target) -> "writes to a protected path (#{target})"
          true -> nil
        end
    end
  end

  defp writer_reason(_base, _args), do: nil

  defp find_reason("find", args) do
    {starts, expression} =
      args
      |> Enum.drop_while(&(&1 in ["-H", "-L", "-P"]))
      |> Enum.split_while(&(not String.starts_with?(&1, "-")))

    deletes =
      "-delete" in expression or
        (Enum.any?(expression, &(&1 in ["-exec", "-execdir", "-ok", "-okdir"])) and
           Enum.any?(expression, &(basename(&1) == "rm")))

    if deletes do
      case Enum.find(starts, &protected_path?(&1, @critical)) do
        nil -> nil
        target -> "deletes a protected path (#{target})"
      end
    end
  end

  defp find_reason(_base, _args), do: nil

  defp shell_c_reason(args) do
    case Enum.drop_while(args, &(&1 != "-c")) do
      ["-c", command | _] when is_binary(command) -> hardline(command)
      _ -> nil
    end
  end

  defp pipe_reason(clauses) do
    clauses
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.find_value(fn [previous, current] ->
      if current.piped_in and shell_clause?(current) and download_clause?(previous) do
        "pipes a download into a shell"
      end
    end)
  end

  defp shell_clause?(clause) do
    case effective_exe(clause) do
      nil -> false
      base -> base in @shells
    end
  end

  defp download_clause?(clause) do
    case effective_exe(clause) do
      nil -> false
      base -> base in @downloaders
    end
  end

  defp effective_exe(clause) do
    case unwrap(clause.argv) do
      [exe | _] -> basename(exe)
      [] -> nil
    end
  end

  defp fork_bomb?(command) do
    Regex.match?(
      ~r/([^\s;&|(){}]+)\s*\(\s*\)\s*\{\s*\1\s*\|\s*\1(?=[\s;&|}])/,
      command
    )
  end

  # ------------------------------------------------------------------
  # Words and paths

  defp recursive_flag?(flag),
    do: flag == "--recursive" or Regex.match?(~r/\A-[a-zA-Z]*[rR]/, flag)

  defp positional(args), do: positional(args, [])

  defp positional([], _value_opts), do: []
  defp positional(["--" | rest], _value_opts), do: rest

  defp positional([arg | rest], value_opts) do
    cond do
      String.starts_with?(arg, "-") ->
        if arg in value_opts and rest != [],
          do: positional(tl(rest), value_opts),
          else: positional(rest, value_opts)

      true ->
        [arg | positional(rest, value_opts)]
    end
  end

  defp unwrap([word | rest]) do
    case basename(word) do
      "sudo" -> unwrap(skip_options(rest, ~w(-u -g -C -h -p -r -t)))
      "doas" -> unwrap(skip_options(rest, ~w(-u -C)))
      "env" -> unwrap(skip_options(rest, []))
      "command" -> unwrap(skip_options(rest, []))
      "exec" -> unwrap(skip_options(rest, ["-a"]))
      "nohup" -> unwrap(skip_options(rest, []))
      "nice" -> unwrap(skip_options(rest, ["-n"]))
      "ionice" -> unwrap(skip_options(rest, ["-c", "-n", "-p"]))
      "time" -> unwrap(skip_options(rest, ["-f", "-o"]))
      "timeout" -> unwrap(skip_timeout(rest))
      "setsid" -> unwrap(skip_options(rest, []))
      _ -> [word | rest]
    end
  end

  defp unwrap([]), do: []

  defp skip_options(["--" | rest], _value_opts), do: rest

  defp skip_options([word | rest], value_opts) do
    cond do
      String.starts_with?(word, "-") ->
        if word in value_opts and rest != [],
          do: skip_options(tl(rest), value_opts),
          else: skip_options(rest, value_opts)

      env_assignment?(word) ->
        skip_options(rest, value_opts)

      true ->
        [word | rest]
    end
  end

  defp skip_options([], _value_opts), do: []

  defp skip_timeout(rest) do
    case skip_options(rest, ~w(-k -s)) do
      [_duration | rest] -> rest
      [] -> []
    end
  end

  defp env_assignment?(word), do: Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*=/, word)

  defp basename(word) when is_binary(word) do
    case Path.basename(word) do
      "." -> word
      base -> base
    end
  end

  defp basename(_word), do: nil

  defp protected_path?(word, dirs) when is_binary(word) do
    expanded = expand_path(word)

    if String.starts_with?(expanded, "/") do
      parts = expanded |> Path.split() |> Enum.drop(1)

      cond do
        parts == [] -> true
        Enum.all?(parts, &glob_part?/1) -> true
        List.first(parts) in dirs -> true
        true -> false
      end
    else
      false
    end
  end

  defp protected_path?(_word, _dirs), do: false

  defp protected_write?(target), do: protected_path?(target, @write_dirs)

  defp expand_path(word) do
    try do
      Path.expand(word, "/")
    rescue
      _ -> word
    catch
      _, _ -> word
    end
  end

  defp glob_part?(part), do: Regex.match?(~r/\A\.?[*?]+\z/, part)

  defp device?(word) when is_binary(word) do
    Regex.match?(Regex.compile!(@device), word)
  end

  defp device?(_word), do: false

  # Silence the unused warning for wrappers used only in documentation.
  @doc false
  def wrappers, do: @wrappers
end
