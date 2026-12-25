defmodule CosmoHost.Agent.FrameTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Frame

  test "oversized fallback scrubs only top-level prose, preserving call args" do
    body = %{
      "stop" => "tool_use",
      "text" => String.duplicate("\"", 600_000),
      "calls" => [
        %{
          "id" => "c1",
          "name" => "echo",
          "args" => %{"text" => "keep-text", "content" => "keep-content"}
        }
      ]
    }

    assert {:ok, payload} = Frame.encode(0, "model.done", "s/1", body)
    assert {:ok, decoded} = Jason.decode(payload)
    assert decoded["body"]["text"] == "."

    assert [%{"args" => %{"text" => "keep-text", "content" => "keep-content"}}] =
             decoded["body"]["calls"]
  end

  test "cap_args bounds huge arg values and preserves small ones" do
    capped =
      Frame.cap_args(%{
        "text" => String.duplicate("x", 300_000),
        "n" => 3,
        "nested" => %{"content" => "ok"}
      })

    assert byte_size(Jason.encode!(capped)) <= 65_536
    assert capped["n"] == 3
    assert capped["nested"] == %{"content" => "ok"}
    assert byte_size(capped["text"]) <= 65_536
  end

  test "cap_args marks only args that lost something" do
    assert Frame.cap_args(%{"a" => "b"}) == %{"a" => "b"}
    assert %{"_truncated" => true} = Frame.cap_args(%{"content" => String.duplicate("x", 70_000)})
  end
end
