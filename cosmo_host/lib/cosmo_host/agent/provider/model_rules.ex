defmodule CosmoHost.Agent.Provider.ModelRules do
  @moduledoc """
  Optional per-model prompt layers and tool aliases.

  The rule table comes from the first source present:

    * the `COSMO_MODEL_RULES` environment variable, a path to a JSON file;
    * application env `:cosmo_host, :agent_model_rules`, the same map.

  A rule table maps a model pattern (an exact model name or a glob with `*`)
  to `%{"prompt" => text, "tool_aliases" => %{tool_name => alias}}`. A prompt
  may reference an aliased tool name with `{{tool:<canonical name>}}`.

  The table is validated strictly. An unreadable file, invalid JSON or a
  malformed rule refuses the whole table: `resolve/1` logs a diagnostic and
  returns `{:error, diagnostic}`, and no rule is applied (fail closed).
  """

  require Logger

  @env "COSMO_MODEL_RULES"
  @allowed ["prompt", "tool_aliases"]

  @type rule :: %{
          pattern: String.t(),
          prompt: String.t(),
          tool_aliases: %{String.t() => String.t()}
        }

  @doc "Load and validate the configured rule table, logging on refusal."
  @spec load() :: {:ok, %{String.t() => rule()}} | {:error, String.t()}
  def load do
    case load_raw() do
      {:ok, rules} ->
        {:ok, rules}

      {:error, diagnostic} = error ->
        Logger.warning("agent model rules refused (fail closed): #{diagnostic}")
        error
    end
  end

  @doc "The rule matching `model`, `{:ok, nil}` when none matches."
  @spec resolve(String.t() | nil) :: {:ok, rule() | nil} | {:error, String.t()}
  def resolve(nil), do: {:ok, nil}

  def resolve(model) when is_binary(model) and model != "" do
    case load() do
      {:ok, rules} -> {:ok, match(rules, model)}
      {:error, _diagnostic} = error -> error
    end
  end

  def resolve(_model), do: {:ok, nil}

  defp load_raw do
    case System.get_env(@env) do
      path when is_binary(path) and path != "" -> from_file(path)
      _ -> from_app()
    end
  end

  defp from_file(path) do
    case File.read(path) do
      {:ok, body} ->
        case Jason.decode(body) do
          {:ok, decoded} ->
            validate(decoded, "model rules file #{inspect(path)}")

          {:error, reason} ->
            {:error,
             "model rules file #{inspect(path)} is not valid JSON: #{decode_reason(reason)}"}
        end

      {:error, reason} ->
        {:error,
         "model rules file #{inspect(path)} could not be read: #{inspect(reason, limit: 10)}"}
    end
  end

  defp decode_reason(%{__exception__: true} = error), do: Exception.message(error)
  defp decode_reason(reason), do: inspect(reason, limit: 10)

  defp from_app do
    case Application.get_env(:cosmo_host, :agent_model_rules) do
      nil -> {:ok, %{}}
      rules -> validate(rules, "application env :agent_model_rules")
    end
  end

  defp validate(rules, source) when is_map(rules) do
    rules
    |> Enum.sort_by(fn {pattern, _rule} -> if is_binary(pattern), do: pattern, else: "" end)
    |> Enum.reduce_while({:ok, %{}}, fn {pattern, rule}, {:ok, acc} ->
      with {:ok, pattern} <- pattern(pattern, source),
           {:ok, rule} <- rule(rule, pattern, source) do
        {:cont, {:ok, Map.put(acc, pattern, rule)}}
      else
        {:error, _diagnostic} = error -> {:halt, error}
      end
    end)
  end

  defp validate(_rules, source),
    do: {:error, "#{source}: expected an object mapping a model pattern to a rule"}

  defp pattern(pattern, _source) when is_binary(pattern) and pattern != "", do: {:ok, pattern}

  defp pattern(_pattern, source),
    do: {:error, "#{source}: a model pattern must be a non-empty string"}

  defp rule(rule, pattern, source) when is_map(rule) do
    unknown = Enum.reject(Map.keys(rule), &(&1 in @allowed))

    with :ok <- only_keys(unknown, pattern, source),
         {:ok, prompt} <- prompt_field(Map.get(rule, "prompt", ""), pattern, source),
         {:ok, aliases} <- aliases_field(Map.get(rule, "tool_aliases", %{}), pattern, source) do
      {:ok, %{pattern: pattern, prompt: prompt, tool_aliases: aliases}}
    end
  end

  defp rule(_rule, pattern, source),
    do: {:error, "#{source}: rule for #{inspect(pattern)} must be an object"}

  defp only_keys([], _pattern, _source), do: :ok

  defp only_keys(unknown, pattern, source),
    do:
      {:error,
       "#{source}: rule for #{inspect(pattern)} has unknown key(s) #{inspect(unknown, limit: 10)}"}

  defp prompt_field(prompt, pattern, source) when is_binary(prompt) do
    if String.valid?(prompt),
      do: {:ok, prompt},
      else: {:error, "#{source}: rule for #{inspect(pattern)} has a non-text prompt"}
  end

  defp prompt_field(_prompt, pattern, source),
    do: {:error, "#{source}: rule for #{inspect(pattern)} has a non-text prompt"}

  defp aliases_field(aliases, pattern, source) when is_map(aliases) do
    Enum.reduce_while(aliases, {:ok, %{}}, fn {tool, alias_name}, {:ok, acc} ->
      cond do
        not is_binary(tool) or tool == "" ->
          {:halt,
           {:error, "#{source}: rule for #{inspect(pattern)} has a non-name tool alias key"}}

        not is_binary(alias_name) or alias_name == "" ->
          {:halt,
           {:error,
            "#{source}: rule for #{inspect(pattern)} alias of #{inspect(tool)} must be a non-empty string"}}

        true ->
          {:cont, {:ok, Map.put(acc, tool, alias_name)}}
      end
    end)
  end

  defp aliases_field(_aliases, pattern, source),
    do: {:error, "#{source}: rule for #{inspect(pattern)} tool_aliases must be an object"}

  defp match(rules, model) do
    case Map.get(rules, model) do
      nil ->
        rules
        |> Enum.filter(fn {pattern, _rule} ->
          String.contains?(pattern, "*") and glob?(pattern, model)
        end)
        |> Enum.sort_by(fn {pattern, _rule} -> {-literal_size(pattern), pattern} end)
        |> case do
          [{_pattern, rule} | _] -> rule
          [] -> nil
        end

      rule ->
        rule
    end
  end

  defp literal_size(pattern), do: pattern |> String.replace("*", "") |> byte_size()

  defp glob?(pattern, model) do
    expression = pattern |> String.split("*") |> Enum.map_join(".*", &Regex.escape/1)

    case Regex.compile("\\A" <> expression <> "\\z") do
      {:ok, regex} -> Regex.match?(regex, model)
      {:error, _} -> false
    end
  end
end
