defmodule OmegaHost.Cognitiveos.Canonical do
  @moduledoc """
  Canonical serialisation (CognitiveOS SPEC §8.2 (adopting Spacetime Kernel SPEC 1.0.0 §4.1 wholesale)) and the
  hashes built on it (§4: `cut_hash`, `params_hash`, `assembly_id`).

  Canonical form is UTF-8 JSON with:

    * object keys sorted lexicographically (by Unicode code point —
      Elixir's binary term ordering on UTF-8 strings is code-point
      order for valid UTF-8);
    * no whitespace anywhere; `,` and `:` separators only;
    * arrays in their normative order (the caller supplies them
      ordered: components in §5.3 order, a cut sorted by `NodeId`);
    * numbers as unsigned decimal integers (every serialised number
      in the SPEC is a `u64`);
    * `null` for absent optional values — no field omission;
    * strings escaped only as `"` → `\\"`, `\\` → `\\\\`, and control
      characters below U+0020 → `\\u00xx` (lowercase hex); every other
      character is raw UTF-8.

  `Hash` of a value is `"sha256:" ++ lowercase-hex(sha256(canonical
  bytes))`. This module is the Elixir twin of the CognitiveOS Rattle kernel
  `canonical.rt`; the §4.2 test vector is the shared proof (I10).
  """

  @doc "Canonical serialisation of a value (maps with string keys, lists, strings, non-negative integers, booleans, nil)."
  def encode(nil), do: "null"
  def encode(true), do: "true"
  def encode(false), do: "false"
  def encode(value) when is_integer(value) and value >= 0, do: Integer.to_string(value)
  def encode(value) when is_binary(value), do: "\"" <> escape(value) <> "\""

  def encode(value) when is_list(value) do
    "[" <> Enum.map_join(value, ",", &encode/1) <> "]"
  end

  def encode(value) when is_map(value) do
    keys = value |> Map.keys() |> Enum.sort()

    Enum.each(keys, fn
      key when is_binary(key) ->
        :ok

      other_keys ->
        raise ArgumentError, "non-canonical map key (object keys must be strings): #{inspect(other_keys)}"
    end)

    body =
      Enum.map_join(keys, ",", fn key ->
        encode(key) <> ":" <> encode(Map.fetch!(value, key))
      end)

    "{" <> body <> "}"
  end

  def encode(other),
    do: raise(ArgumentError, "non-canonical value: #{inspect(other)}")

  @doc "SPEC §4.1 string escaping — only quote, backslash, and control characters below U+0020 are escaped."
  def escape(value) do
    value
    |> String.codepoints()
    |> Enum.map_join("", fn
      "\"" -> "\\\""
      "\\" -> "\\\\"
      cp when byte_size(cp) == 1 and cp < " " -> "\\u00" <> hex2(:binary.first(cp))
      cp -> cp
    end)
  end

  defp hex2(byte) do
    byte |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(2, "0")
  end

  @doc "`Hash` of a value: sha256 of its canonical bytes, `sha256:`-prefixed lowercase hex."
  def hash(value), do: "sha256:" <> sha256_hex(encode(value))

  @doc "sha256 of raw bytes (e.g. an artefact id), `sha256:`-prefixed — the §4.2 fixture's artefact hashes are this over the id string."
  def hash_raw(bytes) when is_binary(bytes), do: "sha256:" <> sha256_hex(bytes)

  @doc "Lowercase hex sha256 of raw bytes, without the `sha256:` prefix."
  def sha256_hex(bytes) do
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end
end
