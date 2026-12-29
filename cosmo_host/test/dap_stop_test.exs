defmodule CosmoHost.DapStopTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  setup do
    adapters = Application.get_env(:cosmo_host, :dap_adapters)
    workspace = Application.get_env(:cosmo_host, :agent_workspace)
    dir = Path.join(System.tmp_dir!(), "dap-stop-#{System.unique_integer([:positive])}")
    root = Path.join(dir, "workspace")
    File.mkdir_p!(root)
    File.write!(Path.join(root, "main.src"), "one\ntwo\n")

    on_exit(fn ->
      File.rm_rf!(dir)
      restore(:dap_adapters, adapters)
      restore(:agent_workspace, workspace)
    end)

    Application.put_env(:cosmo_host, :agent_workspace, root)
    %{dir: dir, root: root}
  end

  defp restore(key, nil), do: Application.delete_env(:cosmo_host, key)
  defp restore(key, value), do: Application.put_env(:cosmo_host, key, value)

  # A shell stand-in for a debug adapter: it replies with fixed frames, in order,
  # whatever it is sent.
  defp adapter(dir, messages) do
    frames =
      Enum.map_join(messages, fn message ->
        body = Jason.encode!(message)
        "Content-Length: #{byte_size(body)}\r\n\r\n" <> body
      end)

    reply = Path.join(dir, "frames")
    path = Path.join(dir, "adapter")
    File.write!(reply, frames)
    File.write!(path, "#!/bin/sh\ncat #{reply}\nexec cat > /dev/null\n")
    File.chmod!(path, 0o755)
    Application.put_env(:cosmo_host, :dap_adapters, %{"fixture" => [path]})
  end

  defp response(seq, command, body),
    do: %{
      "type" => "response",
      "request_seq" => seq,
      "success" => true,
      "command" => command,
      "body" => body
    }

  defp event(name, body), do: %{"type" => "event", "event" => name, "body" => body}

  defp call(args) do
    base = %{"adapter" => "fixture", "program" => "main.src", "line" => 2, "approved" => true}
    KeptTools.run("dap_stop", Map.merge(base, args))
  end

  defp refused(args) do
    assert {:error, %{"error" => error}} = call(args)
    error
  end

  test "reports the stack at the breakpoint", %{dir: dir, root: root} do
    frame = %{
      "name" => "main",
      "line" => 2,
      "column" => 1,
      "source" => %{"path" => Path.join(root, "main.src")}
    }

    adapter(dir, [
      response(1, "initialize", %{}),
      event("initialized", %{}),
      response(3, "setBreakpoints", %{}),
      event("stopped", %{"reason" => "breakpoint", "threadId" => 7}),
      response(5, "stackTrace", %{"stackFrames" => [frame]})
    ])

    assert {:ok, %{"result" => result}} = call(%{})
    assert result["reason"] == "breakpoint"
    assert result["thread_id"] == 7

    assert result["frames"] == [
             %{
               "name" => "main",
               "line" => 2,
               "column" => 1,
               "path" => Path.join(root, "main.src")
             }
           ]
  end

  test "a program that ends first, a refusal and silence are errors", %{dir: dir} do
    adapter(dir, [
      response(1, "initialize", %{}),
      event("initialized", %{}),
      response(3, "setBreakpoints", %{}),
      event("terminated", %{})
    ])

    assert refused(%{}) == "the program ended without reaching the breakpoint"

    adapter(dir, [
      %{
        "type" => "response",
        "request_seq" => 1,
        "success" => false,
        "command" => "initialize",
        "message" => "no"
      }
    ])

    assert refused(%{}) == "the adapter refused initialize: no"

    adapter(dir, [])
    assert refused(%{"timeout_ms" => 500}) == "the breakpoint was not reached in time"
  end

  test "only workspace files and configured adapters are used", %{dir: dir, root: root} do
    adapter(dir, [])
    File.write!(Path.join(dir, "outside"), "x")
    File.ln_s!(Path.join(dir, "outside"), Path.join(root, "link"))

    for program <- ["../outside", Path.join(dir, "outside"), "link", "missing"] do
      assert is_binary(refused(%{"program" => program}))
    end

    assert refused(%{"adapter" => "/bin/sh"}) == "unknown adapter; configured: fixture"
    assert "approval_required: " <> _ = refused(%{"approved" => false})

    Application.delete_env(:cosmo_host, :dap_adapters)
    assert "dap_stop_not_configured" <> _ = refused(%{})
  end
end
