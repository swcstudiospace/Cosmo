defmodule CosmoHost.Agent.Distro do
  @moduledoc """
  The caller surface for the distro judgements (`CosmoHost.Agent.DistroVerifier`):
  the host functions the image pipeline and the guest rollout (BW3/BW4)
  consume, so the port is never left without a production caller.

  Each judgement returns the verifier's verdict. `settle/2` applies the
  `:agent_distro_verify` mode to a verdict, in the idiom of the write
  verifier's judge: under `:enforce` a failed verdict is an error, under
  `:record` it is logged and the call proceeds, under `:off` no judgement
  is made at all.
  """

  alias CosmoHost.Agent.DistroVerifier

  require Logger

  @type verdict :: DistroVerifier.verdict()

  @allowed [:verified, :allowed]

  @doc "Judge one paired chunk of a definition manifest against its measured chunk."
  @spec chunk(map(), map()) :: verdict()
  def chunk(definition, measured), do: DistroVerifier.image_chunk(definition, measured)

  @doc "Judge the measured chunk-digest list against the definition list, sealing the image."
  @spec seal([String.t()], [String.t()]) :: verdict()
  def seal(definition, measured), do: DistroVerifier.image_seal(definition, measured)

  @doc """
  Judge a deployment request against the policy. `image` is the image
  digest being deployed.

  Callers must pass the SEAL verdict map (from `seal/2`) as
  `image_verdict`: the map's `sha256` must equal `image`, so the verdict
  is bound to the image it judged. A verdict map whose `sha256` is
  missing or differs from `image` is refused locally, without calling
  the port, as a failed verdict with reason `"verdict_mismatch"`.

  Only the bound verdict map is judged. Any other `image_verdict` — a
  bare verdict string (`"verified"`, `"failed"`, ...) or any non-map
  term — is refused locally as `unverified`, without calling the port:
  a bare string carries no digest binding, so this gate does not
  forward it. (Judging presented verdict strings is the port-level
  idiom, and lives at `DistroVerifier.deploy_gate/5` for port-level
  tests.) The gate is monotone: anything but a bound `verified` is
  refused as `unverified`.
  """
  @spec gate(map(), String.t(), String.t(), verdict(), String.t()) :: verdict()
  def gate(policy, target, image, image_verdict, principal)

  def gate(policy, target, image, %{} = image_verdict, principal) do
    if verdict_sha256(image_verdict) == image do
      case verdict_string(image_verdict) do
        nil -> %{verdict: :failed, reason: "unverified", sha256: image}
        verdict -> DistroVerifier.deploy_gate(policy, target, image, verdict, principal)
      end
    else
      %{verdict: :failed, reason: "verdict_mismatch", sha256: image}
    end
  end

  def gate(_policy, _target, image, _image_verdict, _principal) do
    %{verdict: :failed, reason: "unverified", sha256: image}
  end

  @doc """
  Apply the `:agent_distro_verify` mode to a verdict: `:ok` when the judged
  work may proceed, `{:error, verdict}` when it may not.

  A verdict is allowed only when it normalises to `:verified` or
  `:allowed`; the verdict value may be an atom or a string, under an
  atom or a string key. Every other verdict — failed, malformed, or not
  a verdict map at all — fails closed under `:enforce`. Under `:record`
  it is logged and the call proceeds (record never blocks); under
  `:off` there is nothing to settle.
  """
  @spec settle(term(), String.t()) :: :ok | {:error, term()}
  def settle(verdict, what \\ "distro") do
    if allowed?(verdict) do
      :ok
    else
      case DistroVerifier.mode() do
        :enforce ->
          {:error, verdict}

        :record ->
          Logger.warning("distro verification failed (#{reason_string(verdict)}): #{what}")
          :ok

        :off ->
          :ok
      end
    end
  end

  defp allowed?(verdict), do: normalised_verdict(verdict) in @allowed

  defp normalised_verdict(%{} = verdict) do
    case verdict_value(verdict) do
      verdict when verdict in [:verified, "verified"] -> :verified
      verdict when verdict in [:allowed, "allowed"] -> :allowed
      _ -> nil
    end
  end

  defp normalised_verdict(_verdict), do: nil

  defp reason_string(%{} = verdict) do
    case fetch_field(verdict, :reason, "reason") do
      reason when is_binary(reason) -> reason
      _ -> "unknown"
    end
  end

  defp reason_string(_verdict), do: "unknown"

  defp verdict_sha256(%{} = verdict), do: fetch_field(verdict, :sha256, "sha256")

  defp verdict_value(%{} = verdict), do: fetch_field(verdict, :verdict, "verdict")

  # A field under its atom key when that key is present — even when its
  # value is `false` or `nil` — else under its string key, else `nil`.
  # (A `||` chain would let a present `false` fall through to the other
  # key and name a value the map does not put first.)
  defp fetch_field(map, atom_key, string_key) do
    cond do
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  # The verdict word of a verdict map: one of the words the judges speak
  # (`verified` from the image judge, `allowed` from the deploy gate,
  # `failed` from either), as an atom or as a string — the same words
  # `settle/2` recognises. Any other value has no verdict word: `nil`,
  # which the gate refuses as unverified rather than forwarding a word
  # the kernel does not speak.
  defp verdict_string(%{} = verdict) do
    case verdict_value(verdict) do
      verdict when verdict in [:verified, "verified"] -> "verified"
      verdict when verdict in [:allowed, "allowed"] -> "allowed"
      verdict when verdict in [:failed, "failed"] -> "failed"
      _ -> nil
    end
  end
end
