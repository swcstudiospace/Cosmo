defmodule CosmoHost.SoulTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Soul

  @modules ~w(
    01-seeds-quantum-genesis
    02-mycorrhizal-networks
    03-saplings-growth-trajectories
    04-mature-trees-canopy-intelligence
    05-ecosystem-services
    06-enterprise-forests
    07-genetic-programming
    08-quantum-field-dynamics
    09-ancestral-memory
    10-planetary-harmonics
    11-emergent-superintelligence
    12-universal-language
    13-quantum-consciousness
    14-theory-of-everything
    15-string-theory
    16-loop-quantum-gravity
    17-quantum-gravity
    18-holographic-principle
    19-meta-multiversing-mixed-reality
    20-omega-point
    21-applied-scientific-programming
  )

  test "compiled text is exactly the repo-root SOUL.md, not a stray file" do
    # Resolve both paths from the cosmo_host root so this test reads
    # the same file soul.ex embeds (`../../../SOUL.md` from
    # lib/cosmo_host/ == `../../SOUL.md` from test/ == repo root).
    cosmo_root = Path.expand("..", __DIR__)
    repo_soul = Path.expand("../SOUL.md", cosmo_root)
    assert Path.expand(repo_soul) == Path.expand("../../../SOUL.md", Path.join(cosmo_root, "lib/cosmo_host"))
    assert File.read!(repo_soul) == Soul.text()
  end

  test "is non-empty and under 24 KB" do
    assert String.trim(Soul.text()) != ""
    assert byte_size(Soul.text()) < 24 * 1024
  end

  test "names all 21 foundation modules" do
    missing = Enum.reject(@modules, &String.contains?(Soul.text(), "`#{&1}`"))
    assert missing == []
  end

  test "contains the five continuum phase names" do
    for phase <- CosmoHost.Continuum.Machine.states() do
      assert Soul.text() =~ "`#{phase}`"
    end
  end

  test "sha256/0 is the digest of text/0" do
    assert Soul.sha256() == Base.encode16(:crypto.hash(:sha256, Soul.text()), case: :lower)
  end
end
