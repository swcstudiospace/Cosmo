defmodule CosmoHost.Agent.SecretVault do
  @moduledoc """
  A request-boundary secret placeholder vault.

  Registered secrets (`config :cosmo_host, :agent_secret_values`, or a
  session's `:secrets` / `:secret_values` option) are replaced by stable
  placeholders before any text leaves the session toward the model, the
  journal, events or the operator. The model only ever sees the placeholder;
  when a tool call argument carries it back, the session restores the real
  value before verification and execution.

  Placeholders are derived from a digest of the secret, so the same secret
  gets the same placeholder in every request and no part of the raw secret
  appears in the placeholder. `stream_protect/3` holds a suffix that could be
  the start of a secret split across streaming chunks, so the secret is
  emitted atomically as its placeholder and never as a raw prefix.
  """

  defstruct pairs: [], restore: [], max_len: 0

  @type t :: %__MODULE__{
          pairs: [{binary(), binary()}],
          restore: [{binary(), binary()}],
          max_len: non_neg_integer()
        }

  @doc "A vault from the configured `:agent_secret_values`."
  @spec configured() :: t()
  def configured do
    new(Application.get_env(:cosmo_host, :agent_secret_values, []))
  end

  @doc """
  Build a vault. `source` may be a list of secret binaries, a map or keyword
  list whose values are secrets, a `%SecretVault{}`, or nil.
  """
  @spec new(term()) :: t()
  def new(%__MODULE__{} = vault), do: vault
  def new(nil), do: new([])

  def new(source) when is_map(source) do
    source
    |> Map.values()
    |> new()
  end

  def new(source) when is_list(source) do
    secrets =
      source
      |> Enum.flat_map(fn
        value when is_binary(value) -> [value]
        {_name, value} when is_binary(value) -> [value]
        _other -> []
      end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()
      |> Enum.sort_by(fn secret -> {-byte_size(secret), secret} end)

    pairs =
      secrets
      |> Enum.reduce({[], %{}}, fn secret, {acc, used} ->
        placeholder = placeholder(secret, used)
        {[{secret, placeholder} | acc], Map.put(used, placeholder, true)}
      end)
      |> elem(0)
      |> Enum.reverse()

    %__MODULE__{
      pairs: pairs,
      restore: Enum.map(pairs, fn {secret, placeholder} -> {placeholder, secret} end),
      max_len: secrets |> Enum.map(&byte_size/1) |> Enum.max(fn -> 0 end)
    }
  end

  def new(_source), do: new([])

  @doc "A vault carrying the secrets of both vaults."
  @spec merge(t(), t()) :: t()
  def merge(%__MODULE__{} = first, %__MODULE__{} = second) do
    new(Enum.map(first.pairs ++ second.pairs, fn {secret, _placeholder} -> secret end))
  end

  defp placeholder(secret, used) do
    digest =
      :crypto.hash(:sha256, secret)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 16)

    candidate = "__COSMO_SECRET_" <> digest <> "__"

    if Map.has_key?(used, candidate) do
      Enum.find_value(1..99, candidate, fn n ->
        next = "__COSMO_SECRET_" <> digest <> "_" <> Integer.to_string(n) <> "__"
        if Map.has_key?(used, next), do: nil, else: next
      end)
    else
      candidate
    end
  end

  @doc "Replace every registered secret in `term` with its placeholder."
  @spec protect(t(), term()) :: term()
  def protect(%__MODULE__{pairs: []}, term), do: term

  def protect(%__MODULE__{} = vault, term) when is_binary(term),
    do: replace_secrets(term, vault.pairs)

  def protect(vault, [head | tail]), do: [protect(vault, head) | protect(vault, tail)]

  def protect(vault, term) when is_tuple(term) do
    term |> Tuple.to_list() |> then(&protect(vault, &1)) |> List.to_tuple()
  end

  def protect(vault, %{} = term) do
    Map.new(term, fn {key, value} -> {key, protect(vault, value)} end)
  end

  def protect(_vault, term), do: term

  @doc "Replace every placeholder in `term` with its original secret."
  @spec restore(t(), term()) :: term()
  def restore(%__MODULE__{restore: []}, term), do: term

  def restore(%__MODULE__{} = vault, term) when is_binary(term),
    do: restore_binary(term, vault.restore)

  def restore(vault, [head | tail]), do: [restore(vault, head) | restore(vault, tail)]

  def restore(vault, term) when is_tuple(term) do
    term |> Tuple.to_list() |> then(&restore(vault, &1)) |> List.to_tuple()
  end

  def restore(vault, %{} = term) do
    Map.new(term, fn {key, value} -> {key, restore(vault, value)} end)
  end

  def restore(_vault, term), do: term

  defp restore_binary(binary, restore) do
    Enum.reduce(restore, binary, fn {placeholder, secret}, acc ->
      :binary.replace(acc, placeholder, secret, [:global])
    end)
  end

  @doc """
  The longest suffix of `binary` that is a proper prefix of a registered
  secret: bytes that must be held for the next chunk.
  """
  @spec hold_suffix(t(), binary()) :: non_neg_integer()
  def hold_suffix(%__MODULE__{pairs: []}, _binary), do: 0

  def hold_suffix(%__MODULE__{} = vault, binary) when is_binary(binary) do
    size = byte_size(binary)

    Enum.reduce(vault.pairs, 0, fn {secret, _placeholder}, best ->
      max = min(byte_size(secret) - 1, size)

      if max < 1 do
        best
      else
        Enum.reduce(Enum.to_list(max..1), best, fn len, acc ->
          if len <= acc do
            acc
          else
            if binary_part(binary, size - len, len) == binary_part(secret, 0, len),
              do: len,
              else: acc
          end
        end)
      end
    end)
  end

  @doc """
  Protect a streaming chunk, holding a trailing prefix of a registered secret
  until the next chunk completes it. Returns `{protected_emit, raw_rest}`.
  """
  @spec stream_protect(t(), binary(), binary()) :: {binary(), binary()}
  def stream_protect(%__MODULE__{} = vault, pending, chunk)
      when is_binary(pending) and is_binary(chunk) do
    split_protect(pending <> chunk, vault)
  end

  defp split_protect(binary, %__MODULE__{pairs: []}), do: {binary, ""}

  defp split_protect(binary, vault) do
    case earliest(binary, vault.pairs) do
      nil ->
        size = byte_size(binary)
        hold = hold_suffix(vault, binary)
        emit_len = max(size - hold, 0)
        raw = binary_part(binary, 0, emit_len)
        rest = binary_part(binary, emit_len, size - emit_len)
        {raw, rest}

      {pos, len, placeholder} ->
        prefix = binary_part(binary, 0, pos)
        rest = binary_part(binary, pos + len, byte_size(binary) - pos - len)
        {out, held} = split_protect(rest, vault)
        {IO.iodata_to_binary([prefix, placeholder, out]), held}
    end
  end

  @doc """
  Restore placeholders from a streaming chunk, holding a trailing prefix of a
  placeholder until the next chunk completes it. Returns `{restored_emit,
  raw_rest}`.
  """
  @spec stream_restore(t(), binary(), binary()) :: {binary(), binary()}
  def stream_restore(%__MODULE__{} = vault, pending, chunk)
      when is_binary(pending) and is_binary(chunk) do
    split_restore(pending <> chunk, vault)
  end

  defp split_restore(binary, %__MODULE__{restore: []}), do: {binary, ""}

  defp split_restore(binary, vault) do
    case earliest_restore(binary, vault.restore) do
      nil ->
        size = byte_size(binary)

        hold =
          hold_prefix_suffix(
            binary,
            Enum.map(vault.restore, fn {placeholder, _} -> placeholder end)
          )

        emit_len = max(size - hold, 0)
        raw = binary_part(binary, 0, emit_len)
        rest = binary_part(binary, emit_len, size - emit_len)
        {raw, rest}

      {pos, len, secret} ->
        prefix = binary_part(binary, 0, pos)
        rest = binary_part(binary, pos + len, byte_size(binary) - pos - len)
        {out, held} = split_restore(rest, vault)
        {IO.iodata_to_binary([prefix, secret, out]), held}
    end
  end

  defp hold_prefix_suffix(binary, prefixes) do
    size = byte_size(binary)

    Enum.reduce(prefixes, 0, fn prefix, best ->
      max = min(byte_size(prefix) - 1, size)

      if max < 1 do
        best
      else
        Enum.reduce(Enum.to_list(max..1), best, fn len, acc ->
          if len <= acc do
            acc
          else
            if binary_part(binary, size - len, len) == binary_part(prefix, 0, len),
              do: len,
              else: acc
          end
        end)
      end
    end)
  end

  # Single left-to-right pass, preferring the longest secret at the earliest
  # match, so emitted placeholders are never rescanned.
  defp replace_secrets(binary, []), do: binary

  defp replace_secrets(binary, pairs) do
    case earliest(binary, pairs) do
      nil ->
        binary

      {pos, len, placeholder} ->
        prefix = binary_part(binary, 0, pos)
        rest = binary_part(binary, pos + len, byte_size(binary) - pos - len)
        IO.iodata_to_binary([prefix, placeholder, replace_secrets(rest, pairs)])
    end
  end

  defp earliest_restore(_binary, []), do: nil

  defp earliest_restore(binary, [{placeholder, secret} | rest]) do
    case :binary.match(binary, placeholder) do
      {pos, len} ->
        best = {pos, len, secret}
        choose(best, earliest_restore(binary, rest))

      :nomatch ->
        earliest_restore(binary, rest)
    end
  end

  defp earliest(_binary, []), do: nil

  defp earliest(binary, [{secret, placeholder} | rest]) do
    case :binary.match(binary, secret) do
      {pos, len} ->
        best = {pos, len, placeholder}
        choose(best, earliest(binary, rest))

      :nomatch ->
        earliest(binary, rest)
    end
  end

  defp choose(best, nil), do: best

  defp choose({pos1, len1, _} = first, {pos2, len2, _} = second) do
    cond do
      pos1 < pos2 -> first
      pos2 < pos1 -> second
      len1 >= len2 -> first
      true -> second
    end
  end
end
