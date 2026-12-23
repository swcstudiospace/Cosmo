defmodule OmegaHost.Learning.Words.Parser do
  @moduledoc """
  The Magic Words parser (addendum design points 1–3): prose in,
  a small graph of directed work out.

    * **Scoped triggers** — a bound trigger governs the clause
      from its own position to the next *bound* trigger or the
      prompt's end. Text before the first bound trigger is the
      unscoped preamble, returned as such.
    * **Sentence-end binding** (json-xml-continuum W3, per
      `schemas/tag-grammar.md`) — a bound trigger at the end of a
      sentence binds *retrospectively*: its clause is the sentence
      it closes (from the sentence's start, or from the end of the
      previous sentence-end binding's clause, whichever is later),
      with the trigger text removed. The canonical surface form is
      the tag immediately **before** the sentence terminator
      (`… grade #TrackPlan.`); the after-terminator form
      (`… grade. #TrackPlan`) is accepted and normalised to the
      same binding. One binding per sentence: a second bound
      trigger closing the same sentence falls back to the forward
      (base) rule. Mid-sentence triggers keep the base rule, and
      the two forms may mix in one prompt.
    * **Registered vocabulary only** — candidates are `#Word`
      tokens anywhere in prose and `/word` tokens at a word
      boundary (so `and/or` and `https://…` never become
      candidates). A candidate the registry does not hold is
      **inert**: it stays part of its clause's text, never
      bounds a clause, and is reported in the result's `inert`
      list — with a did-you-mean hint when it sits within
      Levenshtein distance 2 of **exactly one** registered word
      (compared case-insensitively against the word_id and the
      hash spelling; a tie yields no hint). A hint never binds.
    * **Parse receipt** — when the prompt carries more than one
      bound trigger, `parse/2` produces the JSON-shaped parse
      receipt of tag-grammar.md §4 in the result's
      `parse_receipt` field (trigger → clause → capability, plus
      `unbound_sentences` and `inert_words`). Single-tag and
      zero-tag prompts produce none (`parse_receipt: nil`).
      Independently, when the ledger is enabled and the prompt
      carried at least one bound trigger or one inert candidate,
      `parse_prompt/2` ledgers the parse as a
      `learning.magic_words.parse` receipt; `receipt_required`
      says a receipt was required (more than one bound trigger)
      whether or not the ledger was there to write it.

  Sentence segmentation (W3 choice, simplest reading of the
  grammar): a sentence is a maximal run of text terminated by
  `.`, `!` or `?` followed by whitespace or end of prompt; a
  trailing fragment without a terminator is a final sentence,
  except a fragment consisting of a single `#word`/`/word`
  token, which is a tag tail of the previous sentence. Known
  failure modes: abbreviations (`Dr. Smith`) and quoted
  terminators split early; decimals are safe (a `.` not followed
  by whitespace or end of prompt is not a terminator).

  `parse/2` is pure over a word list (unit-testable, and the
  same code the chat surface's mirror describes); `parse_prompt/2`
  is the live form — registry from the ledger, receipt written.
  """

  alias OmegaHost.Continuum.Ledger
  alias OmegaHost.Learning.Words

  @hash_candidate ~r/#([A-Za-z][A-Za-z0-9-]*)/
  @slash_candidate ~r/\/([a-z][a-z0-9-]*)/
  @terminators [".", "!", "?"]

  @doc """
  Parse `prompt` against `words` (a registry list as
  `Words.list/0` returns). Pure. Returns the parse map:
  `triggers` (bound, in order, each with its clause, capability,
  `position` — `"sentence-end"` or `"forward"` — and
  `sentence_index`), `bindings` (the receipt-shaped view of the
  triggers), `inert` (unregistered candidates, with any
  did-you-mean hint and their `sentence_index`), `sentences`,
  `unbound_sentences`, `preamble`, `trigger_count`,
  `receipt_required`, `parse_receipt` (the §4 receipt map when
  more than one trigger binds, else `nil`), and the prompt's
  sha256.
  """
  def parse(prompt, words) when is_binary(prompt) and is_list(words) do
    candidates =
      (hash_candidates(prompt) ++ slash_candidates(prompt))
      |> Enum.sort_by(& &1["offset"])

    {bound, inert_candidates} =
      Enum.split_with(candidates, fn cand ->
        match?({:ok, _}, Words.resolve(words, cand["text"]))
      end)

    sentences = segment_sentences(prompt)
    triggers = build_triggers(prompt, bound, sentences, words)
    unbound = unbound_sentences(sentences, triggers)

    inert =
      Enum.map(inert_candidates, fn cand ->
        %{
          "text" => cand["text"],
          "offset" => cand["offset"],
          "sentence_index" => sentence_index_at(sentences, cand["offset"]),
          "did_you_mean" => near_match(words, cand["text"])
        }
      end)

    bindings =
      Enum.map(triggers, fn t ->
        %{
          "trigger" => t["spelling"],
          "word_id" => t["word_id"],
          "capability_kind" => t["capability"]["kind"],
          "position" => t["position"],
          "sentence_index" => t["sentence_index"],
          "clause" => receipt_clause(t)
        }
      end)

    sha256 = :crypto.hash(:sha256, prompt) |> Base.encode16(case: :lower)

    parse_receipt =
      if length(triggers) > 1 do
        %{
          "receipt" => "parse-receipt",
          "registry" => "omega-prime-magic-words",
          "registry_version" => 1,
          "prompt_sha256" => sha256,
          "bindings" => bindings,
          "unbound_sentences" => unbound,
          "inert_words" =>
            Enum.map(inert, fn entry ->
              base = %{"word" => entry["text"], "sentence_index" => entry["sentence_index"]}

              case entry["did_you_mean"] do
                nil -> base
                hint -> Map.put(base, "did_you_mean", hint_word_id(words, hint))
              end
            end)
        }
      end

    preamble =
      case bound do
        [] -> prompt
        [first | _] -> prompt |> binary_part(0, first["offset"]) |> String.trim()
      end

    %{
      "prompt_sha256" => sha256,
      "triggers" => triggers,
      "bindings" => bindings,
      "inert" => inert,
      "sentences" => sentences,
      "unbound_sentences" => unbound,
      "preamble" => preamble,
      "trigger_count" => length(triggers),
      "receipt_required" => length(triggers) > 1,
      "parse_receipt" => parse_receipt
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
                  Map.take(t, [
                    "word_id",
                    "spelling",
                    "offset",
                    "clause",
                    "capability",
                    "position",
                    "sentence_index"
                  ])
                end),
              "inert" => result["inert"],
              "receipt_required" => result["receipt_required"],
              "parse_receipt" => result["parse_receipt"]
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
  # Sentence segmentation (tag-grammar.md §2, W3 segmenter)

  @doc """
  Segment `prompt` into sentences: maximal runs terminated by
  `.`/`!`/`?` followed by whitespace or end of prompt, plus a
  trailing unterminated fragment when it carries real text. A
  trailing fragment that is a single `#word`/`/word` token is a
  tag tail and merges into the previous sentence. Each sentence
  is a map with `index`, `start`/`end` byte offsets (end
  exclusive, terminator included) and trimmed `text`.
  """
  def segment_sentences(prompt) when is_binary(prompt) do
    terminator_offsets =
      ~r/[.!?](?=\s|$)/
      |> Regex.scan(prompt, return: :index)
      |> Enum.map(fn [{off, 1}] -> off end)

    segments =
      Enum.reduce(terminator_offsets, {0, []}, fn off, {start, acc} ->
        {off + 1, [{start, off + 1} | acc]}
      end)
      |> then(fn {start, acc} -> Enum.reverse([{start, byte_size(prompt)} | acc]) end)
      |> Enum.reject(fn {start, stop} ->
        stop <= start or String.trim(binary_part(prompt, start, stop - start)) == ""
      end)

    segments
    |> merge_tag_tails(prompt)
    |> Enum.with_index()
    |> Enum.map(fn {{start, stop}, idx} ->
      %{
        "index" => idx,
        "start" => start,
        "end" => stop,
        "text" => prompt |> binary_part(start, stop - start) |> String.trim()
      }
    end)
  end

  # A fragment that is nothing but one candidate token (the
  # after-terminator surface form with no terminator of its own)
  # belongs to the sentence before it.
  defp merge_tag_tails(segments, prompt) do
    Enum.reduce(segments, [], fn {start, stop} = segment, acc ->
      text = prompt |> binary_part(start, stop - start) |> String.trim()

      case acc do
        [{prev_start, _prev_stop} | rest] ->
          if Regex.match?(~r/^[#\/][A-Za-z][A-Za-z0-9-]*$/, text) do
            [{prev_start, stop} | rest]
          else
            [segment | acc]
          end

        [] ->
          [segment | acc]
      end
    end)
    |> Enum.reverse()
  end

  # ------------------------------------------------------------------
  # Trigger binding — sentence-end retrospective, else forward

  defp build_triggers(prompt, bound, sentences, words) do
    {triggers, _state} =
      Enum.map_reduce(
        Enum.with_index(bound),
        %{bound_sentences: MapSet.new(), prev_end: 0},
        fn {cand, idx}, state ->
          {:ok, word} = Words.resolve(words, cand["text"])
          stop = next_offset(bound, idx, byte_size(prompt))

          case sentence_end_sentence(prompt, cand, sentences, words, state.bound_sentences) do
            {:ok, sentence} ->
              clause_start = max(sentence["start"], min(state.prev_end, cand["offset"]))

              clause =
                prompt
                |> binary_part(clause_start, cand["offset"] - clause_start)
                |> String.trim()
                |> strip_trailing_terminator()

              trigger = %{
                "word_id" => word["word_id"],
                "spelling" => cand["text"],
                "offset" => cand["offset"],
                "clause" => clause,
                "capability" => word["capability"],
                "position" => "sentence-end",
                "sentence_index" => sentence["index"]
              }

              new_state = %{
                state
                | bound_sentences: MapSet.put(state.bound_sentences, sentence["index"]),
                  prev_end: max(sentence["end"], cand["offset"] + byte_size(cand["text"]))
              }

              {trigger, new_state}

            :forward ->
              clause =
                prompt
                |> binary_part(cand["offset"], stop - cand["offset"])
                |> String.trim()

              trigger = %{
                "word_id" => word["word_id"],
                "spelling" => cand["text"],
                "offset" => cand["offset"],
                "clause" => clause,
                "capability" => word["capability"],
                "position" => "forward",
                "sentence_index" => sentence_index_at(sentences, cand["offset"])
              }

              {trigger, state}
          end
        end
      )

    triggers
  end

  # A bound candidate is at a sentence end when (a) it sits inside
  # a sentence and nothing but the terminator follows it there,
  # with real sentence text before it, or (b) it is the first
  # token after a sentence terminator (the after-terminator
  # surface form), in which case it closes the sentence that
  # terminator ends. A sentence already bound by an earlier
  # sentence-end trigger cannot be bound again (§3.3).
  defp sentence_end_sentence(prompt, cand, sentences, words, bound_sentences) do
    cand_end = cand["offset"] + byte_size(cand["text"])

    containing =
      Enum.find(sentences, fn s -> cand["offset"] >= s["start"] and cand["offset"] < s["end"] end)

    closes_containing =
      if containing do
        after_text = binary_part(prompt, cand_end, containing["end"] - cand_end)

        before_text =
          prompt
          |> binary_part(containing["start"], cand["offset"] - containing["start"])
          |> String.trim()

        only_bound_tags_follow?(after_text, words) and before_text != "" and
          not MapSet.member?(bound_sentences, containing["index"])
      else
        false
      end

    if closes_containing do
      {:ok, containing}
    else
      case sentence_before_terminator(prompt, cand, sentences, bound_sentences) do
        nil -> :forward
        sentence -> {:ok, sentence}
      end
    end
  end

  # True when `text` is nothing but whitespace, other *bound*
  # trigger tokens, and at most one sentence terminator — the
  # shape of a sentence close, including the §3.3 shape where a
  # second bound trigger also sits at the close (the first binds;
  # the second is then handled by the caller's already-bound
  # check and falls back to forward).
  defp only_bound_tags_follow?(text, words) do
    tokens =
      ~r/[#\/][A-Za-z][A-Za-z0-9-]*/
      |> Regex.scan(text)
      |> Enum.map(fn [token] -> token end)

    rest =
      ~r/[#\/][A-Za-z][A-Za-z0-9-]*/
      |> Regex.replace(text, "")
      |> String.trim()

    rest in ["", ".", "!", "?"] and
      Enum.all?(tokens, fn token -> match?({:ok, _}, Words.resolve(words, token)) end)
  end

  defp sentence_before_terminator(prompt, cand, sentences, bound_sentences) do
    # Walk back over whitespace from the candidate: if the first
    # non-space byte is a terminator that ends a sentence, and the
    # candidate is not itself inside that sentence (the merged
    # tag-tail case is handled by the containing rule), the
    # candidate closes that sentence — but only when nothing but
    # an optional terminator follows the candidate in the prompt.
    # That trailing condition is what separates the
    # after-terminator surface form (`… estate. #TrackPlan`) from
    # a leading trigger opening the next sentence
    # (`… estate. #TrackPlan Please program …`), which stays
    # forward under the base rule.
    cand_end = cand["offset"] + byte_size(cand["text"])
    remainder = prompt |> binary_part(cand_end, byte_size(prompt) - cand_end) |> String.trim()
    idx = skip_space_back(prompt, cand["offset"] - 1)

    if remainder in ["", ".", "!", "?"] and idx >= 0 and
         binary_part(prompt, idx, 1) in @terminators do
      Enum.find(sentences, fn s ->
        s["end"] - 1 == idx and cand["offset"] >= s["end"] and
          not MapSet.member?(bound_sentences, s["index"])
      end)
    end
  end

  defp skip_space_back(_prompt, idx) when idx < 0, do: -1

  defp skip_space_back(prompt, idx) do
    if binary_part(prompt, idx, 1) in [" ", "\t", "\n", "\r"] do
      skip_space_back(prompt, idx - 1)
    else
      idx
    end
  end

  defp strip_trailing_terminator(text) do
    if String.ends_with?(text, @terminators) do
      text |> binary_part(0, byte_size(text) - 1) |> String.trim()
    else
      text
    end
  end

  defp sentence_index_at(sentences, offset) do
    case Enum.find(sentences, fn s -> offset >= s["start"] and offset < s["end"] end) do
      nil -> nil
      sentence -> sentence["index"]
    end
  end

  defp unbound_sentences(sentences, triggers) do
    governed =
      Enum.reduce(triggers, MapSet.new(), fn t, acc ->
        case t["position"] do
          "sentence-end" ->
            MapSet.put(acc, t["sentence_index"])

          _forward ->
            # A forward trigger governs its containing sentence and
            # every sentence its clause reaches into; the clause
            # end is approximated by the next trigger's offset,
            # already encoded in the trigger list order — here the
            # containing sentence plus any sentence that starts
            # before the prompt end and at/after this trigger and
            # before the next trigger is covered by construction:
            # use the trigger's own sentence only, plus sentences
            # fully after it up to the next trigger, computed by
            # the caller-visible rule below.
            MapSet.put(acc, t["sentence_index"])
        end
      end)

    # Forward clauses run to the next bound trigger, so sentences
    # between a forward trigger and the next trigger are governed.
    governed =
      triggers
      |> Enum.chunk_every(2, 1, [nil])
      |> Enum.reduce(governed, fn
        [t, next], acc ->
          if t["position"] == "forward" do
            limit = if next, do: next["offset"], else: :infinity

            Enum.reduce(sentences, acc, fn s, inner ->
              if s["start"] >= t["offset"] and (limit == :infinity or s["start"] < limit) do
                MapSet.put(inner, s["index"])
              else
                inner
              end
            end)
          else
            acc
          end

        _pair, acc ->
          acc
      end)

    sentences
    |> Enum.map(& &1["index"])
    |> Enum.reject(&MapSet.member?(governed, &1))
  end

  # The receipt's clause is the governed text with the trigger
  # itself removed (tag-grammar.md §4). Sentence-end clauses
  # already exclude the trigger; forward clauses open with it.
  defp receipt_clause(trigger) do
    clause = trigger["clause"]
    spelling = trigger["spelling"]

    if trigger["position"] == "forward" and String.starts_with?(clause, spelling) do
      clause
      |> binary_part(byte_size(spelling), byte_size(clause) - byte_size(spelling))
      |> String.trim()
    else
      clause
    end
  end

  defp hint_word_id(words, hint_spelling) do
    case Words.resolve(words, hint_spelling) do
      {:ok, word} ->
        word["word_id"]

      :unknown ->
        hint_spelling |> String.trim_leading("#") |> String.trim_leading("/") |> String.downcase()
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
  The registered spelling a piece of inert text almost used
  (tag-grammar.md §6): the candidate — sigil stripped,
  case-insensitive — sits within Levenshtein distance 2 of
  **exactly one** registered word, compared against both its
  `word_id` and its hash spelling without the `#`. A tie (two
  registered words within distance 2) yields `nil`: ambiguity is
  reported as inert with no suggestion. `nil` also when nothing
  is close — the parser suggests only when the intent is
  legible, and a suggestion never binds.
  """
  def near_match(words, text) do
    body = text |> String.trim_leading("#") |> String.trim_leading("/") |> String.downcase()

    close =
      Enum.filter(words, fn word ->
        targets =
          [word["word_id"], hash_body(word)]
          |> Enum.reject(&is_nil/1)
          |> Enum.map(&String.downcase/1)

        Enum.any?(targets, fn target -> levenshtein(body, target) <= 2 end)
      end)

    case close do
      [word] -> Words.spellings_of(word) |> List.first()
      _ -> nil
    end
  end

  defp hash_body(word) do
    case (word["spellings"] || %{})["hash"] do
      nil -> nil
      hash -> String.trim_leading(hash, "#")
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
