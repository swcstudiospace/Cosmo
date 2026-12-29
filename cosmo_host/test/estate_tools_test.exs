defmodule CosmoHost.EstateToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  # Stands in for both vendors and records every request it is sent.
  defmodule Vendor do
    @behaviour Plug

    @impl true
    def init(options), do: options

    @impl true
    def call(conn, test) do
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = if raw == "", do: nil, else: Jason.decode!(raw)
      conn = Plug.Conn.fetch_query_params(conn)
      auth = Plug.Conn.get_req_header(conn, "authorization")
      send(test, {:vendor, conn.method, conn.request_path, conn.query_params, body, auth})
      {status, reply} = reply(conn.method, conn.request_path, body)
      Plug.Conn.send_resp(conn, status, Jason.encode!(reply))
    end

    defp reply("GET", "/v7/deployments", _),
      do: {200, %{deployments: [%{uid: "dpl_1", name: "site", state: "READY"}]}}

    defp reply("GET", "/v13/deployments/dpl_1", _),
      do: {200, %{id: "dpl_1", name: "site", projectId: "prj_9", readyState: "READY"}}

    defp reply("GET", "/v13/deployments/dpl_other", _),
      do: {200, %{id: "dpl_other", name: "other", projectId: "prj_2"}}

    defp reply("POST", "/v10/projects/prj_9/promote/dpl_1", _), do: {202, %{}}
    defp reply("POST", "/v1/projects/prj_9/rollback/dpl_1", _), do: {201, %{}}

    defp reply("POST", "/graphql", %{"query" => query, "variables" => variables}) do
      cond do
        query =~ "project(id:" ->
          {200, %{data: %{project: project()}}}

        query =~ "deploymentLogs" ->
          {200, %{data: %{deploymentLogs: [%{message: "up", severity: "info", timestamp: "t"}]}}}

        query =~ "variables(" ->
          {200, %{data: %{variables: %{"B_KEY" => "secret-value", "A" => "x"}}}}

        query =~ "serviceInstanceRedeploy" ->
          {200, %{data: %{serviceInstanceRedeploy: true}}}

        query =~ "deployment(id:" and variables["id"] == "d_old" ->
          {200, %{data: %{deployment: %{serviceId: "s1", projectId: "p1"}}}}

        true ->
          {200, %{errors: [%{message: "Deployment not found"}]}}
      end
    end

    defp reply(_, _, _), do: {403, %{error: %{message: "Not authorized"}}}

    defp project do
      instance = %{environmentId: "e1", latestDeployment: %{id: "d1", status: "SUCCESS"}}
      service = %{id: "s1", name: "web", serviceInstances: %{edges: [%{node: instance}]}}

      %{
        id: "p1",
        name: "api",
        environments: %{edges: [%{node: %{id: "e1", name: "production"}}]},
        services: %{edges: [%{node: service}]}
      }
    end
  end

  @keys [:vercel, :railway, :estate_ops, :web]

  setup do
    previous = Map.new(@keys, &{&1, Application.get_env(:cosmo_host, &1)})

    server =
      start_supervised!(
        {Bandit, plug: {Vendor, self()}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    base = "http://127.0.0.1:#{port}"

    Application.put_env(:cosmo_host, :vercel,
      token: "v-token",
      projects: ["site"],
      team_id: "team_1",
      base_url: base
    )

    Application.put_env(:cosmo_host, :railway,
      token: "r-token",
      projects: %{"api" => "p1"},
      url: base <> "/graphql"
    )

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:cosmo_host, key)
        {key, value} -> Application.put_env(:cosmo_host, key, value)
      end)
    end)

    %{port: port}
  end

  defp run!(tool, args) do
    assert {:ok, %{"result" => result}} = KeptTools.run(tool, args)
    result
  end

  defp refused(tool, args) do
    assert {:error, %{"error" => error}} = KeptTools.run(tool, args)
    error
  end

  test "moving production needs approval and sends nothing without it" do
    for tool <- ~w(web_vercel_promote web_vercel_rollback infra_railway_redeploy) do
      assert tool in KeptTools.approval_required_tools()

      args = %{
        "project" => "site",
        "deployment_id" => "dpl_1",
        "service" => "web",
        "prior_deployment_id" => "d1"
      }

      assert refused(tool, args) =~ "approval_required"
    end

    refute_received {:vendor, _, _, _, _, _}
  end

  test "an unconfigured vendor refuses by name" do
    Application.delete_env(:cosmo_host, :vercel)
    Application.delete_env(:cosmo_host, :railway)

    assert refused("web_vercel_deployments", %{"project" => "site"}) =~ "Vercel is not configured"
    assert refused("infra_railway_status", %{}) =~ "Railway is not configured"
  end

  test "vercel lists a named project with the token and team" do
    result = run!("web_vercel_deployments", %{"project" => "site", "limit" => 5})

    assert [%{"id" => "dpl_1", "state" => "READY"}] = result["deployments"]
    assert_received {:vendor, "GET", "/v7/deployments", query, nil, ["Bearer v-token"]}
    assert query == %{"projectId" => "site", "limit" => "5", "teamId" => "team_1"}
  end

  test "vercel stays inside the named projects" do
    assert refused("web_vercel_deployments", %{"project" => "other"}) =~ "must be one of"

    args = %{"project" => "site", "deployment_id" => "dpl_other", "approved" => true}
    assert refused("web_vercel_promote", args) =~ "not in project"
    assert_received {:vendor, "GET", "/v13/deployments/dpl_other", _, _, _}
    refute_received {:vendor, "POST", _, _, _, _}

    args = %{args | "deployment_id" => "../../v9/projects"}
    assert refused("web_vercel_promote", args) =~ "bad deployment_id"
    refute_received {:vendor, _, _, _, _, _}
  end

  test "approved promote and rollback post to the project that owns the deployment" do
    args = %{"project" => "site", "deployment_id" => "dpl_1", "approved" => true}

    assert run!("web_vercel_promote", args)["accepted"]
    assert_received {:vendor, "POST", "/v10/projects/prj_9/promote/dpl_1", _, _, _}

    assert run!("web_vercel_rollback", args)["accepted"]
    assert_received {:vendor, "POST", "/v1/projects/prj_9/rollback/dpl_1", _, _, _}
  end

  test "railway reads services, logs and variable names, never values" do
    assert [%{"services" => [%{"name" => "web", "latest_deployment" => %{"id" => "d1"}}]}] =
             run!("infra_railway_status", %{})["projects"]

    base = %{"project" => "api", "service" => "web"}
    logs = run!("infra_railway_logs", base)
    assert logs["deployment_id"] == "d1"
    assert [%{"message" => "up"}] = logs["lines"]

    older = run!("infra_railway_logs", Map.put(base, "deployment_id", "d_old"))
    assert older["deployment_id"] == "d_old"
    assert refused("infra_railway_logs", Map.put(base, "deployment_id", "d_alien")) =~ "not found"

    {:ok, envelope} = KeptTools.run("infra_railway_variable_names", base)
    assert envelope["result"]["names"] == ["A", "B_KEY"]
    refute inspect(envelope) =~ "secret-value"
  end

  test "an approved redeploy names the production service" do
    args = %{
      "project" => "api",
      "service" => "web",
      "prior_deployment_id" => "d1",
      "approved" => true
    }

    assert run!("infra_railway_redeploy", args)["redeployed"]
    assert refused("infra_railway_redeploy", %{args | "service" => "db"}) =~ "service not found"
  end

  test "a vendor refusal is named without the token" do
    Application.put_env(:cosmo_host, :vercel,
      token: "v-token",
      projects: ["site"],
      base_url: Application.get_env(:cosmo_host, :vercel)[:base_url] <> "/nowhere"
    )

    error = refused("web_vercel_deployments", %{"project" => "site"})
    assert error == "Vercel answered 403: Not authorized"
  end

  test "a token is never sent over plain http to another machine" do
    Application.put_env(:cosmo_host, :vercel,
      token: "v-token",
      projects: ["site"],
      base_url: "http://vendor.example"
    )

    assert refused("web_vercel_deployments", %{"project" => "site"}) =~ "over https"
  end

  test "units are read by name and a flag is not a name" do
    test = self()

    Application.put_env(:cosmo_host, :estate_ops,
      run: fn argv, _seconds ->
        send(test, {:ran, argv})
        {:ok, "ActiveState=active\nSubState=running\nNRestarts=2\n"}
      end
    )

    result = run!("infra_vps_units", %{"units" => ["cosmo-host.service"]})
    assert result["units"]["cosmo-host.service"]["active"] == "active"
    assert result["units"]["cosmo-host.service"]["restarts"] == "2"
    assert_received {:ran, ["systemctl", "show", _, "--", "cosmo-host.service"]}

    assert refused("infra_vps_units", %{"units" => ["--host=elsewhere"]}) =~ "unit names"
    refute_received {:ran, _}
  end

  test "tailscale status keeps peers and probes a named forwarder", %{port: port} do
    status = %{
      "Self" => %{"HostName" => "forge", "TailscaleIPs" => ["100.64.0.1"]},
      "Peer" => %{"k" => %{"HostName" => "127.0.0.1", "Online" => true, "OS" => "linux"}}
    }

    Application.put_env(:cosmo_host, :estate_ops,
      run: fn _argv, _seconds -> {:ok, Jason.encode!(status)} end,
      forwarders: %{"127.0.0.1" => [port], "absent" => [22]}
    )

    result = run!("infra_tailscale_status", %{})
    assert result["self"]["hostname"] == "forge"
    assert result["forwarders"]["127.0.0.1"]["ports"] == %{to_string(port) => true}

    assert result["forwarders"]["absent"] == %{
             "present" => false,
             "online" => false,
             "ports" => %{}
           }
  end

  test "a preview check reports a redirect instead of following it", %{port: port} do
    Application.put_env(:cosmo_host, :web,
      resolver: fn "site.test" -> [{127, 0, 0, 1}] end,
      allow: [{127, 0, 0, 1}]
    )

    result = run!("web_preview_check", %{"url" => "http://site.test:#{port}/missing"})
    assert result["status"] == 403
    refute result["ok"]
    assert byte_size(result["sha256"]) == 64
    assert_received {:vendor, "GET", "/missing", _, _, []}
  end
end
