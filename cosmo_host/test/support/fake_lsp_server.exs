# A fixture language server for the LSP broker tests.
#
# Speaks Content-Length-framed JSON-RPC over stdio, just well
# enough to exercise the broker honestly:
#
#   * On `initialize` it optionally plays the pyright trap first:
#     with FAKE_LSP_ASK_CONFIG=1 it sends a
#     `workspace/configuration` request and waits for the broker's
#     answer before it answers `initialize`. A broker that never
#     answers server→client requests hangs this fixture forever,
#     which is exactly the failure the broker exists to close.
#   * With FAKE_LSP_DELAY_INIT_MS set, it sleeps that long before
#     answering `initialize` (warmup-gating tests).
#   * With FAKE_LSP_FAIL_INIT=1 it answers `initialize` with an
#     error (handshake-refusal tests).
#   * With FAKE_LSP_OMIT_VERSION=1 its publishDiagnostics params
#     carry no version (version-attribution tests).
#   * On didOpen/didChange it publishes one severity-1 diagnostic
#     ("planted type error") at the first line containing
#     TYPE_ERROR, or an empty set when the marker is absent —
#     always with the version it was told.
#   * definition / references / hover / documentSymbol return
#     fixed, recognisable results.

defmodule FakeLsp do
  def run do
    loop(%{})
  end

  defp loop(state) do
    case read_message() do
      :eof -> :ok
      message -> loop(handle(message, state))
    end
  end

  defp handle(%{"method" => "initialize", "id" => id}, state) do
    state =
      if System.get_env("FAKE_LSP_ASK_CONFIG") == "1" do
        send_message(%{
          "jsonrpc" => "2.0",
          "id" => "srv-config-1",
          "method" => "workspace/configuration",
          "params" => %{"items" => [%{"scopeUri" => "file:///fixture", "section" => "fake"}]}
        })

        wait_for_response("srv-config-1")
        state
      else
        state
      end

    case System.get_env("FAKE_LSP_DELAY_INIT_MS") do
      nil -> :ok
      "" -> :ok
      ms -> Process.sleep(String.to_integer(ms))
    end

    if System.get_env("FAKE_LSP_FAIL_INIT") == "1" do
      send_message(%{
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => %{"code" => -32000, "message" => "fixture refuses the handshake"}
      })
    else
      send_message(%{
        "jsonrpc" => "2.0",
        "id" => id,
        "result" => %{"capabilities" => %{"textDocumentSync" => 1}}
      })
    end

    state
  end

  defp handle(%{"method" => "textDocument/didOpen", "params" => params}, state) do
    publish(params["textDocument"])
    state
  end

  defp handle(%{"method" => "textDocument/didChange", "params" => params}, state) do
    text =
      params["contentChanges"]
      |> List.last()
      |> Map.get("text")

    publish(%{
      "uri" => params["textDocument"]["uri"],
      "version" => params["textDocument"]["version"],
      "text" => text
    })

    state
  end

  defp handle(%{"method" => "textDocument/definition", "id" => id, "params" => params}, state) do
    send_message(%{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => [
        %{
          "uri" => params["textDocument"]["uri"],
          "range" => %{
            "start" => %{"line" => 0, "character" => 0},
            "end" => %{"line" => 0, "character" => 4}
          }
        }
      ]
    })

    state
  end

  defp handle(%{"method" => "textDocument/references", "id" => id, "params" => params}, state) do
    send_message(%{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => [
        %{
          "uri" => params["textDocument"]["uri"],
          "range" => %{
            "start" => %{"line" => 1, "character" => 2},
            "end" => %{"line" => 1, "character" => 6}
          }
        }
      ]
    })

    state
  end

  defp handle(%{"method" => "textDocument/hover", "id" => id}, state) do
    send_message(%{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => %{"contents" => %{"kind" => "plaintext", "value" => "fake hover"}}
    })

    state
  end

  defp handle(%{"method" => "textDocument/documentSymbol", "id" => id}, state) do
    range = %{
      "start" => %{"line" => 0, "character" => 0},
      "end" => %{"line" => 0, "character" => 11}
    }

    send_message(%{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => [
        %{"name" => "fake_symbol", "kind" => 6, "range" => range, "selectionRange" => range}
      ]
    })

    state
  end

  defp handle(%{"method" => "shutdown", "id" => id}, state) do
    send_message(%{"jsonrpc" => "2.0", "id" => id, "result" => nil})
    state
  end

  defp handle(%{"method" => "exit"}, _state), do: System.halt(0)
  defp handle(_other, state), do: state

  defp publish(%{"uri" => uri, "version" => version, "text" => text}) do
    diagnostics =
      text
      |> String.split("\n")
      |> Enum.with_index()
      |> Enum.filter(fn {line, _idx} -> String.contains?(line, "TYPE_ERROR") end)
      |> Enum.map(fn {_line, idx} ->
        %{
          "range" => %{
            "start" => %{"line" => idx, "character" => 0},
            "end" => %{"line" => idx, "character" => 10}
          },
          "severity" => 1,
          "message" => "planted type error",
          "source" => "fake-lsp"
        }
      end)

    # With FAKE_LSP_REPUBLISH_MS set, first publish an empty set
    # for the same version, wait, then publish the real set — the
    # rust-analyzer pattern (empty while indexing, findings for
    # the same version once analysis lands) that a diagnostics
    # read must settle through rather than answer early.
    case System.get_env("FAKE_LSP_REPUBLISH_MS") do
      nil ->
        :ok

      "" ->
        :ok

      ms ->
        send_diagnostics(uri, version, [])
        Process.sleep(String.to_integer(ms))
    end

    send_diagnostics(uri, version, diagnostics)
  end

  defp send_diagnostics(uri, version, diagnostics) do
    params =
      if System.get_env("FAKE_LSP_OMIT_VERSION") == "1" do
        %{"uri" => uri, "diagnostics" => diagnostics}
      else
        %{"uri" => uri, "version" => version, "diagnostics" => diagnostics}
      end

    send_message(%{
      "jsonrpc" => "2.0",
      "method" => "textDocument/publishDiagnostics",
      "params" => params
    })
  end

  # Read messages until the response to `id` arrives; any other
  # message is handled on the way (none are expected mid-handshake,
  # but dropping one silently would make the fixture lie).
  defp wait_for_response(id) do
    case read_message() do
      :eof ->
        :ok

      %{"id" => ^id} = message ->
        if Map.has_key?(message, "method"), do: handle(message, %{}), else: :ok

      message ->
        handle(message, %{})
        wait_for_response(id)
    end
  end

  # ---------------------------------------------------------------
  # Framing

  defp read_message do
    case read_headers("") do
      :eof ->
        :eof

      headers ->
        length =
          headers
          |> String.split("\r\n")
          |> Enum.find_value(fn line ->
            case String.split(line, ":", parts: 2) do
              ["Content-Length", value] -> String.trim(value) |> String.to_integer()
              _ -> nil
            end
          end)

        body = IO.binread(:stdio, length)
        Jason.decode!(body)
    end
  end

  defp read_headers(acc) do
    case IO.binread(:stdio, 1) do
      :eof ->
        :eof

      byte ->
        acc = acc <> byte

        if String.ends_with?(acc, "\r\n\r\n") do
          acc
        else
          read_headers(acc)
        end
    end
  end

  defp send_message(message) do
    body = Jason.encode!(message)
    IO.binwrite(:stdio, "Content-Length: #{byte_size(body)}\r\n\r\n" <> body)
  end
end

FakeLsp.run()
