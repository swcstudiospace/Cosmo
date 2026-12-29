defmodule CosmoHost.Spacetime.Canonical do
  @moduledoc """
  Canonical serialisation and hashes (Spacetime Kernel SPEC §4) —
  the Spacetime twin's namespace for the one shared implementation
  (invariant I10: canonical serialisation is *shared*; the §4.2 test
  vector must pass in both implementations).

  The encoder itself lives in `CosmoHost.Cognitiveos.Canonical`,
  which adopted this SPEC's §4.1 wholesale; this module delegates to
  it rather than carrying a second copy that could drift, and adds
  the §4 hash helpers in their Spacetime names: `cut_hash/1`,
  `params_hash/1`, and `assembly_id/1` — the hash of the field
  excluding `assembly_id` and excluding `status` (§2.2: status is a
  derived view; including it would make a field's identity change
  when it is collapsed, contradicting I3 and I6).
  """

  alias CosmoHost.Cognitiveos.Canonical

  defdelegate encode(value), to: Canonical
  defdelegate escape(value), to: Canonical
  defdelegate hash(value), to: Canonical
  defdelegate hash_raw(bytes), to: Canonical
  defdelegate sha256_hex(bytes), to: Canonical

  @doc "The hash of a cut alone: the canonical serialisation of the `[NodeId, Seq]` pairs (§4.1)."
  @spec cut_hash(list()) :: String.t()
  def cut_hash(cut), do: Canonical.hash(cut)

  @doc "The hash of an AssemblyParams (§5.2): every parameter pinned, every parameter hashed."
  @spec params_hash(map()) :: String.t()
  def params_hash(params), do: Canonical.hash(params)

  @doc "A field's identity: the hash of its canonical serialisation excluding `assembly_id` and `status` (§4.1)."
  @spec assembly_id(map()) :: String.t()
  def assembly_id(field) when is_map(field) do
    field
    |> Map.drop(["assembly_id", "status"])
    |> Canonical.hash()
  end
end
