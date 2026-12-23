defmodule OmegaHost.Learning.Words.Parser do
  @moduledoc """
  The Magic Words parser (addendum design points 1–3): prose in,
  a small graph of directed work out.

    * **Scoped triggers** — a bound trigger governs the clause
      from its own position to the next *bound* trigger or the
      prompt's end. Text before the first bound trigger is the
      unscoped preamble, returned as such.
    * **Registered vocabulary only** — candidates are `#Word`
      tokens anywhere in prose and `/word` tokens at a word
      boundary (so `and/or` and `https://…` never become
      candidates). A candidate the registry does not hold is
      **inert**: it stays part of its clause's text, never
      bounds a clause, and is reported in the result's `inert`
      list — with a near-match suggestion when it sits within
      edit distance 2 of a registered spelling (the
      discoverability leg: the SI proposes the word the prompt
      almost used).
    * **Parse receipt** — when the ledger is enabled and the
      prompt carried at least one bound trigger or one inert
      candidate, the parse is ledgered as a
      `learning.magic_words.parse` receipt carrying the full
      mapping (trigger → clause → capability). A prompt with
      more than one bound trigger *requires* the receipt
      (addendum point 3): `receipt_required` says so in the
      result whether or not the ledger was there to write it.

  `parse/2` is pure over a word list (unit-testable, and the
  same code the chat surface's mirror describes); `parse_prompt/2`
  is the live form — registry from the ledger, receipt written.
  """

  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning.Words

  @hash_candidate ~r/#([A-Za-z][A-Za-z0-9-]*)/
  @slash_candidate ~r/\/([a-z][a-z0-9-]*)/

  @doc """
  Parse `prompt` against `words` (a registry list as
  `Words.list/0` returns). Pure. Returns the parse map:
  `triggers` (bound, in order, each with its clause and
  capability), `inert` (unregistered candidates, with any
  near-match suggestion), `preamble`, `trigger_count`,
  `receipt_required`, and the prompt's sha256.
  """
  def parse(prompt, words) when is_binary(prompt) and is_list(words) do
    candidates =
      (hash_candidates(prompt) ++ slash_candidates(prompt))
      |> Enum.sort_by(& &1["offset"])

    {bound, inert} =
      Enum.split_with(candidates, fn cand ->
        match?({:ok, _}, Words.resolve(words, cand["text"]))
      end)

    triggers =
      bound
      |> Enum.with_index()
      |> Enum.map(fn {cand, idx} ->
        {:ok, word} = Words.resolve(words, cand["text"])
        stop = next_offset(bound, idx, byte_size(prompt))

        clause =
          prompt
          |> binary_part(cand["offset"], stop - cand["offset"])
          |> String.trim()

        %{
          "word_id" => word["word_id"],
          "spelling" => cand["text"],
          "offset" => cand["offset"],
          "clause" => clause,
          "capability" => word["capability"]
        }
      end)

    inert =
      Enum.map(inert, fn cand ->
        %{
          "text" => cand["text"],
          "offset" => cand["offset"],
          "did_you_mean" => near_match(words, cand["text"])
        }
      end)

    preamble =
      case bound do
        [] -> prompt
        [first | _] -> prompt |> binary_part(0, first["offset"]) |> String.trim()
      end

    %{
      "prompt_sha256" => :crypto.hash(:sha256, prompt) |> Base.encode16(case: :lower),
      "triggers" => triggers,
      "inert" => inert,
      "preamble" => preamble,
      "trigger_count" => length(triggers),
      "receipt_required" => length(triggers) > 1
    }
  end

  @doc """
  The live parse: registry from the ledger, and the parse
  receipt written when there is anything to receipt (≥1 bound
  trigger or ≥1 inert candidate). Returns `{:ok, parse}` with
  `receipt_id` added when the receipt was written.
  """
  def parse_prompt(prompt, opts \\ []) do
    case Words.list() do
      {:ok, words} ->
        result = parse(prompt, words)

        if Ledger.enabled?() and (result["triggers"] != [] or result["inert"] != []) do
          receipt_id =
            "mwp-" <>
              Integer.to_string(:os.system_time(:millisecond)) <>
              "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))

          detail =
            Jason.encode!(%{
              "prompt_sha256" => result["prompt_sha256"],
              "triggers" =>
                Enum.map(result["triggers"], fn t ->
                  Map.take(t, ["word_id", "spelling", "offset", "clause", "capability"])
                end),
              "inert" => result["inert"],
              "receipt_required" => result["receipt_required"]
            })

          case Ledger.seed_receipt(
                 receipt_id,
                 "learning.magic_words.parse",
                 "parsed",
                 detail,
                 opts[:correlation] || ""
               ) do
            :ok -> {:ok, Map.put(result, "receipt_id", receipt_id)}
            {:error, reason} -> {:error, reason}
          end
        else
          {:ok, result}
        end

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Candidates

  defp hash_candidates(prompt) do
    @hash_candidate
    |> Regex.scan(prompt, return: :index)
    |> Enum.map(fn [{off, len}, _group] ->
      %{"text" => binary_part(prompt, off, len), "offset" => off}
    end)
  end

  defp slash_candidates(prompt) do
    @slash_candidate
    |> Regex.scan(prompt, return: :index)
    |> Enum.map(fn [{off, len}, _group] -> {off, len} end)
    |> Enum.filter(fn {off, _len} ->
      # A slash candidate must start a word: start of prompt or
      # after whitespace. "and/or" and "https://x" fail this.
      off == 0 or String.trim(binary_part(prompt, off - 1, 1)) == ""
    end)
    |> Enum.map(fn {off, len} -> %{"text" => binary_part(prompt, off, len), "offset" => off} end)
  end

  defp next_offset(bound, idx, prompt_size) do
    case Enum.at(bound, idx + 1) do
      nil -> prompt_size
      next -> next["offset"]
    end
  end

  # ------------------------------------------------------------------
  # Near-match (the suggestion leg of the parser)

  @doc """
  The registered spelling a piece of inert text almost used:
  within edit distance 2 of the candidate (compared without
  the `#`/`/` sigil, case-insensitively), or sharing a prefix
  of ≥5 characters with it. `nil` when nothing is close — the
  parser suggests only when the intent is legible.
  """
  def near_match(words, text) do
    body = text |> String.trim_leading("#") |> String.trim_leading("/") |> String.downcase()

    candidates =
      Enum.flat_map(words, fn word ->
        Enum.map(Words.spellings_of(word), fn spelling ->
          held =
            spelling |> String.trim_leading("#") |> String.trim_leading("/") |> String.downcase()

          {spelling, held}
        end)
      end)

    found =
      Enum.find(candidates, fn {_spelling, held} ->
        levenshtein(body, held) <= 2 or
          (String.length(body) >= 5 and String.starts_with?(held, binary_part(body, 0, 5))) or
          (String.length(held) >= 5 and String.starts_with?(body, binary_part(held, 0, 5)))
      end)

    case found do
      nil -> nil
      {spelling, _held} -> spelling
    end
  end

  @doc "Levenshtein distance (small strings — spellings, not prose)."
  def levenshtein(a, b) do
    a_chars = String.graphemes(a)
    b_chars = String.graphemes(b)

    first_row = Enum.to_list(0..length(b_chars))

    final_row =
      Enum.reduce(Enum.with_index(a_chars, 1), first_row, fn {a_char, i}, prev_row ->
        Enum.reduce(Enum.with_index(b_chars, 1), [i], fn {b_char, j}, acc ->
          cost = if a_char == b_char, do: 0, else: 1

          value =
            min(
              Enum.at(acc, -1) + 1,
              min(Enum.at(prev_row, j) + 1, Enum.at(prev_row, j - 1) + cost)
            )

          acc ++ [value]
        end)
      end)

    List.last(final_row)
  end
end
