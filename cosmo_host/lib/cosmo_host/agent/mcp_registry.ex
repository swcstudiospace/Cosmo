defmodule CosmoHost.Agent.McpRegistry do
  @moduledoc """
  The configured MCP server registry.

  Sources are merged by name: an optional JSON file (`:mcp_registry_file`
  application env or `COSMO_MCP_REGISTRY_FILE`), then `:mcp_servers`
  application env (the existing `%{"name" => [command | args]}` shape, also
  accepted from `COSMO_MCP_SERVERS`), which wins on conflict. Each server may be
  either the legacy argv list or a map:

      %{
        "command" => "/usr/local/bin/mcp-files",
        "args" => ["/data/shared"],
        "enable" => true,
        "tools" => ["read_file", "list_files"]
      }

  `enable: false` disables a server; `tools` (also `allowed_tools`) is an
  allowlist of tool names, nil/omitted allowing every tool. `resolve/2`,
  `enabled/1`, `validate/1` and `allowed_tool?/3` expose the validated entries
  with provenance (source, path).
  """

  @legacy_keys [
    "name",
    "command",
    "cmd",
    "args",
    "enable",
    "enabled",
    "disabled",
    "tools",
    "allowed_tools",
    "allow_tools"
  ]

  @doc "Resolve one server spec, validating and checking that it is enabled."
  @spec resolve(String.t(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def resolve(server, opts \\ [])

  def resolve(server, opts) when is_binary(server) do
    state = registry(opts)

    cond do
      map_size(state.servers) == 0 and state.errors == [] ->
        {:error, "mcp_call_not_configured: no MCP server is set on this host"}

      Map.has_key?(state.servers, server) ->
        spec = state.servers[server]

        if spec["enable"], do: {:ok, spec}, else: {:error, "server #{server} is disabled"}

      error = Enum.find(state.errors, &(&1["name"] == server)) ->
        {:error, "server #{server} is invalid: #{error["reason"]}"}

      true ->
        configured =
          Map.keys(state.servers) ++
            (state.errors |> Enum.map(& &1["name"]) |> Enum.reject(&is_nil/1))

        {:error, "unknown server; configured: " <> Enum.join(Enum.sort(configured), ", ")}
    end
  end

  def resolve(_server, _opts), do: {:error, "server must be a string"}

  @doc "Every valid, enabled server spec, sorted by name."
  @spec enabled(keyword()) :: {:ok, [map()]}
  def enabled(opts \\ []) do
    state = registry(opts)

    specs =
      state.servers
      |> Map.values()
      |> Enum.filter(& &1["enable"])
      |> Enum.sort_by(& &1["name"])

    {:ok, specs}
  end

  @doc "Every configured server, enabled or disabled, valid or invalid."
  @spec all(keyword()) :: map()
  def all(opts \\ []), do: registry(opts)

  @doc """
  Validate the configured registry: `%{valid: [spec], invalid: [%{name, reason,
  provenance}]}`.
  """
  @spec validate(keyword()) :: map()
  def validate(opts \\ []) do
    state = registry(opts)
    %{valid: state.servers |> Map.values() |> Enum.sort_by(& &1["name"]), invalid: state.errors}
  end

  @doc "The tool allowlist of a server (`nil` allows every tool)."
  @spec tools(String.t(), keyword()) :: {:ok, nil | [String.t()]} | {:error, String.t()}
  def tools(server, opts \\ []) do
    with {:ok, spec} <- resolve(server, opts), do: {:ok, spec["tools"]}
  end

  @doc "Whether `tool` is allowed on `server`."
  @spec allowed_tool?(String.t(), String.t(), keyword()) :: boolean()
  def allowed_tool?(server, tool, opts \\ []) when is_binary(tool) do
    case resolve(server, opts) do
      {:ok, %{"tools" => nil}} -> true
      {:ok, %{"tools" => tools}} -> tool in tools
      {:error, _reason} -> false
    end
  end

  @doc "The provenance of a configured server."
  @spec provenance(String.t(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def provenance(server, opts \\ []) do
    with {:ok, spec} <- resolve(server, opts), do: {:ok, spec["provenance"]}
  end

  @doc "The raw registry map: `%{servers: %{name => spec}, errors: [%{name, reason, provenance}]}`."
  @spec registry(keyword()) :: map()
  def registry(opts \\ []) do
    file = file_config(opts)
    file_entries = read_file(file)
    app_entries = application_entries()
    merged = Map.merge(file_entries.entries, app_entries.entries)

    provenance =
      file_entries.provenance
      |> Map.merge(app_entries.provenance)

    {servers, errors} =
      Enum.reduce(merged, {%{}, []}, fn {name, value}, {servers, errors} ->
        source = Map.get(provenance, name, %{"source" => "application"})

        case parse(name, value, source) do
          {:ok, spec} ->
            {Map.put(servers, name, spec), errors}

          {:error, reason} ->
            {servers, errors ++ [%{"name" => name, "reason" => reason, "provenance" => source}]}
        end
      end)

    %{
      servers: servers,
      errors: errors ++ file_entries.errors,
      provenance: provenance
    }
  end

  defp file_config(opts) do
    Keyword.get(opts, :file) ||
      Application.get_env(:cosmo_host, :mcp_registry_file) ||
      System.get_env("COSMO_MCP_REGISTRY_FILE")
  end

  defp read_file(nil), do: %{entries: %{}, provenance: %{}, errors: []}

  defp read_file(path) when is_binary(path) do
    provenance = %{"source" => "file", "path" => path}

    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, %{} = map} ->
            %{
              entries: map,
              provenance: Map.new(Map.keys(map), &{&1, provenance}),
              errors: []
            }

          {:ok, _other} ->
            %{
              entries: %{},
              provenance: %{},
              errors: [
                %{
                  "name" => nil,
                  "reason" => "registry file is not a JSON object",
                  "provenance" => provenance
                }
              ]
            }

          {:error, _} ->
            %{
              entries: %{},
              provenance: %{},
              errors: [
                %{
                  "name" => nil,
                  "reason" => "registry file is not valid JSON",
                  "provenance" => provenance
                }
              ]
            }
        end

      {:error, reason} ->
        %{
          entries: %{},
          provenance: %{},
          errors: [
            %{
              "name" => nil,
              "reason" => "registry file unreadable: #{inspect(reason)}",
              "provenance" => provenance
            }
          ]
        }
    end
  end

  defp application_entries do
    entries =
      case Application.get_env(:cosmo_host, :mcp_servers) do
        %{} = map ->
          map

        _other ->
          case System.get_env("COSMO_MCP_SERVERS") do
            nil -> %{}
            raw -> decode_env(raw)
          end
      end

    source =
      if Application.get_env(:cosmo_host, :mcp_servers) != nil,
        do: %{"source" => "application"},
        else: %{"source" => "env", "variable" => "COSMO_MCP_SERVERS"}

    %{
      entries: entries,
      provenance: Map.new(Map.keys(entries), &{&1, source})
    }
  end

  defp decode_env(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = map} -> map
      _other -> %{}
    end
  end

  defp parse(name, value, provenance) when is_list(value) do
    with {:ok, command, args} <- parse_argv(value) do
      {:ok, spec(name, command, args, true, nil, provenance)}
    end
  end

  defp parse(name, %{} = value, provenance) do
    unknown = Map.keys(value) -- @legacy_keys

    command = value["command"] || value["cmd"]
    args = Map.get(value, "args", [])

    enable =
      cond do
        is_boolean(value["enable"]) -> value["enable"]
        is_boolean(value["enabled"]) -> value["enabled"]
        is_boolean(value["disabled"]) -> not value["disabled"]
        true -> true
      end

    tools = value["tools"] || value["allowed_tools"] || value["allow_tools"]

    with true <-
           (is_binary(command) and command != "") ||
             {:error, "command must be a non-empty string"},
         true <-
           (is_list(args) and Enum.all?(args, &is_binary/1)) ||
             {:error, "args must be a list of strings"},
         true <- is_boolean(enable) || {:error, "enable must be a boolean"},
         true <-
           (tools == nil or (is_list(tools) and Enum.all?(tools, &is_binary/1))) ||
             {:error, "tools must be a list of strings"},
         :ok <- unknown_check(unknown) do
      {:ok, spec(name, command, args, enable, tools, provenance)}
    end
  end

  defp parse(_name, _value, _provenance),
    do: {:error, "server must be an argv list or an object"}

  defp parse_argv([command | args]) when is_binary(command) do
    if Enum.all?(args, &is_binary/1),
      do: {:ok, command, args},
      else: {:error, "args must be a list of strings"}
  end

  defp parse_argv(_value), do: {:error, "server must be an argv list or an object"}

  defp unknown_check([]), do: :ok
  defp unknown_check([key | _]), do: {:error, "unknown setting #{inspect(key)}"}

  defp spec(name, command, args, enable, tools, provenance) do
    %{
      "name" => name,
      "command" => command,
      "args" => args,
      "argv" => [command | args],
      "enable" => enable,
      "tools" => tools,
      "provenance" => provenance
    }
  end
end
