defmodule CosmoHost.Agent.DistroTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{Distro, DistroVerifier}

  @hostname "e346432021b04179518d9614f3560ccd71354a4ee101ddcb893d6959a9d6301c"
  @empty "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  @abc "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  @chunk_digest "587a9434588a469562237f31d11277ef601251e447334b31bfa5396e2269587e"
  @image_digest "494a0d527b36654a3f7b3d8e7621990883d602e7b75a9b1c4e87452cc9ceba47"

  defp entries do
    [
      %{"path" => "etc/hostname", "bytes" => 5, "sha256" => @hostname},
      %{"path" => "usr/bin/cosmo", "bytes" => 8, "sha256" => @empty}
    ]
  end

  defp definition, do: %{"name" => "cosmo-guest", "entries" => entries()}
  defp measured, do: %{"entries" => entries()}

  defp policy do
    %{
      "targets" => [
        %{"name" => "guests", "images" => [@hostname], "principals" => ["cosmo"]},
        %{"name" => "appliance", "images" => [@abc], "principals" => ["ove"]}
      ]
    }
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)

    if value == :delete,
      do: Application.delete_env(:cosmo_host, key),
      else: Application.put_env(:cosmo_host, key, value)
  end

  # The BW2 gate: a judged request round-trips through the host's supervisor
  # in :record mode against the twin binary — the verdicts come back and are
  # recorded, not enforced.
  test "a chunk and a gate round-trip in record mode, recorded not enforced" do
    put_env(:agent_distro_verify, :record)
    assert DistroVerifier.mode() == :record

    assert %{verdict: :verified, reason: "ok", sha256: @chunk_digest} =
             verdict = Distro.chunk(definition(), measured())

    assert :ok = Distro.settle(verdict, "image chunk")

    assert %{verdict: :failed, reason: "unverified"} =
             refused =
             Distro.gate(
               policy(),
               "guests",
               @hostname,
               %{verdict: :failed, reason: "chunk_digest", sha256: @hostname},
               "cosmo"
             )

    # Recorded, not enforced: the failed verdict settles as :ok in :record.
    assert :ok = Distro.settle(refused, "deploy gate")
  end

  test "a chunk verifies and its seal gives the image digest" do
    assert %{verdict: :verified, sha256: @chunk_digest} = Distro.chunk(definition(), measured())

    assert %{verdict: :verified, sha256: @image_digest} =
             Distro.seal([@chunk_digest, @abc], [@chunk_digest, @abc])

    assert %{verdict: :failed, reason: "chunk_digest"} =
             Distro.seal([@chunk_digest, @abc], [@chunk_digest, @hostname])

    assert %{verdict: :failed, reason: "count"} =
             Distro.seal([@chunk_digest, @abc], [@chunk_digest])
  end

  test "a chunk fails with the first check" do
    reordered = %{"entries" => Enum.reverse(entries())}
    assert %{verdict: :failed, reason: "order"} = Distro.chunk(definition(), reordered)

    short = %{"entries" => Enum.take(entries(), 1)}
    assert %{verdict: :failed, reason: "missing"} = Distro.chunk(definition(), short)

    duplicate = %{"name" => "cosmo-guest", "entries" => [hd(entries()), hd(entries())]}
    assert %{verdict: :failed, reason: "descriptor"} = Distro.chunk(duplicate, measured())
  end

  test "the gate allows only a verified image, on its target, by its principal" do
    seal_verdict = %{verdict: :verified, reason: "ok", sha256: @hostname}

    # A bare verdict string is not judged: it carries no digest binding,
    # so the gate refuses it locally instead of forwarding it to the port.
    assert %{verdict: :failed, reason: "unverified", sha256: @hostname} =
             Distro.gate(policy(), "guests", @hostname, "verified", "cosmo")

    assert %{verdict: :failed, reason: "unverified"} =
             Distro.gate(policy(), "guests", @hostname, "failed", "cosmo")

    # The bound SEAL verdict map is judged by the gate.
    assert %{verdict: :allowed, reason: "ok", sha256: @hostname} =
             Distro.gate(policy(), "guests", @hostname, seal_verdict, "cosmo")

    assert %{verdict: :failed, reason: "target"} =
             Distro.gate(policy(), "nowhere", @hostname, seal_verdict, "cosmo")

    assert %{verdict: :failed, reason: "image"} =
             Distro.gate(
               policy(),
               "guests",
               @abc,
               %{verdict: :verified, reason: "ok", sha256: @abc},
               "cosmo"
             )

    assert %{verdict: :failed, reason: "principal"} =
             Distro.gate(policy(), "guests", @hostname, seal_verdict, "mallory")
  end

  test "in enforce mode a failed verdict does not settle" do
    put_env(:agent_distro_verify, :delete)
    assert DistroVerifier.mode() == :enforce

    refused = Distro.gate(policy(), "guests", @hostname, "failed", "cosmo")
    assert %{verdict: :failed, reason: "unverified"} = refused
    assert {:error, ^refused} = Distro.settle(refused, "deploy gate")

    allowed =
      Distro.gate(
        policy(),
        "guests",
        @hostname,
        %{verdict: :verified, reason: "ok", sha256: @hostname},
        "cosmo"
      )

    assert %{verdict: :allowed} = allowed
    assert :ok = Distro.settle(allowed, "deploy gate")
  end

  test "a binary that cannot be started fails closed and keeps the verifier up" do
    pid = Process.whereis(DistroVerifier)

    for path <- ["", "/nonexistent/cosmo_distro_port"] do
      put_env(:agent_distro_binary, path)

      assert %{verdict: :failed, reason: "distro_verifier_unavailable"} =
               Distro.chunk(definition(), measured())
    end

    put_env(:agent_distro_binary, :delete)
    assert Process.whereis(DistroVerifier) == pid
    assert %{verdict: :verified} = Distro.chunk(definition(), measured())
  end

  test "a verdict map is bound to the image it judged" do
    # A SEAL verdict for a different digest does not gate this image.
    assert %{verdict: :failed, reason: "verdict_mismatch", sha256: @hostname} =
             Distro.gate(
               policy(),
               "guests",
               @hostname,
               %{verdict: :verified, reason: "ok", sha256: @image_digest},
               "cosmo"
             )

    # A verdict map with no digest at all is likewise not bound.
    assert %{verdict: :failed, reason: "verdict_mismatch"} =
             Distro.gate(policy(), "guests", @hostname, %{verdict: :verified}, "cosmo")

    # The matching SEAL verdict is judged by the gate.
    assert %{verdict: :allowed, reason: "ok", sha256: @hostname} =
             Distro.gate(
               policy(),
               "guests",
               @hostname,
               %{verdict: :verified, reason: "ok", sha256: @hostname},
               "cosmo"
             )

    # A verdict word the judges do not speak is refused, not forwarded.
    assert %{verdict: :failed, reason: "unverified"} =
             Distro.gate(
               policy(),
               "guests",
               @hostname,
               %{verdict: :bogus, sha256: @hostname},
               "cosmo"
             )
  end

  test "a contentless image never verifies" do
    empty_definition = %{"name" => "cosmo-guest", "entries" => []}
    empty_measured = %{"entries" => []}

    assert %{verdict: :failed, reason: "descriptor"} =
             Distro.chunk(empty_definition, empty_measured)

    assert %{verdict: :failed, reason: "descriptor"} = Distro.seal([], [])
  end

  test "an unencodable manifest fails closed instead of raising" do
    assert %{verdict: :failed, reason: "distro_verifier_unavailable", sha256: nil} =
             Distro.chunk(%{"name" => {:not, :encodable}, "entries" => []}, measured())
  end

  test "settle fails closed on malformed verdicts in enforce mode only" do
    put_env(:agent_distro_verify, :delete)
    assert DistroVerifier.mode() == :enforce

    # A failed verdict without a reason is still a failure.
    no_reason = %{verdict: :failed, sha256: nil}
    assert {:error, ^no_reason} = Distro.settle(no_reason, "deploy gate")

    # A string-verdict map, the shape decoded JSON produces, is handled.
    string_failed = %{verdict: "failed"}
    assert {:error, ^string_failed} = Distro.settle(string_failed, "deploy gate")

    assert :ok = Distro.settle(%{verdict: "verified"}, "image chunk")
    assert :ok = Distro.settle(%{"verdict" => "allowed"}, "deploy gate")

    # Garbage verdict terms never raise; under :enforce they are errors.
    assert {:error, :nonsense} = Distro.settle(:nonsense, "deploy gate")
    assert {:error, 42} = Distro.settle(42, "deploy gate")

    # The gate itself refuses a garbage verdict term instead of raising.
    assert %{verdict: :failed, reason: "unverified"} =
             Distro.gate(policy(), "guests", @hostname, 42, "cosmo")

    assert %{verdict: :failed, reason: "unverified"} =
             Distro.gate(
               policy(),
               "guests",
               @hostname,
               %{verdict: 42, sha256: @hostname},
               "cosmo"
             )

    # Under :record the same malformed verdicts are logged, never blocking.
    put_env(:agent_distro_verify, :record)
    assert :ok = Distro.settle(no_reason, "deploy gate")
    assert :ok = Distro.settle(:nonsense, "deploy gate")
  end

  test "the record of a verdict is the journal shape" do
    assert %{"verdict" => "verified", "reason" => "ok", "sha256" => @chunk_digest} =
             DistroVerifier.record(Distro.chunk(definition(), measured()))
  end

  test "the record of a partial verdict is still the journal shape" do
    # A hand-built verdict missing its reason and digest records instead
    # of raising; a digest that is not a string is not kept.
    assert %{"verdict" => "verified", "reason" => "unknown", "sha256" => nil} =
             DistroVerifier.record(%{verdict: :verified})

    assert %{"verdict" => "failed", "reason" => "ok", "sha256" => nil} =
             DistroVerifier.record(%{verdict: :failed, reason: "ok", sha256: 42})
  end
end
