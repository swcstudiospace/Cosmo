defmodule CosmoHost.Vercel do
  @moduledoc """
  `web_vercel_*`: the deployments of the Vercel projects the operator names, and
  moving production to one of them. Nothing outside those projects is read or
  changed.

      config :cosmo_host, :vercel,
        token: "...",
        projects: ["my-site"],
        team_id: nil
  """

  alias CosmoHost.VendorApi

  @base "https://api.vercel.com"
  @deployment_id ~r/\A[A-Za-z0-9_\-]{1,100}\z/

  @doc "List a project's deployments, or read the one `deployment_id` names."
  @spec deployments(map()) :: {:ok, map()} | {:error, String.t()}
  def deployments(args) do
    with {:ok, project, config} <- project(args) do
      case args["deployment_id"] do
        nil -> list(project, config, args["limit"] || 10)
        id -> one(project, config, id)
      end
    end
  end

  @doc "Promote a production-target deployment to production."
  @spec promote(map()) :: {:ok, map()} | {:error, String.t()}
  def promote(args), do: move(args, "/v10", "promote")

  @doc "Point production back at an earlier deployment."
  @spec rollback(map()) :: {:ok, map()} | {:error, String.t()}
  def rollback(args), do: move(args, "/v1", "rollback")

  defp list(project, config, limit) when is_integer(limit) and limit in 1..100 do
    query = [projectId: project, limit: limit]

    with {:ok, reply} <- call(config, :get, "/v7/deployments", query) do
      rows = if is_map(reply), do: List.wrap(reply["deployments"]), else: []
      {:ok, %{"project" => project, "deployments" => Enum.map(rows, &shape/1)}}
    end
  end

  defp list(_project, _config, _limit), do: {:error, "limit must be from 1 to 100"}

  defp one(project, config, id) do
    with {:ok, deployment} <- owned(project, config, id) do
      {:ok, %{"project" => project, "deployment" => shape(deployment)}}
    end
  end

  # The project's id goes in the path, so the deployment is read first: it
  # proves ownership and names that id.
  defp move(args, version, verb) do
    id = args["deployment_id"]

    with {:ok, project, config} <- project(args),
         {:ok, deployment} <- owned(project, config, id),
         {:ok, project_id} <- project_id(deployment),
         path = "#{version}/projects/#{project_id}/#{verb}/#{id}",
         {:ok, _reply} <- call(config, :post, path, []) do
      {:ok, %{"project" => project, "deployment_id" => id, "action" => verb, "accepted" => true}}
    end
  end

  defp owned(project, config, id) do
    with true <- (is_binary(id) and id =~ @deployment_id) || {:error, "bad deployment_id"},
         {:ok, deployment} <- call(config, :get, "/v13/deployments/#{id}", []) do
      if is_map(deployment) and project in [deployment["name"], deployment["projectId"]],
        do: {:ok, deployment},
        else: {:error, "that deployment is not in project #{project}"}
    end
  end

  defp project_id(%{"projectId" => id}) when is_binary(id) do
    if id =~ @deployment_id, do: {:ok, id}, else: {:error, "Vercel sent a bad project id"}
  end

  defp project_id(_deployment), do: {:error, "Vercel did not name the project id"}

  defp project(args) do
    config = Application.get_env(:cosmo_host, :vercel, [])
    project = args["project"]

    cond do
      !is_binary(config[:token]) or !config[:projects] ->
        {:error, "Vercel is not configured on this host (docs/deployment.md, estate tools)"}

      is_binary(project) and project in config[:projects] ->
        {:ok, project, config}

      true ->
        {:error, "project must be one of: #{Enum.join(config[:projects], ", ")}"}
    end
  end

  defp call(config, method, path, query) do
    query = if team = config[:team_id], do: query ++ [teamId: team], else: query
    suffix = if query == [], do: "", else: "?" <> URI.encode_query(query)
    url = Keyword.get(config, :base_url, @base) <> path <> suffix
    VendorApi.request("Vercel", method, url, config[:token])
  end

  defp shape(row) when is_map(row) do
    %{
      "id" => row["uid"] || row["id"],
      "name" => row["name"],
      "url" => row["url"],
      "state" => row["readyState"] || row["state"],
      "target" => row["target"],
      "created" => row["created"] || row["createdAt"]
    }
  end

  defp shape(_row), do: %{}
end
