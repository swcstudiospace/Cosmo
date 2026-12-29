defmodule CosmoHost.ManagedSkills do
  @moduledoc """
  Skills written at run time (`skill_manage`, `manage_skill`, `skill_view`),
  kept apart from the carried skills, which stay read-only. A managed skill
  can never take a carried skill's name. Each is one `SKILL.json` with an
  XML-tagged body, like the carried ones.

      config :cosmo_host, :managed_skills_dir, "~/.omega-host/skills"
  """

  alias CosmoHost.Skills

  @name ~r/\A[a-z0-9][a-z0-9\-]{0,63}\z/
  @max_description 1_024
  @max_body 100_000
  @open "<content>\n"
  @close "\n</content>"

  @doc "Create a skill. An existing name, managed or carried, is refused."
  @spec create(map()) :: {:ok, map()} | {:error, String.t()}
  def create(%{"name" => name} = args) do
    locked(name, fn path ->
      with :ok <- absent(path, name),
           :ok <- not_carried(name),
           {:ok, description} <- description(args["description"]),
           {:ok, body} <- body(args["content"]) do
        save(path, skill(name, description, body, args), "created")
      end
    end)
  end

  def create(_args), do: {:error, "name is required"}

  @doc "Replace a skill's content, and its description when given."
  @spec edit(map()) :: {:ok, map()} | {:error, String.t()}
  def edit(%{"name" => name} = args) do
    locked(name, fn path ->
      with {:ok, current} <- load(path, name),
           {:ok, description} <- description(args["description"] || current["description"]),
           {:ok, body} <- body(args["content"]) do
        save(path, skill(name, description, body, args), "edited")
      end
    end)
  end

  def edit(_args), do: {:error, "name is required"}

  @doc "Replace one exact string in a skill's content; it must match once."
  @spec patch(map()) :: {:ok, map()} | {:error, String.t()}
  def patch(%{"name" => name, "old_string" => old, "new_string" => new} = args)
      when is_binary(old) and old != "" and is_binary(new) do
    locked(name, fn path ->
      with {:ok, current} <- load(path, name),
           [before, rest] <-
             String.split(text(current), old) |> once(),
           {:ok, body} <- body(before <> new <> rest) do
        save(path, skill(name, current["description"], body, args), "patched")
      end
    end)
  end

  def patch(_args), do: {:error, "name, old_string and new_string are required"}

  @doc "Remove a managed skill."
  @spec delete(map()) :: {:ok, map()} | {:error, String.t()}
  def delete(%{"name" => name}) do
    locked(name, fn path ->
      with {:ok, _current} <- load(path, name),
           {:ok, _removed} <- File.rm_rf(Path.dirname(path)) do
        {:ok, %{"name" => name, "action" => "deleted"}}
      else
        {:error, reason, _file} -> {:error, "cannot delete: #{inspect(reason)}"}
        {:error, _} = error -> error
      end
    end)
  end

  def delete(_args), do: {:error, "name is required"}

  @doc "One managed skill by name, or the list of them."
  @spec view(map()) :: {:ok, map()} | {:error, String.t()}
  def view(%{"name" => name}) do
    with {:ok, path} <- path(name),
         {:ok, skill} <- load(path, name) do
      {:ok, %{"name" => name, "description" => skill["description"], "content" => text(skill)}}
    end
  end

  def view(_args) do
    skills =
      for file <- Path.wildcard(Path.join(root(), "*/SKILL.json")),
          name = file |> Path.dirname() |> Path.basename(),
          name =~ @name,
          {:ok, skill} <- [load(file, name)] do
        %{"name" => name, "description" => skill["description"]}
      end

    {:ok, %{"skills" => Enum.sort_by(skills, & &1["name"])}}
  end

  # ------------------------------------------------------------------

  defp once([_, _] = parts), do: parts
  defp once([_]), do: {:error, "old_string does not appear; nothing was changed"}
  defp once(_), do: {:error, "old_string appears more than once; nothing was changed"}

  defp absent(path, name) do
    if File.exists?(path),
      do: {:error, "a skill named #{name} already exists"},
      else: :ok
  end

  defp not_carried(name) do
    with {:ok, entries} <- Skills.list() do
      if Enum.any?(entries, &(&1["name"] == name)),
        do: {:error, "a carried skill is already named #{name}"},
        else: :ok
    end
  end

  defp description(text) do
    if is_binary(text) and String.trim(text) != "" and byte_size(text) <= @max_description,
      do: {:ok, text},
      else: {:error, "description must be 1 to #{@max_description} bytes"}
  end

  defp body(text) do
    if is_binary(text) and String.trim(text) != "" and byte_size(text) <= @max_body and
         String.valid?(text),
       do: {:ok, text},
       else: {:error, "content must be 1 to #{@max_body} bytes of text"}
  end

  defp skill(name, description, body, args) do
    %{
      "schema_version" => "1.0.0",
      "name" => name,
      "id" => "managed/" <> name,
      "description" => description,
      "body" => %{"content" => @open <> body <> @close},
      "provenance" => %{
        "written_by" => to_string(args["correlation"] || ""),
        "written_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }
    }
  end

  defp text(%{"body" => %{"content" => content}}) do
    content |> String.replace_prefix(@open, "") |> String.replace_suffix(@close, "")
  end

  defp load(path, name) do
    with {:ok, %{type: :regular}} <- File.lstat(path),
         {:ok, raw} <- File.read(path),
         {:ok, %{"description" => _, "body" => %{"content" => _}} = skill} <- Jason.decode(raw) do
      {:ok, skill}
    else
      {:error, :enoent} -> {:error, "no managed skill named #{name}"}
      _ -> {:error, "the skill #{name} is unreadable"}
    end
  end

  defp save(path, skill, action) do
    temp = path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(temp, Jason.encode!(skill, pretty: true)),
         :ok <- File.rename(temp, path) do
      {:ok, %{"name" => skill["name"], "action" => action}}
    else
      {:error, reason} -> {:error, "cannot write the skill: #{inspect(reason)}"}
    end
  end

  # The name is one safe path segment, and its folder is not a link elsewhere.
  defp path(name) do
    with true <- (is_binary(name) and name =~ @name) || {:error, name_error()},
         dir = Path.join(root(), name),
         false <- match?({:ok, %{type: :symlink}}, File.lstat(dir)) do
      {:ok, Path.join(dir, "SKILL.json")}
    else
      true -> {:error, "the skill folder is a link"}
      {:error, _} = error -> error
    end
  end

  defp name_error, do: "name must be 1 to 64 lower-case letters, digits and dashes"

  defp locked(name, fun) do
    with {:ok, path} <- path(name) do
      :global.trans({{__MODULE__, path}, self()}, fn -> fun.(path) end)
    end
  end

  defp root do
    :cosmo_host
    |> Application.get_env(:managed_skills_dir, "~/.omega-host/skills")
    |> Path.expand()
  end
end
