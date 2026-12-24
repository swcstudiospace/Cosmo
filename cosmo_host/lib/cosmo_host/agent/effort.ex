defmodule CosmoHost.Agent.Effort do
  @moduledoc """
  How much work a request looks like, from its length, its enumerated items and
  words that ask for breadth. It sets the model-call budget of a turn when the
  session was opened without an explicit `max_model_calls`.
  """

  @type t :: :low | :medium | :high

  @words ~w(all every each entire audit refactor investigate migrate comprehensive thorough)
  @word_pattern Regex.compile!("\\b(?:" <> Enum.join(@words, "|") <> ")\\b", "iu")
  @item_pattern ~r/^\s*(?:[-*+]|\d{1,3}[.)])\s+\S/m

  @spec classify(String.t()) :: t()
  def classify(content) when is_binary(content) do
    case length_score(byte_size(content)) + item_score(content) + word_score(content) do
      0 -> :low
      1 -> :medium
      _ -> :high
    end
  end

  @doc "The model-call budget of a turn of that effort."
  @spec budget(t()) :: pos_integer()
  def budget(:low), do: 8
  def budget(:medium), do: 32
  def budget(:high), do: 64

  defp length_score(bytes) when bytes > 2_000, do: 2
  defp length_score(bytes) when bytes > 400, do: 1
  defp length_score(_bytes), do: 0

  defp item_score(content) do
    case length(Regex.scan(@item_pattern, content)) do
      n when n >= 5 -> 2
      n when n >= 2 -> 1
      _ -> 0
    end
  end

  defp word_score(content) do
    @word_pattern
    |> Regex.scan(content)
    |> Enum.uniq_by(fn [word] -> String.downcase(word) end)
    |> length()
    |> min(2)
  end
end
