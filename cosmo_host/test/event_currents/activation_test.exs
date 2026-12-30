defmodule CosmoHost.EventCurrents.ActivationTest do
  @moduledoc """
  L-15 activation, plane-disabled leg: the worker's enablement
  flag, its held (never crashing) behaviour while the ledger is
  disabled, and its supervised presence in the continuum tree.
  The live-plane leg (tables created, stream defined, subscription
  activated against a real Databend) is proven by the programme's
  booted-host proof, not by the suite — the suite must stay
  hermetic. async: false because it flips global application env.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.EventCurrents.Activation

  test "enabled?/0 defaults to true (L-15 is the activation, not a sketch)" do
    prior = Application.get_env(:cosmo_host, Activation)
    Application.delete_env(:cosmo_host, Activation)
    on_exit(fn -> restore_env(prior) end)

    assert Activation.enabled?()
  end

  test "enabled?/0 honours an explicit false" do
    prior = Application.get_env(:cosmo_host, Activation)
    Application.put_env(:cosmo_host, Activation, enabled: false)
    on_exit(fn -> restore_env(prior) end)

    refute Activation.enabled?()
  end

  test "activate/0 holds — never raises — while the flag is off" do
    prior = Application.get_env(:cosmo_host, Activation)
    Application.put_env(:cosmo_host, Activation, enabled: false)
    on_exit(fn -> restore_env(prior) end)

    assert {:held, :activation_disabled} = Activation.activate()
  end

  test "activate/0 holds — never raises — while the ledger is disabled (the test plane)" do
    # config/test.exs disables the Ledger; the pass must hold, not crash.
    assert {:held, :ledger_disabled} = Activation.activate()
  end

  test "the worker runs supervised in the continuum tree and survives its held pass" do
    pid = Process.whereis(Activation)
    assert is_pid(pid)
    assert Process.alive?(pid)
  end

  defp restore_env(nil), do: Application.delete_env(:cosmo_host, Activation)
  defp restore_env(prior), do: Application.put_env(:cosmo_host, Activation, prior)
end
