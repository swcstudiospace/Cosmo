defmodule CosmoHost.Connections.Ultrathink do
  @moduledoc """
  The Ultrathink connection (Wave 4): the Ultrathink MCP server,
  reached exactly as the `custom.ultrathink` connector reaches it —
  on the host itself, a curl to the loopback endpoint
  (`https://127.0.0.1:8795/mcp`) presenting the connector key in the
  `x-connector-key` header and the `edge` mutual-TLS identity. The
  key is read from `/etc/ultrathink/ultrathink.env` **inside the
  shell pipeline** (via passwordless `sudo -n`, the helper's own
  adaptation for the estate's `administrator` SSH user) and piped into
  curl's stdin as a header (`-H @-`). It never enters this process and
  is never an argument of any process, so neither sudo's log nor the
  process list can record it.
  The admitted scope is the connector's 9 planning-loop tools;
  Wave 4's live read is `ultrathink_sessions`; Wave 5 adds `call_tool/2` for the kept Ultrathink reads over the same surface.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @env_file "/etc/ultrathink/ultrathink.env"
  @url "https://127.0.0.1:8795/mcp"
  @tls_flags "--cacert /etc/ultrathink/tls/ca.pem" <>
               " --cert /etc/ultrathink/tls/edge/cert.pem" <>
               " --key /etc/ultrathink/tls/edge/key.pem"

  # $1 is the env file, $2 the URL, $3 the body file. Values arrive as
  # positional parameters, so the shell never parses them as code, and
  # `--` keeps them from being read as options. The key is read once:
  # the last assignment wins, as it does for the service that loads the
  # file, and a missing or unreadable key stops before any request. It
  # reaches curl through `printf`, a shell builtin, so it is never an
  # argument of any process.
  #
  # Env-file value handling mirrors the service loader for the common
  # forms: only a trailing CR (CRLF endings) is stripped, surrounding
  # whitespace is trimmed, and matching surrounding single or double
  # quotes are stripped. A key is a token of visible ASCII (the form a
  # header value can carry): anything else, an empty value included, is
  # rejected (exit 3) rather than sent, so an inline comment fails closed
  # and no CR/LF can inject extra headers through the `printf` below.
  # `LC_ALL=C` makes the character classes mean ASCII on every host. The
  # `grep` runs on its own so its failure is not hidden behind a
  # pipeline, and the last assignment is taken with parameter
  # expansion, not a pipe, for the same reason.
  @request_script """
  export LC_ALL=C
  cr=$(printf '\\r')
  lines=$(sudo -n grep '^ULTRATHINK_CONNECTOR_KEY=' -- "$1") || {
    echo "no Ultrathink connector key readable in $1"
    exit 3
  }
  # A literal newline: command substitution would strip it empty
  # (it also strips the trailing newlines of $lines, which grep
  # output does not need).
  nl='#{"\n"}'
  case "$lines" in
    *"$nl"*) line=${lines##*"$nl"} ;;
    *) line=$lines ;;
  esac
  line=${line%"$cr"}
  key=${line#*=}
  # Trimmed with parameter expansion, in-shell: the key value is
  # never passed to an external process (not even sed's stdin) before
  # the printf into curl below.
  key=${key#"${key%%[![:space:]]*}"}
  key=${key%"${key##*[![:space:]]}"}
  dq='"'
  sq="'"
  case "$key" in
    "$dq"*"$dq") key=${key#"$dq"}; key=${key%"$dq"} ;;
    "$sq"*"$sq") key=${key#"$sq"}; key=${key%"$sq"} ;;
  esac
  key=${key#"${key%%[![:space:]]*}"}
  key=${key%"${key##*[![:space:]]}"}
  if [ -z "$key" ]; then
    echo "no Ultrathink connector key readable in $1"
    exit 3
  fi
  case "$key" in
    *[![:graph:]]*)
      echo "Ultrathink connector key in $1 is not a single token of visible ASCII"
      exit 3
      ;;
  esac
  # The pipeline's exit status is curl's (the last command), which is
  # the status that matters: printf is a shell builtin writing one
  # short line, and its only realistic failure -- a broken pipe -- is
  # also a curl failure. The key was validated non-empty above, before
  # this pipeline runs.
  printf 'x-connector-key: %s\\n' "$key" |
    sudo -n curl -s -m 90 #{@tls_flags} -X POST \\
      -H 'Content-Type: application/json' \\
      -H 'Accept: application/json, text/event-stream' \\
      -H @- -d @"$3" -- "$2"
  """

  @doc """
  The live read: recent Ultrathink sessions. `{:ok, summary}` with
  the session count, per-status counts and the newest session ids, or
  `{:error, reason}`.
  """
  def read do
    payload =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "ultrathink_sessions", arguments: %{}}
      })

    case post(payload) do
      {:ok, out} -> parse_sessions(out)
      {:error, e} -> {:error, "ultrathink_sessions exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc """
  Call any of the connector's 9 admitted planning-loop tools by name
  (Wave 5 — the kept Ultrathink reads ride this). Same surface, same
  key discipline as `read/0`: the key is extracted inside the shell
  pipeline and never enters this process. Returns `{:ok, summary}`
  where the summary is the result's structured content when the
  server provides it, else a truncated text form — the server's own
  answer, labelled with the tool that produced it.
  """
  def call_tool(name, arguments) when is_binary(name) and is_map(arguments),
    do: invoke(name, arguments, &parse_call/2)

  @doc """
  `call_tool/2` with the text form never cut: for planning prompts and plans,
  which must arrive whole.
  """
  def call_tool_full(name, arguments) when is_binary(name) and is_map(arguments),
    do: invoke(name, arguments, &parse_call_full/2)

  # The gateway's own CLI (`bin/ultrathink-mcp` of the served
  # release): the tracking/session-mark verbs exist only on this
  # CLI, not on the MCP surface — the connector doc records that
  # tracking controls are not part of the connector's 9 tools, and
  # the shelved Python build's ult writes exec'd exactly this CLI.
  # The gateway state dir is owned by the gateway's own user
  # (mode 700), so the CLI runs under `sudo -n -u <gateway user>`
  # -- the estate's established on-host privilege seam (the
  # request pipeline above uses sudo for the key file) -- as
  # the gateway user itself (never root: files the CLI writes
  # stay gateway-owned, review F-1), with HOME set to the gateway
  # service's own home, so the CLI resolves the same config the
  # service resolves. $1 is the home, $2 the user; the rest of
  # "$@" is the CLI argv, positional only, never interpolated.
  @cli_script "home=$1; user=$2; shift 2; exec sudo -n -u \"$user\" env HOME=\"$home\" \"$@\" 2>&1\n"
  @default_cli "/opt/ultrathink/current/bin/ultrathink-mcp"
  @default_home "/var/lib/ultrathink/home"
  @default_user "ultrathink"

  @doc """
  Run one gateway CLI verb (Wave 2 of the tool re-port — the
  Ultrathink write surface: `track complete`, `session mark`). The
  binary is `:ultrathink_cli` config, defaulting to the served
  release's `bin/ultrathink-mcp`; `argv` rides as positional
  parameters of a fixed `exec "$@"` script, so no value is ever
  interpolated into shell text. stderr is merged into the output
  (the CLI reports its gate outcomes there). Returns
  `{:ok, output}` or `{:error, %{exit:, output:}}` from
  `Connections.Exec`.
  """
  def cli(argv) when is_list(argv) do
    bin = Connections.cfg(:ultrathink_cli, @default_cli)
    home = Connections.cfg(:ultrathink_home, @default_home)
    user = Connections.cfg(:ultrathink_user, @default_user)

    if is_binary(bin) and bin != "" and is_binary(home) and user?(user) and
         Enum.all?(argv, &is_binary/1) do
      Exec.shell(@cli_script, 120, args: [home, user, bin | argv])
    else
      {:error, %{exit: -1, output: "ultrathink CLI is not configured"}}
    end
  end

  # The gateway user name is host config, but it still reaches
  # sudo as a positional parameter, so its shape is pinned to a
  # plain account name (review F-8).
  defp user?(user) when is_binary(user),
    do: Regex.match?(~r/\A[a-z_][a-z0-9_-]*\z/, user)

  defp user?(_other), do: false

  defp invoke(name, arguments, parse) do
    payload =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: name, arguments: arguments}
      })

    case post(payload) do
      {:ok, out} -> parse.(name, out)
      {:error, e} -> {:error, "#{name} exec exit #{e.exit}: #{e.output}"}
    end
  end

  # One request to the MCP endpoint, in the helper's shape. The JSON-RPC
  # body (no secrets) rides a temp file because curl's stdin carries the
  # key header. Never move the key into an argument of a process.
  defp post(payload) do
    env_file = Connections.cfg(:ultrathink_env_file, @env_file)
    url = Connections.cfg(:ultrathink_url, @url)

    with :ok <- check_loopback(url) do
      suffix = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

      path =
        Path.join(
          System.tmp_dir!(),
          "omega-connections-ultrathink-#{suffix}.json"
        )

      case write_private(path, payload) do
        :ok ->
          try do
            Exec.shell(@request_script, 120, args: [env_file, url, path])
          after
            File.rm(path)
          end

        {:error, reason} ->
          {:error,
           %{exit: -1, output: "cannot write the request body: #{:file.format_error(reason)}"}}
      end
    end
  end

  # Creates the file exclusively under an unguessable name and restricts
  # it while it is still empty, so no other local user can pre-plant the
  # path or read the body. Nothing here raises: a collision on the
  # exclusive create, or any later write failure, comes back to post/1
  # as {:error, reason} and is reported in that shape.
  defp write_private(path, contents) do
    case File.open(path, [:write, :exclusive]) do
      {:ok, io} ->
        result =
          with :ok <- File.chmod(path, 0o600),
               :ok <- IO.binwrite(io, contents) do
            :ok
          end

        File.close(io)

        case result do
          :ok ->
            :ok

          error ->
            File.rm(path)
            error
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The connector key may only ever be sent to this host's own
  # endpoint, and the check is an exact string match against the
  # canonical URL: a spelling that merely parses to the same fields
  # (percent-encoded, case, whitespace or default-port variants) is
  # refused, so what was validated is byte-for-byte what curl is
  # given as its final argument.
  defp check_loopback(url) do
    if url == @url do
      :ok
    else
      {:error, %{exit: -1, output: "not a loopback https URL: #{inspect(url)}"}}
    end
  end

  @doc "Parse a generic tools/call response (pure). Prefers structured content."
  def parse_call(name, body), do: parse_call(name, body, &String.slice(&1, 0, 1000))

  @doc "`parse_call/2` keeping the whole text (pure)."
  def parse_call_full(name, body), do: parse_call(name, body, & &1)

  defp parse_call(name, body, cut) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc) do
      summarise_call(name, rpc, cut)
    end
  end

  defp summarise_call(
         name,
         %{"result" => %{"structuredContent" => %{"error" => error} = structured}},
         _cut
       ) do
    {:error,
     "#{name}: tool error #{inspect(error)} — #{inspect(structured["errors"] || structured["detail"] || "")}"}
  end

  defp summarise_call(name, %{"result" => %{"structuredContent" => structured}}, _cut)
       when is_map(structured) do
    {:ok, Map.put(structured, "tool", name)}
  end

  defp summarise_call(
         name,
         %{"result" => %{"content" => [%{"type" => "text", "text" => text} | _]}},
         cut
       ) do
    {:ok, %{"tool" => name, "text" => cut.(text)}}
  end

  defp summarise_call(name, _other, _cut), do: {:error, "#{name}: unexpected result shape"}

  @doc """
  Parse the `ultrathink_sessions` MCP response (plain JSON or
  SSE-framed; pure, fixture-tested). Prefers the structured content;
  falls back to the text form's stated count.
  """
  def parse_sessions(body) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc) do
      summarise(rpc)
    end
  end

  defp summarise(%{"result" => %{"structuredContent" => %{"sessions" => sessions}}})
       when is_list(sessions) do
    by_status = Enum.frequencies_by(sessions, & &1["status"])

    {:ok,
     %{
       "tool" => "ultrathink_sessions",
       "sessions" => length(sessions),
       "by_status" => by_status,
       "recent_ids" => sessions |> Enum.take(5) |> Enum.map(& &1["sessionId"])
     }}
  end

  defp summarise(%{"result" => %{"content" => [%{"type" => "text", "text" => text} | _]}}) do
    case Regex.run(~r/Recent sessions, newest first \((\d+)\)/, text) do
      [_, count] ->
        {:ok,
         %{
           "tool" => "ultrathink_sessions",
           "sessions" => String.to_integer(count),
           "by_status" => %{},
           "recent_ids" => []
         }}

      _ ->
        {:error, "ultrathink_sessions: unexpected text result"}
    end
  end

  defp summarise(_other), do: {:error, "ultrathink_sessions: unexpected result shape"}

  defp decode_rpc(body) do
    candidates =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&String.starts_with?(&1, "data: "))
      |> Enum.map(&String.trim_leading(String.slice(&1, 5..-1//1)))

    texts = if candidates == [], do: [String.trim(body)], else: candidates

    Enum.find_value(
      texts,
      {:error, "ultrathink_sessions: no decodable JSON-RPC in response"},
      fn text ->
        case Jason.decode(text) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> nil
        end
      end
    )
  end

  defp check_rpc_error(%{"error" => error}),
    do: {:error, "ultrathink_sessions: MCP error #{inspect(error)}"}

  defp check_rpc_error(_rpc), do: :ok
end
