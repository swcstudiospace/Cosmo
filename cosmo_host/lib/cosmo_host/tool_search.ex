defmodule CosmoHost.ToolSearch do
  @moduledoc """
  Tool search / deferral bridge (Wave 11 of the Cosmo tool re-port):
  BM25F search over the kept catalogue, full description of one tool,
  and invoke-by-name through the kept surface.

  The search core is a re-implementation of the estate's own shelved
  Python port (`omega_prime/agent/tool_search.py` at tag
  `python-build-final-2026-12-23`): textbook BM25 computed per field
  with per-field length normalisation, summed under the field weights
  name (3) > description (2) > parameters (1), Lucene-variant IDF over
  the whole entry, k1 = 1.5, b = 0.75. Tokenisation splits on
  camelCase / snake_case boundaries and lowercases; no stemming.

  MIT port from Hermes Agent (the deferred-tool catalogue search).
  © 2025 Nous Research, ported under the MIT licence.
  """

  alias CosmoHost.{KeptTools, ToolCatalogue}

  @name_weight 3.0
  @description_weight 2.0
  @parameter_weight 1.0
  @field_weights [@name_weight, @description_weight, @parameter_weight]

  @k1 1.5
  @b 0.75

  @default_limit 5
  @max_limit 20

  @meta_tools ~w(tool_search tool_describe tool_call)

  @camel_boundary ~r/(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/
  @token ~r/[A-Za-z0-9]+/

  # ------------------------------------------------------------------
  # tool_search

  @doc """
  The `tool_search` tool: ranked `{name, score, description}` summaries
  for a free-text capability query over the whole kept catalogue.
  Names and one-line descriptions only — full schemas are
  `tool_describe`'s job (the deferral economy is the point).
  """
  def search(args) when is_map(args) do
    case args["query"] do
      query when is_binary(query) ->
        limit = args["limit"] |> limit_or_default() |> min(@max_limit)

        matches =
          for {name, score} <- search_entries(catalogue_entries(), query, limit) do
            %{
              "name" => name,
              "score" => score,
              "description" => catalogue_description(name)
            }
          end

        {:ok, %{"query" => query, "matches" => matches}}

      _ ->
        {:error, "tool_search requires a \"query\" string"}
    end
  end

  defp limit_or_default(limit) when is_integer(limit), do: limit
  defp limit_or_default(_other), do: @default_limit

  defp catalogue_description(name) do
    case ToolCatalogue.entry(name) do
      %{description: description} -> description
      nil -> ""
    end
  end

  # ------------------------------------------------------------------
  # tool_describe

  @doc """
  The `tool_describe` tool: the full catalogue entry for one tool —
  description, argument properties and required keys — plus its
  surface facts (approval-required, sensitive read, currently served).
  An unknown name is a structured `not_found` error; a mounted pack
  tool with no catalogue entry describes what is known instead.
  """
  def describe(args) when is_map(args) do
    case args["name"] do
      name when is_binary(name) -> describe_name(name)
      _ -> {:error, "tool_describe requires a \"name\" string"}
    end
  end

  defp describe_name(name) do
    cond do
      entry = ToolCatalogue.entry(name) ->
        {:ok,
         %{
           "name" => name,
           "description" => entry.description,
           "properties" => entry.properties,
           "required" => entry.required,
           "approval_required" => name in KeptTools.approval_required_tools(),
           "sensitive" => name in KeptTools.sensitive_tools(),
           "served" => name in KeptTools.served_tools(),
           "mounted" => mounted?(name)
         }}

      mounted?(name) ->
        {:ok,
         %{
           "name" => name,
           "served" => true,
           "mounted" => true,
           "catalogue_entry" => false,
           "approval_required" => name in KeptTools.approval_required_tools(),
           "sensitive" => name in KeptTools.sensitive_tools()
         }}

      name in KeptTools.tools() ->
        # Served on the static roster but carrying no catalogue entry
        # (e.g. skill_read): describe the surface facts that are known.
        {:ok,
         %{
           "name" => name,
           "served" => true,
           "mounted" => false,
           "catalogue_entry" => false,
           "approval_required" => name in KeptTools.approval_required_tools(),
           "sensitive" => name in KeptTools.sensitive_tools()
         }}

      true ->
        {:error, "not_found: no catalogue entry for tool #{name}"}
    end
  end

  # Race-safe ToolPacks probe, mirroring KeptTools' own: a registry
  # restart window degrades to "nothing mounted", never a crash.
  defp mounted?(name) do
    CosmoHost.ToolPacks.mounted?(name)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # ------------------------------------------------------------------
  # tool_call

  @doc """
  The `tool_call` tool: invoke one served tool by name through
  `KeptTools.run/2`, so every gate of the target applies unchanged —
  an approval-required target still refuses without `"approved" => true`
  in the *target's* arguments (the bridge never launders approval), and
  an unknown or archived name gets the closed-surface refusal. The
  meta-tools are not deferred targets: no recursion. (The `tool_call`
  tool itself is approval-required at dispatch, like `mcp_call`.)
  """
  def call_tool(args) when is_map(args) do
    case args["name"] do
      name when is_binary(name) -> call_named(name, args["arguments"])
      _ -> {:error, "tool_call requires a \"name\" string"}
    end
  end

  defp call_named(name, _arguments) when name in @meta_tools do
    {:error, "tool_call: #{name} is a meta-tool and is not a deferred target — call it directly"}
  end

  defp call_named(name, arguments) do
    cond do
      is_nil(arguments) ->
        run_target(name, %{})

      is_map(arguments) ->
        run_target(name, arguments)

      true ->
        {:error, "tool_call: \"arguments\" must be an object"}
    end
  end

  defp run_target(name, arguments) do
    case KeptTools.run(name, arguments) do
      {:ok, envelope} ->
        {:ok, %{"tool" => name, "ok" => true, "result" => envelope["result"]}}

      {:error, %{"error" => reason}} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, other} ->
        # Every dispatch in the kept surface returns a binary reason;
        # anything else is rendered, never passed through as the error
        # term — tool_call's own contract is {:error, binary} (F-16).
        {:error, "tool_call: target #{name} failed: #{inspect(other)}"}
    end
  end

  # ------------------------------------------------------------------
  # The BM25F core (the Python port's semantics, exactly)

  @doc """
  Split *text* into lowercase word tokens: camelCase boundaries are
  split first, then runs of alphanumerics are taken (so snake_case
  splits on its underscores). No stemming.
  """
  def tokenize(text) when is_binary(text) do
    text
    |> then(&Regex.replace(@camel_boundary, &1, " "))
    |> then(&Regex.scan(@token, &1))
    |> List.flatten()
    |> Enum.map(&String.downcase/1)
  end

  def tokenize(_other), do: []

  @doc """
  Ranked `{name, score}` pairs for *query* over *entries* — maps with
  `"name"`, `"description"` and `"parameters_text"` keys — best first.
  Only positive scores are returned; ties break on tool name so the
  order is deterministic. `limit <= 0` returns nothing, as does an
  empty or whitespace query.
  """
  def search_entries(entries, query, limit \\ @default_limit)

  def search_entries(_entries, _query, limit) when limit <= 0, do: []

  def search_entries(entries, query, limit) do
    query_terms = query |> tokenize() |> MapSet.new()

    if entries == [] or MapSet.size(query_terms) == 0 do
      []
    else
      index = build_index(entries)

      entries
      |> Enum.with_index()
      |> Enum.map(fn {entry, idx} -> {entry["name"], score_entry(index, idx, query_terms)} end)
      |> Enum.filter(fn {_name, score} -> score > 0 end)
      |> Enum.sort_by(fn {name, score} -> {-score, name} end)
      |> Enum.take(limit)
    end
  end

  # The catalogue index, built once from the static catalogue and
  # cached: the catalogue is compile-time data, so re-indexing per
  # call would be waste.
  defp catalogue_entries do
    key = {__MODULE__, :catalogue_entries, :erlang.phash2(ToolCatalogue.names())}

    case :persistent_term.get(key, nil) do
      nil ->
        entries =
          for name <- ToolCatalogue.names() do
            entry = ToolCatalogue.entry(name)

            parameters_text =
              entry.properties
              |> Enum.sort_by(fn {key, _spec} -> key end)
              |> Enum.map(fn {key, spec} -> [key, spec["description"] || ""] end)
              |> List.flatten()
              |> Enum.join(" ")

            %{
              "name" => name,
              "description" => entry.description,
              "parameters_text" => parameters_text
            }
          end

        :persistent_term.put(key, entries)
        entries

      entries ->
        entries
    end
  end

  defp build_index(entries) do
    field_freqs =
      for entry <- entries do
        [
          frequencies(entry["name"]),
          frequencies(entry["description"]),
          frequencies(entry["parameters_text"])
        ]
      end

    field_lengths =
      for fields <- field_freqs do
        for tf <- fields, do: tf |> Map.values() |> Enum.sum()
      end

    count = length(entries)

    field_avg_lengths =
      for field_idx <- 0..2 do
        if count == 0 do
          0.0
        else
          (field_lengths |> Enum.map(&Enum.at(&1, field_idx)) |> Enum.sum()) / count
        end
      end

    document_freq =
      Enum.reduce(field_freqs, %{}, fn fields, acc ->
        terms =
          Enum.reduce(fields, MapSet.new(), fn tf, set ->
            MapSet.union(set, MapSet.new(Map.keys(tf)))
          end)

        Enum.reduce(terms, acc, fn term, acc -> Map.update(acc, term, 1, &(&1 + 1)) end)
      end)

    %{
      field_freqs: field_freqs,
      field_lengths: field_lengths,
      field_avg_lengths: field_avg_lengths,
      document_freq: document_freq,
      count: count
    }
  end

  defp frequencies(text) do
    Enum.frequencies(tokenize(text))
  end

  defp score_entry(index, idx, query_terms) do
    @field_weights
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {weight, field_idx}, score ->
      avg_length = Enum.at(index.field_avg_lengths, field_idx)

      if avg_length == 0 do
        score
      else
        tf = index.field_freqs |> Enum.at(idx) |> Enum.at(field_idx)
        length = index.field_lengths |> Enum.at(idx) |> Enum.at(field_idx)

        Enum.reduce(query_terms, score, fn term, score ->
          freq = Map.get(tf, term, 0)

          if freq == 0 do
            score
          else
            denominator = freq + @k1 * (1.0 - @b + @b * length / avg_length)
            score + weight * idf(index, term) * (freq * (@k1 + 1.0)) / denominator
          end
        end)
      end
    end)
  end

  # Lucene IDF variant: always positive.
  defp idf(index, term) do
    n = index.count
    df = Map.get(index.document_freq, term, 0)
    :math.log(1.0 + (n - df + 0.5) / (df + 0.5))
  end
end
