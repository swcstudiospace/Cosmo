defmodule OmegaHost.Cognitiveos.Kernel do
  @moduledoc """
  The pure CognitiveOS operations (SPEC 1.0.0): the §4.1 weight-update
  rule in exact rational arithmetic, the §6.1 measures (including the
  normative fixed-point `ln`), and the §6.2 two-part level readout.

  No floating-point value appears anywhere in this module: weights
  and measures are fixed-point integers, update factors are
  `{num, den}` integer pairs kept exact (arbitrary precision), and
  every rounding is the SPEC's pinned rule (largest remainder at
  SCALE 10^9 for weights; round-half-even for the micro measures).
  All functions are pure functions of recorded data (I12).
  """

  @scale 1_000_000_000
  @ln_scale 1_000_000_000_000_000_000

  def scale, do: @scale

  @kernel_states ~w(proposed active gated held landed)
  def kernel_states, do: @kernel_states

  # ------------------------------------------------------------------
  # Exact rationals as {num, den}, den > 0, reduced by gcd.

  def rat(num, den) when is_integer(num) and is_integer(den) and den > 0 do
    g = Integer.gcd(num, den)
    {div(num, g), div(den, g)}
  end

  def rat(num, den),
    do: raise(ArgumentError, "rat requires integer num and den > 0, got: #{inspect({num, den})}")

  def rat_mul({a, b}, {c, d}) when is_integer(a) and is_integer(b) and is_integer(c) and is_integer(d),
    do: rat(a * c, b * d)

  def rat_mul(a, b),
    do: raise(ArgumentError, "rat_mul requires integer {num, den} pairs, got: #{inspect({a, b})}")

  def rat_add({a, b}, {c, d}) when is_integer(a) and is_integer(b) and is_integer(c) and is_integer(d),
    do: rat(a * d + c * b, b * d)

  def rat_add(a, b),
    do: raise(ArgumentError, "rat_add requires integer {num, den} pairs, got: #{inspect({a, b})}")

  # ------------------------------------------------------------------
  # §4.1 step 2 — largest-remainder renormalisation to SCALE.
  #
  # Input: [{branch_id, {num, den}}] (exact unnormalised scores U_i).
  # Output: [{branch_id, weight}] sorted by branch_id, summing to
  # exactly SCALE. Each share is U_i / T * SCALE; floors are taken,
  # and the residue goes one unit at a time to the largest fractional
  # remainders, ties broken by branch_id ascending.

  def normalise([]), do: raise(ArgumentError, "normalise requires at least one score")

  def normalise(scores) do
    Enum.each(scores, fn
      {id, {num, den}}
      when is_binary(id) and is_integer(num) and is_integer(den) and den > 0 and num >= 0 ->
        :ok

      other ->
        raise ArgumentError,
              "normalise scores must be {binary branch_id, {num >= 0, den > 0}} integer pairs, got: #{inspect(other)}"
    end)

    ids = Enum.map(scores, &elem(&1, 0))

    if length(Enum.uniq(ids)) != length(ids) do
      raise ArgumentError,
            "normalise branch ids must be unique, got duplicates in: #{inspect(ids)}"
    end

    scores = Enum.sort_by(scores, &elem(&1, 0))
    total = Enum.reduce(scores, {0, 1}, fn {_id, u}, acc -> rat_add(acc, u) end)
    {tn, td} = total

    if tn <= 0, do: raise(ArgumentError, "normalise requires a positive total score")

    rows =
      Enum.map(scores, fn {branch_id, {un, ud}} ->
        # share * SCALE = un * td * SCALE / (ud * tn)
        numerator = un * td * @scale
        denominator = ud * tn
        floor_w = div(numerator, denominator)
        remainder = rem(numerator, denominator)
        {branch_id, floor_w, remainder, denominator}
      end)

    residue = @scale - (rows |> Enum.map(&elem(&1, 1)) |> Enum.sum())

    ranked =
      rows
      |> Enum.sort(fn {id_a, _f_a, r_a, d_a}, {id_b, _f_b, r_b, d_b} ->
        # larger fractional remainder first: r_a/d_a vs r_b/d_b
        left = r_a * d_b
        right = r_b * d_a
        cond do
          left > right -> true
          left < right -> false
          true -> id_a <= id_b
        end
      end)
      |> Enum.take(residue)
      |> Enum.map(&elem(&1, 0))
      |> MapSet.new()

    Enum.map(rows, fn {branch_id, floor_w, _r, _d} ->
      {branch_id, floor_w + if(MapSet.member?(ranked, branch_id), do: 1, else: 0)}
    end)
  end

  @doc """
  §4.1 in full: apply one batch of evidence items to a weight vector.
  `weights` is `[{branch_id, weight}]`; `batch` is a list of evidence
  item maps with string keys (`target_branch_id`, `factor` as
  `%{"num" => n, "den" => d}`). Returns the new weight vector.
  """
  def apply_batch(weights, batch) when not is_list(batch) do
    raise ArgumentError, "apply_batch batch must be a list, got: #{inspect(batch)}"
  end

  def apply_batch(weights, batch) do
    Enum.each(weights, fn
      {id, w} when is_binary(id) and is_integer(w) and w >= 0 ->
        :ok

      other ->
        raise ArgumentError, "apply_batch weights must be {binary branch_id, weight >= 0} integer pairs, got: #{inspect(other)}"
    end)

    weight_ids = Enum.map(weights, &elem(&1, 0))

    if length(Enum.uniq(weight_ids)) != length(weight_ids) do
      raise ArgumentError,
            "apply_batch branch ids must be unique, got duplicates in: #{inspect(weight_ids)}"
    end

    Enum.each(batch, fn
      %{"factor" => %{"num" => num, "den" => den}}
      when is_integer(num) and is_integer(den) and den > 0 and num >= 0 ->
        :ok

      other ->
        raise ArgumentError, "apply_batch factors must be integer {num >= 0, den > 0}, got: #{inspect(other)}"
    end)

    Enum.each(batch, fn item ->
      target = if is_map(item), do: item["target_branch_id"]

      unless is_binary(target) and target in weight_ids do
        raise ArgumentError,
              "apply_batch target_branch_id must be a known binary branch id, got: #{inspect(target)}"
      end
    end)

    factors =
      Enum.reduce(batch, %{}, fn item, acc ->
        branch = item["target_branch_id"]
        factor = {item["factor"]["num"], item["factor"]["den"]}
        Map.update(acc, branch, factor, &rat_mul(&1, factor))
      end)

    scores =
      Enum.map(weights, fn {branch_id, w} ->
        {num, den} = Map.get(factors, branch_id, {1, 1})
        {branch_id, rat(w * num, den)}
      end)

    normalise(scores)
  end

  @doc "Normalise seed weights (the §4.1 step-2 procedure with all factors 1) — snapshot 0."
  def normalise_seeds(branches) do
    branches
    |> Enum.map(fn
      %{} = b -> {b["branch_id"], {b["seed_weight"], 1}}
      other -> raise ArgumentError, "normalise_seeds branches must be maps, got: #{inspect(other)}"
    end)
    |> normalise()
  end

  # F75: every measure/argmax entry point validates its vector and
  # raises ArgumentError (never Arithmetic/FunctionClause) on corrupt
  # input, so callers can rescue one error class.
  defp validate_weights!(weights) when is_list(weights) do
    Enum.each(weights, fn
      {id, w} when is_binary(id) and is_integer(w) and w >= 0 -> :ok
      other -> raise ArgumentError, "weights must be {binary branch_id, integer weight >= 0} pairs, got: #{inspect(other)}"
    end)

    ids = Enum.map(weights, &elem(&1, 0))

    if length(Enum.uniq(ids)) != length(ids) do
      raise ArgumentError, "weight branch ids must be unique, got duplicates in: #{inspect(ids)}"
    end

    weights
  end

  defp validate_weights!(other),
    do: raise(ArgumentError, "weights must be a list of {branch_id, weight} pairs, got: #{inspect(other)}")

  @doc "The argmax branch of a weight vector: highest weight, ties by branch_id ascending (§5.2)."
  def argmax(weights) do
    weights
    |> validate_weights!()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce(nil, fn {id, w}, best ->
      cond do
        best == nil -> {id, w}
        w > elem(best, 1) -> {id, w}
        true -> best
      end
    end)
  end

  # ------------------------------------------------------------------
  # §6.1 measures — pure functions of a recorded weight vector.
  # `weights` is [{branch_id, weight}].

  def concentration([]), do: 0
  def concentration(weights), do: weights |> validate_weights!() |> Enum.map(&elem(&1, 1)) |> Enum.max()

  @doc "round_half_even(num / den) for non-negative integers."
  def div_round_half_even(num, den)
      when is_integer(num) and is_integer(den) and num >= 0 and den > 0 do
    q = div(num, den)
    r = rem(num, den)
    twice = 2 * r

    cond do
      twice > den -> q + 1
      twice == den and rem(q, 2) == 1 -> q + 1
      true -> q
    end
  end

  def div_round_half_even(num, den),
    do: raise(ArgumentError, "div_round_half_even requires integer num >= 0 and den > 0, got: #{inspect({num, den})}")

  @doc "N_eff at scale 10^6 (§6.1): round_half_even(10^6 x SCALE^2 / sum w_i^2)."
  def neff_micro(weights) do
    weights = validate_weights!(weights)
    sum_sq = Enum.reduce(weights, 0, fn {_id, w}, acc -> acc + w * w end)
    if sum_sq == 0, do: 0, else: div_round_half_even(1_000_000 * @scale * @scale, sum_sq)
  end

  # The normative fixed-point ln (§6.1), ported rule-for-rule from
  # the Rattle kernel's measures.rt: atanh series at scale 10^18,
  # k = 0..59, every fixed-point division truncating toward zero
  # (Elixir's div/2), term recurrence via z2 = trunc(z*z / 10^18).

  defp fx_mul(a, b), do: div(a * b, @ln_scale)

  defp ln_from_z(z) do
    z2 = fx_mul(z, z)

    {total, _term} =
      Enum.reduce(0..59, {0, z}, fn k, {total, term} ->
        {total + div(term, 2 * k + 1), fx_mul(term, z2)}
      end)

    2 * total
  end

  @doc "ln 2 under the pinned series (SPEC §10.5: 693147180559945290)."
  def ln_two, do: ln_from_z(div(@ln_scale, 3))

  @doc "The normative ln of the positive rational num/den, at 10^18 fixed point (§6.1)."
  def ln_ratio(num, den) when is_integer(num) and is_integer(den) and num > 0 and den > 0 do
    {n, d, e} = scale_to_mantissa(num, den, 0)
    m_fixed = div(n * @ln_scale, d)
    z = div((m_fixed - @ln_scale) * @ln_scale, m_fixed + @ln_scale)
    ln_from_z(z) + e * ln_two()
  end

  def ln_ratio(num, den),
    do: raise(ArgumentError, "ln_ratio requires positive integer num and den, got: #{inspect({num, den})}")

  defp scale_to_mantissa(n, d, e) when n < d, do: scale_to_mantissa(n * 2, d, e - 1)
  defp scale_to_mantissa(n, d, e) when n >= 2 * d, do: scale_to_mantissa(n, d * 2, e + 1)
  defp scale_to_mantissa(n, d, e), do: {n, d, e}

  @doc """
  Normalised entropy at scale 10^6 (§6.1): the sum is accumulated as
  sum trunc(w_i x ln p_i / SCALE) in signed 10^18 fixed point, and
  H_micro = round_half_even(10^6 x (-sum) / ln n).
  """
  def h_micro(weights) do
    weights = validate_weights!(weights)
    n = length(weights)

    if n < 2 do
      0
    else
      sum =
        Enum.reduce(weights, 0, fn {_id, w}, acc ->
          if w == 0, do: acc, else: acc + div(w * ln_ratio(w, @scale), @scale)
        end)

      cond do
        sum >= 0 ->
          0

        true ->
          ln_n = ln_ratio(n, 1)
          if ln_n <= 0, do: 0, else: div_round_half_even(1_000_000 * -sum, ln_n)
      end
    end
  end

  @doc "CoherenceReport (§9): the three measures over one recorded weight vector."
  def coherence_report(weights) do
    %{
      "concentration" => concentration(weights),
      "h_micro" => h_micro(weights),
      "neff_micro" => neff_micro(weights),
      "branch_count" => length(weights)
    }
  end

  # ------------------------------------------------------------------
  # §6.2 — the two-part Rainforest level readout (derived view only).
  #
  # `snapshots` is the recorded history in order: maps with
  # "snapshot_seq", "weights" ([{branch_id, weight}]) and "cut"
  # ([[node_id, seq]]). `node_id` identifies the own-node seq in cuts.

  @sustain_snapshots 5
  @sustain_transitions 3
  @neff_floor 2_000_000
  @omega_neff_ceil 1_500_000

  def band(concentration) do
    cond do
      concentration < 100_000_000 -> "none"
      concentration < 300_000_000 -> "alpha"
      concentration < 500_000_000 -> "beta"
      concentration < 700_000_000 -> "gamma"
      concentration < 900_000_000 -> "delta"
      true -> "omega_candidate"
    end
  end

  def level_readout([], _node_id) do
    %{
      "level" => "none",
      "band" => "none",
      "concentration" => 0,
      "h_micro" => 0,
      "neff_micro" => 0,
      "sustain_mult" => false,
      "sustain_conv" => false,
      "window_snapshot_seqs" => []
    }
  end

  def level_readout(snapshots, node_id) do
    current = List.last(snapshots)
    report = coherence_report(current["weights"])
    c = report["concentration"]
    b = band(c)

    window = Enum.take(snapshots, -@sustain_snapshots)

    {sustain_mult, sustain_conv} =
      if length(window) < @sustain_snapshots do
        {false, false}
      else
        distinct_seqs =
          window
          |> Enum.map(fn snap -> own_seq(snap["cut"], node_id) end)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> length()

        spans = distinct_seqs >= @sustain_transitions

        mult =
          spans and
            Enum.all?(window, fn snap -> neff_micro(snap["weights"]) >= @neff_floor end)

        conv =
          spans and
            Enum.all?(window, fn snap ->
              concentration(snap["weights"]) >= 900_000_000 and
                neff_micro(snap["weights"]) <= @omega_neff_ceil
            end)

        {mult, conv}
      end

    level =
      cond do
        sustain_conv -> "omega"
        sustain_mult -> "delta"
        b == "omega_candidate" -> "delta"
        true -> b
      end

    %{
      "level" => level,
      "band" => b,
      "concentration" => c,
      "h_micro" => report["h_micro"],
      "neff_micro" => report["neff_micro"],
      "sustain_mult" => sustain_mult,
      "sustain_conv" => sustain_conv,
      "window_snapshot_seqs" => Enum.map(window, & &1["snapshot_seq"])
    }
  end

  defp own_seq(cut, node_id) when is_list(cut) do
    Enum.find_value(cut, fn
      [n, s] -> if n == node_id, do: s
      {n, s} -> if n == node_id, do: s
      _other -> nil
    end)
  end

  defp own_seq(_cut, _node_id), do: nil

  # ------------------------------------------------------------------
  # Canonical weight-vector form (§8.2)

  @doc "A weight vector as the canonical list of %{branch_id, weight} maps, sorted by branch_id."
  def weight_vector(weights) do
    weights
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {branch_id, w} -> %{"branch_id" => branch_id, "weight" => w} end)
  end

  @doc "A canonical weight-vector list back to [{branch_id, weight}] tuples."
  def weights_from_vector(vector) when is_list(vector) do
    Enum.map(vector, fn
      %{"branch_id" => id, "weight" => w} when is_binary(id) and is_integer(w) and w >= 0 -> {id, w}
      other -> raise ArgumentError, "malformed weight vector row: #{inspect(other)}"
    end)
    |> validate_weights!()
  end

  def weights_from_vector(other),
    do: raise(ArgumentError, "weight vector must be a list, got: #{inspect(other)}")
end
