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

  The bare string form (`"verified"`, `"failed"`, ...) is the
  port-level idiom — the kernel gate judges presented data, as the
  tool-call verifier's GATE does — and exists for port-level tests.
  Production callers must not use it: it carries no digest binding.
  The gate is monotone: anything but `verified` is refused as
  `unverified`.
  """
  @spec gate(map(), String.t(), String.t(), String.t() | verdict(), String.t()) :: verdict()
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

  def gate(policy, target, image, image_verdict, principal) when is_binary(image_verdict) do
    DistroVerifier.deploy_gate(policy, target, image, image_verdict, principal)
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
    case Map.get(verdict, :reason) || Map.get(verdict, "reason") do
      reason when is_binary(reason) -> reason
      _ -> "unknown"
    end
  end

  defp reason_string(_verdict), do: "unknown"

  defp verdict_sha256(%{} = verdict),
    do: Map.get(verdict, :sha256) || Map.get(verdict, "sha256")

  defp verdict_value(%{} = verdict),
    do: Map.get(verdict, :verdict) || Map.get(verdict, "verdict")

  # The verdict word of a verdict map or a bare verdict string. Any other
  # shape has no verdict word: `nil`, which the gate refuses as unverified
  # rather than raising on a value it cannot name.
  defp verdict_string(%{} = verdict) do
    case verdict_value(verdict) do
      verdict when is_atom(verdict) -> Atom.to_string(verdict)
      verdict when is_binary(verdict) -> verdict
      _ -> nil
    end
  end

  defp verdict_string(verdict) when is_binary(verdict), do: verdict
  defp verdict_string(_verdict), do: nil
end
