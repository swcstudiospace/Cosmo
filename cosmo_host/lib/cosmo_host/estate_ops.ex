defmodule CosmoHost.EstateOps do
  @moduledoc """
  `infra_tailscale_status` and `infra_vps_units`: read-only looks at the
  tailnet and at systemd units on this machine.

      config :cosmo_host, :estate_ops,
        units: ["cosmo-host.service"],
        forwarders: %{"laptop" => [22]}
  """

  @default_units ["cosmo-host.service", "cosmo-host-health.timer", "ssh.service"]
  @unit ~r/\A[A-Za-z0-9@][A-Za-z0-9@_.:\-]{0,200}\z/
  @max_units 50

  @doc "This node, its peers, and a TCP probe of each configured forwarder."
  @spec tailscale_status(map()) :: {:ok, map()} | {:error, String.t()}
  def tailscale_status(_args) do
    with {:ok, output} <- run(["tailscale", "status", "--json"], 10),
         {:ok, %{} = status} <- Jason.decode(output) do
      this = status["Self"] || %{}

      peers =
        for {_key, peer} <- status["Peer"] || %{}, into: %{} do
          {peer["HostName"],
           %{
             "online" => peer["Online"] == true,
             "ips" => peer["TailscaleIPs"],
             "tags" => peer["Tags"],
             "os" => peer["OS"]
           }}
        end

      {:ok,
       %{
         "self" => %{
           "hostname" => this["HostName"],
           "ips" => this["TailscaleIPs"],
           "tags" => this["Tags"]
         },
         "peers" => peers,
         "forwarders" => forwarders(peers)
       }}
    else
      {:error, %Jason.DecodeError{}} -> {:error, "tailscale status returned no JSON"}
      {:error, _} = error -> error
      _ -> {:error, "tailscale status returned no JSON"}
    end
  end

  @doc "ActiveState, SubState, start time and restart count of each unit."
  @spec vps_units(map()) :: {:ok, map()} | {:error, String.t()}
  def vps_units(args) do
    names = args["units"] || Keyword.get(config(), :units, @default_units)

    if valid?(names) do
      {:ok, %{"units" => Map.new(names, &{&1, unit(&1)})}}
    else
      {:error, "units must be a list of at most #{@max_units} unit names"}
    end
  end

  defp valid?(names),
    do:
      is_list(names) and names != [] and length(names) <= @max_units and
        Enum.all?(names, &(is_binary(&1) and &1 =~ @unit))

  defp unit(name) do
    properties = "--property=ActiveState,SubState,ExecMainStartTimestamp,NRestarts"

    case run(["systemctl", "show", properties, "--", name], 5) do
      {:ok, output} ->
        values =
          for line <- String.split(output, "\n", trim: true),
              [key, value] <- [String.split(line, "=", parts: 2)],
              into: %{},
              do: {key, value}

        %{
          "active" => values["ActiveState"],
          "sub" => values["SubState"],
          "since" => values["ExecMainStartTimestamp"],
          "restarts" => values["NRestarts"]
        }

      {:error, reason} ->
        %{"error" => reason}
    end
  end

  defp forwarders(peers) do
    for {name, ports} <- Keyword.get(config(), :forwarders, %{}), into: %{} do
      peer = peers[name]
      online = peer != nil and peer["online"]
      probes = if online, do: Map.new(ports, &{to_string(&1), open?(name, &1)}), else: %{}
      {name, %{"present" => peer != nil, "online" => online, "ports" => probes}}
    end
  end

  defp open?(host, port) do
    case :gen_tcp.connect(String.to_charlist(host), port, [], 3_000) do
      {:ok, socket} -> :gen_tcp.close(socket) == :ok
      {:error, _} -> false
    end
  end

  defp run(argv, seconds) do
    runner = Keyword.get(config(), :run, &command/2)
    runner.(argv, seconds)
  end

  # `timeout` bounds the child: System.cmd has no limit of its own.
  defp command([name | _] = argv, seconds) do
    case System.cmd("timeout", [Integer.to_string(seconds) | argv], stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {output, code} -> {:error, "#{name} failed (#{code}): #{String.slice(output, -200, 200)}"}
    end
  rescue
    ErlangError -> {:error, "#{name} cannot be run on this host"}
  end

  defp config, do: Application.get_env(:cosmo_host, :estate_ops, [])
end
