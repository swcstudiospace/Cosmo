defmodule CosmoHost.TestNats do
  @moduledoc """
  Just enough of a JetStream server for one connection at a time. The owner
  receives `{:nats_socket, socket}` on connect and
  `{:nats_publish, subject, headers, body}` for each publish, which is acked.
  """

  import ExUnit.Callbacks

  @info ~s(INFO {"server_id":"test","version":"2.10.0","proto":1,"headers":true,"max_payload":1048576}\r\n)

  @doc "Start listening; returns the port."
  def start!(owner) do
    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :line,
        active: false,
        ip: {127, 0, 0, 1},
        buffer: 65_536
      ])

    {:ok, port} = :inet.port(listen)
    start_supervised!({Task, fn -> accept(listen, owner) end})
    port
  end

  defp accept(listen, owner) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        :ok = :gen_tcp.send(socket, @info)
        send(owner, {:nats_socket, socket})
        serve(socket, owner, nil)
        accept(listen, owner)

      {:error, _} ->
        :ok
    end
  end

  defp serve(socket, owner, sid) do
    with {:ok, line} <- :gen_tcp.recv(socket, 0) do
      case String.split(line) do
        ["PING"] ->
          :gen_tcp.send(socket, "PONG\r\n")
          serve(socket, owner, sid)

        ["SUB", _subject, new_sid] ->
          serve(socket, owner, sid || new_sid)

        ["HPUB", subject, reply, header_size, total] ->
          header_size = String.to_integer(header_size)
          payload = payload(socket, String.to_integer(total))
          <<headers::binary-size(^header_size), body::binary>> = payload
          publish(socket, owner, sid, subject, reply, headers, body)

        ["PUB", subject, reply, total] ->
          body = payload(socket, String.to_integer(total))
          publish(socket, owner, sid, subject, reply, "", body)

        _ ->
          serve(socket, owner, sid)
      end
    end
  end

  defp payload(socket, size) do
    :ok = :inet.setopts(socket, packet: :raw)
    {:ok, <<payload::binary-size(^size), "\r\n">>} = :gen_tcp.recv(socket, size + 2)
    :ok = :inet.setopts(socket, packet: :line)
    payload
  end

  defp publish(socket, owner, sid, subject, reply, headers, body) do
    send(owner, {:nats_publish, subject, headers, body})
    ack = ~s({"stream":"CONTINUUM_MACHINES","seq":1})
    :gen_tcp.send(socket, "MSG #{reply} #{sid} #{byte_size(ack)}\r\n#{ack}\r\n")
    serve(socket, owner, sid)
  end
end
