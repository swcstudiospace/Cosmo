defmodule CosmoHost.Railway do
  @moduledoc """
  `infra_railway_*`: service and deployment shapes, logs, variable names and a
  redeploy for the Railway projects the operator names. Variable values are
  dropped here and never leave the host.

      config :cosmo_host, :railway,
        token: "...",
        projects: %{"api" => "<project id>"}
  """

  alias CosmoHost.VendorApi

  @url "https://backboard.railway.com/graphql/v2"
  @log_bytes 2_000

  @project_query """
  query($id: String!) {
    project(id: $id) {
      id
      name
      environments { edges { node { id name } } }
      services {
        edges {
          node {
            id
            name
            serviceInstances {
              edges { node { environmentId latestDeployment { id status createdAt } } }
            }
          }
        }
      }
    }
  }
  """

  @doc "Services and latest deployments for one configured project, or all."
  @spec status(map()) :: {:ok, map()} | {:error, String.t()}
  def status(args) do
    with {:ok, config} <- config() do
      case args["project"] || "all" do
        "all" ->
          rows = for {name, id} <- Enum.sort(config[:projects]), do: row(config, name, id)
          {:ok, %{"projects" => rows}}

        name ->
          with {:ok, project} <- read(config, name), do: {:ok, %{"projects" => [project]}}
      end
    end
  end

  @doc "Recent log lines of a service's latest deployment, or of one it owns."
  @spec logs(map()) :: {:ok, map()} | {:error, String.t()}
  def logs(args) do
    lines = args["lines"] || 100

    with true <- (is_integer(lines) and lines in 1..500) || {:error, "lines must be 1 to 500"},
         {:ok, config} <- config(),
         {:ok, project, service} <- service(config, args),
         {:ok, deployment} <- deployment(config, project, service, args["deployment_id"]),
         query = """
         query($id: String!, $limit: Int) {
           deploymentLogs(deploymentId: $id, limit: $limit) { timestamp severity message }
         }
         """,
         {:ok, data} <- graphql(config, query, %{id: deployment, limit: lines}) do
      entries =
        for %{"message" => message} = entry <- List.wrap(data["deploymentLogs"]) do
          %{entry | "message" => String.slice(to_string(message), 0, @log_bytes)}
        end

      {:ok, %{"deployment_id" => deployment, "lines" => entries}}
    end
  end

  @doc "The names of a service's variables. Values are never returned."
  @spec variable_names(map()) :: {:ok, map()} | {:error, String.t()}
  def variable_names(args) do
    query = """
    query($project: String!, $environment: String!, $service: String) {
      variables(projectId: $project, environmentId: $environment, serviceId: $service)
    }
    """

    with {:ok, config} <- config(),
         {:ok, project, service} <- service(config, args),
         variables = %{
           project: project["id"],
           environment: project["environment_id"],
           service: service["id"]
         },
         {:ok, data} <- graphql(config, query, variables) do
      names = if is_map(data["variables"]), do: Map.keys(data["variables"]), else: []
      {:ok, %{"names" => Enum.sort(names)}}
    end
  end

  @doc "Redeploy a service; `prior_deployment_id` is echoed so it can be restored."
  @spec redeploy(map()) :: {:ok, map()} | {:error, String.t()}
  def redeploy(%{"prior_deployment_id" => prior} = args) when is_binary(prior) and prior != "" do
    mutation = """
    mutation($environment: String!, $service: String!) {
      serviceInstanceRedeploy(environmentId: $environment, serviceId: $service)
    }
    """

    with {:ok, config} <- config(),
         {:ok, project, service} <- service(config, args),
         variables = %{environment: project["environment_id"], service: service["id"]},
         {:ok, data} <- graphql(config, mutation, variables),
         true <- data["serviceInstanceRedeploy"] == true || {:error, "Railway did not redeploy"} do
      {:ok, %{"redeployed" => true, "prior_deployment_id" => prior}}
    end
  end

  def redeploy(_args), do: {:error, "prior_deployment_id must be a non-empty string"}

  defp row(config, name, id) do
    case fetch(config, name, id) do
      {:ok, project} -> project
      {:error, reason} -> %{"project" => name, "error" => reason}
    end
  end

  defp read(config, name) do
    case config[:projects] do
      %{^name => id} -> fetch(config, name, id)
      projects -> {:error, "project must be one of: #{Enum.join(Map.keys(projects), ", ")}"}
    end
  end

  defp fetch(config, name, id) do
    with {:ok, data} <- graphql(config, @project_query, %{id: id}),
         %{} = project <- data["project"] || {:error, "Railway did not return #{name}"} do
      environments = nodes(project["environments"])

      environment =
        Enum.find(environments, List.first(environments) || %{}, &(&1["name"] == "production"))

      services =
        for service <- nodes(project["services"]) do
          instance =
            service["serviceInstances"]
            |> nodes()
            |> Enum.find(%{}, &(&1["environmentId"] == environment["id"]))

          %{
            "id" => service["id"],
            "name" => service["name"],
            "latest_deployment" => instance["latestDeployment"]
          }
        end

      {:ok,
       %{
         "project" => name,
         "id" => project["id"],
         "environment_id" => environment["id"],
         "services" => services
       }}
    end
  end

  defp service(config, %{"project" => name, "service" => wanted}) when is_binary(name) do
    with {:ok, project} <- read(config, name) do
      case Enum.find(project["services"], &(&1["name"] == wanted)) do
        nil -> {:error, "service not found in #{name}"}
        service -> {:ok, project, service}
      end
    end
  end

  defp service(_config, _args), do: {:error, "project and service must be strings"}

  # An id other than the latest must be shown to belong to this service.
  defp deployment(config, project, service, wanted) do
    latest = get_in(service, ["latest_deployment", "id"])

    cond do
      is_nil(wanted) and is_binary(latest) ->
        {:ok, latest}

      is_nil(wanted) ->
        {:error, "the service has no deployment"}

      wanted == latest ->
        {:ok, latest}

      true ->
        query = "query($id: String!) { deployment(id: $id) { serviceId projectId } }"

        with {:ok, data} <- graphql(config, query, %{id: wanted}) do
          expected = %{"serviceId" => service["id"], "projectId" => project["id"]}

          if data["deployment"] == expected,
            do: {:ok, wanted},
            else: {:error, "that deployment belongs to another service"}
        end
    end
  end

  defp nodes(%{"edges" => edges}) when is_list(edges), do: Enum.map(edges, & &1["node"])
  defp nodes(_connection), do: []

  defp graphql(config, query, variables) do
    url = Keyword.get(config, :url, @url)
    body = %{query: query, variables: variables}

    case VendorApi.request("Railway", :post, url, config[:token], body) do
      {:ok, %{"errors" => [%{"message" => message} | _]}} ->
        {:error, "Railway refused: " <> String.slice(to_string(message), 0, 200)}

      {:ok, %{"data" => %{} = data}} ->
        {:ok, data}

      {:ok, _} ->
        {:error, "Railway sent no data"}

      {:error, _} = error ->
        error
    end
  end

  defp config do
    config = Application.get_env(:cosmo_host, :railway, [])

    if is_binary(config[:token]) and is_map(config[:projects]) and config[:projects] != %{},
      do: {:ok, config},
      else: {:error, "Railway is not configured on this host (docs/deployment.md, estate tools)"}
  end
end
