defmodule CosmoHost.Agent.Preparation do
  @moduledoc """
  What happens to an operator input before its turn: the clauses of its magic
  words (`CosmoHost.Agent.Words`) and the ultrathink plan
  (`CosmoHost.Agent.Planning`) are appended to it. Both are optional: what fails
  is skipped, and the input says why.

  `:agent_preparation` names another module with `needed?/1` and `run/3`.
  """

  alias CosmoHost.Agent.{Planning, Words}

  @default_timeout_ms 15 * 60 * 1_000

  @doc "The bound of one preparation."
  @spec timeout_ms() :: pos_integer()
  def timeout_ms,
    do: Application.get_env(:cosmo_host, :agent_planning_timeout_ms, @default_timeout_ms)

  @spec needed?(String.t()) :: boolean()
  def needed?(content), do: Words.candidates?(content) or Planning.needed?(content)

  @doc "The prepared input, and why something is missing from it (else nil)."
  @spec run(String.t(), module(), keyword()) :: {String.t(), String.t() | nil}
  def run(content, provider, opts) do
    {words, word_notes} = words(content)
    {plan, plan_note} = plan(content, provider, opts)
    notes = word_notes ++ List.wrap(plan_note)

    prepared =
      [content, words, plan | Enum.map(notes, &"[note: #{&1}]")]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    {prepared, if(notes != [], do: Enum.join(notes, "; "))}
  end

  defp words(content) do
    if Words.candidates?(content), do: Words.sections(content), else: {"", []}
  end

  defp plan(content, provider, opts) do
    if Planning.needed?(content) do
      case Planning.plan(content, provider, opts) do
        {:ok, _completeness, text} ->
          {"<ultrathink_plan>\n" <> text <> "\n</ultrathink_plan>", nil}

        {:error, reason} ->
          {"", "no plan: " <> if(is_binary(reason), do: reason, else: inspect(reason))}
      end
    else
      {"", nil}
    end
  end
end
