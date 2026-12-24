defmodule CosmoHost.Connections.ContinuumActionsTest do
  @moduledoc """
  The continuum recording discipline (Wave 4), as pure decisions: a
  successful read LANDs its node on the receipt's evidence; a failed
  read HOLDs it with the reason; a landed node is terminal and is
  never driven again (its later probes are receipts only); a held
  node resumes to its origin before landing.
  """

  use ExUnit.Case, async: true

  alias CosmoHost.Connections.Continuum, as: ConnectionsContinuum

  @receipt "rcpt-w4-core-1"
  @ok {:ok, %{"tool" => "core_validate"}}
  @err {:error, "boom"}

  test "a fresh node activates, then lands on the receipt's evidence" do
    assert [%{"type" => "ACTIVATE"}, land] = ConnectionsContinuum.actions(nil, @ok, @receipt)
    assert land == %{"type" => "LAND", "evidenceRef" => "ledger://receipts/" <> @receipt}
  end

  test "a proposed node activates, then lands" do
    assert [%{"type" => "ACTIVATE"}, %{"type" => "LAND"}] =
             ConnectionsContinuum.actions("proposed", @ok, @receipt)
  end

  test "an active node lands directly" do
    assert [%{"type" => "LAND"}] = ConnectionsContinuum.actions("active", @ok, @receipt)
  end

  test "a held node resumes, then lands" do
    assert [%{"type" => "RESUME"}, %{"type" => "LAND"}] =
             ConnectionsContinuum.actions("held", @ok, @receipt)
  end

  test "a landed node is never driven again, either way" do
    assert [] = ConnectionsContinuum.actions("landed", @ok, @receipt)
    assert [] = ConnectionsContinuum.actions("landed", @err, @receipt)
  end

  test "a failed read on a fresh node activates, then holds with the reason" do
    assert [%{"type" => "ACTIVATE"}, hold] = ConnectionsContinuum.actions(nil, @err, @receipt)
    assert hold == %{"type" => "HOLD", "reason" => "boom"}
  end

  test "a failed read on an active node holds it" do
    assert [%{"type" => "HOLD", "reason" => "boom"}] =
             ConnectionsContinuum.actions("active", @err, @receipt)
  end

  test "a failed read on a held node drives nothing (it is already held)" do
    assert [] = ConnectionsContinuum.actions("held", @err, @receipt)
  end

  test "node ids live under the wave graph" do
    assert ConnectionsContinuum.node_id("core") == "omega-host-connections-w4/core"
    assert ConnectionsContinuum.graph() == "omega-host-connections-w4"
  end
end
