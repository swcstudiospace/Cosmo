defmodule CosmoHost.DispatchWaitTest do
  use ExUnit.Case, async: true

  alias CosmoHost.DispatchWait

  test "classify: the bridge's dispatch states map to the wait's phases" do
    assert DispatchWait.classify(%{"status" => "QUEUED", "claimed_by" => ""}) == :queued
    assert DispatchWait.classify(%{"status" => "QUEUED", "claimed_by" => "seat-1"}) == :claimed
    assert DispatchWait.classify(%{"status" => "in_progress", "claimed_by" => ""}) == :claimed

    assert DispatchWait.classify(%{"status" => "completed", "claimed_by" => "seat-1"}) ==
             :completed

    assert DispatchWait.classify(%{"status" => "failed"}) == :failed
    assert DispatchWait.classify(%{"status" => "cancelled"}) == :failed
    assert DispatchWait.classify(%{}) == :queued
  end
end
