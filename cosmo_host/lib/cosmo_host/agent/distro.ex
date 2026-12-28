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

  @doc "Judge one paired chunk of a definition manifest against its measured chunk."
  @spec chunk(map(), map()) :: verdict()
  def chunk(definition, measured), do: DistroVerifier.image_chunk(definition, measured)

  @doc "Judge the measured chunk-digest list against the definition list, sealing the image."
  @spec seal([String.t()], [String.t()]) :: verdict()
  def seal(definition, measured), do: DistroVerifier.image_seal(definition, measured)

  @doc """
  Judge a deployment request against the policy. `image_verdict` is the
  image judge's verdict for the image digest: the string `"verified"`, or a
  verdict map from `chunk/2` or `seal/2`, whose verdict is taken. The gate
  is monotone: anything but `verified` is refused as `unverified`.
  """
  @spec gate(map(), String.t(), String.t(), String.t() | verdict(), String.t()) :: verdict()
  def gate(policy, target, image, image_verdict, principal) do
    DistroVerifier.deploy_gate(policy, target, image, verdict_string(image_verdict), principal)
  end

  @doc """
  Apply the `:agent_distro_verify` mode to a verdict: `:ok` when the judged
  work may proceed, `{:error, verdict}` when it may not. Under `:record` a
  failure is logged, not enforced; under `:off` there is nothing to settle.
  """
  @spec settle(verdict(), String.t()) :: :ok | {:error, verdict()}
  def settle(verdict, what \\ "distro")

  def settle(%{verdict: :failed, reason: reason} = verdict, what) do
    case DistroVerifier.mode() do
      :enforce ->
        {:error, verdict}

      :record ->
        Logger.warning("distro verification failed (#{reason}): #{what}")
        :ok

      :off ->
        :ok
    end
  end

  def settle(_verdict, _what), do: :ok

  defp verdict_string(%{verdict: verdict}), do: Atom.to_string(verdict)
  defp verdict_string(verdict) when is_binary(verdict), do: verdict
end
