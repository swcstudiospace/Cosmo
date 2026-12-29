defmodule CosmoHost.HarnessState do
  @moduledoc """
  `harness_*`: supplemental harness entries (prompt note, memory, skill
  description, subagent spec, factory spec), after Prime Agent's harness.

  `global` entries are shared; `local` ones belong to the calling session.
  `refine/1` applies only proposals whose evidence appears in the trajectory,
  snapshots the entries first, and `rollback/1` restores that snapshot.

  The entries are records. Nothing adds them to the system prompt.

      config :cosmo_host, :harness_state_dir, "~/.omega-host/harness-state"
  """

  @kinds ~w(prompt memory skill subagent factory)
  @id ~r/\A[A-Za-z0-9][A-Za-z0-9._\-]{0,127}\z/
  @max_title 200
  @max_body 20_000
  @max_tags 20
  @max_entries 500
  @max_snapshots 20
  @max_events 200

  @spec upsert(map()) :: {:ok, map()} | {:error, String.t()}
  def upsert(args) do
    with {:ok, scope} <- scope(args),
         {:ok, entry} <- entry(args) do
      change(args, scope, fn state ->
        with {:ok, state, saved} <- put(state, entry), do: {:ok, state, %{"entry" => saved}}
      end)
    end
  end

  @spec get(map()) :: {:ok, map()} | {:error, String.t()}
  def get(%{"kind" => kind, "id" => id} = args) do
    with :ok <- address(kind, id),
         {:ok, scope} <- scope(args),
         {:ok, state} <- load(path(scope, args)) do
      case state["entries"][key(kind, id)] do
        nil -> {:error, "no #{kind} entry #{inspect(id)}"}
        entry -> {:ok, %{"entry" => entry}}
      end
    end
  end

  def get(_args), do: {:error, "kind and id are required"}

  @spec list(map()) :: {:ok, map()} | {:error, String.t()}
  def list(args) do
    kind = args["kind"]

    with true <- (is_nil(kind) or kind in @kinds) || {:error, kind_error()},
         {:ok, scope} <- scope(args),
         {:ok, state} <- load(path(scope, args)) do
      entries =
        state["entries"]
        |> Map.values()
        |> Enum.filter(&(is_nil(kind) or &1["kind"] == kind))
        |> Enum.sort_by(&{&1["kind"], &1["id"]})

      {:ok, %{"entries" => entries}}
    end
  end

  @spec delete(map()) :: {:ok, map()} | {:error, String.t()}
  def delete(%{"kind" => kind, "id" => id} = args) do
    with :ok <- address(kind, id),
         {:ok, scope} <- scope(args) do
      change(args, scope, fn state ->
        {removed, entries} = Map.pop(state["entries"], key(kind, id))
        {:ok, %{state | "entries" => entries}, %{"deleted" => removed != nil, "id" => id}}
      end)
    end
  end

  def delete(_args), do: {:error, "kind and id are required"}

  @spec refine(map()) :: {:ok, map()} | {:error, String.t()}
  def refine(%{"trigger" => trigger, "proposals" => proposals, "trajectory" => trajectory} = args)
      when is_binary(trigger) and trigger != "" and is_list(proposals) do
    with {:ok, scope} <- scope(args) do
      text = if is_binary(trajectory), do: trajectory, else: Jason.encode!(trajectory)
      {accepted, rejected} = review(proposals, text)

      if accepted == [] do
        {:ok, %{"applied" => [], "rejected" => rejected}}
      else
        change(args, scope, &apply_refinement(&1, trigger, accepted, rejected))
      end
    end
  end

  def refine(_args), do: {:error, "trigger, proposals and trajectory are required"}

  @spec rollback(map()) :: {:ok, map()} | {:error, String.t()}
  def rollback(args) do
    with {:ok, scope} <- scope(args) do
      change(args, scope, fn state ->
        case state["snapshots"] do
          [%{"entries" => entries} | rest] ->
            {:ok, %{state | "entries" => entries, "snapshots" => rest}, %{"restored" => true}}

          [] ->
            {:ok, state, %{"restored" => false}}
        end
      end)
    end
  end

  # ------------------------------------------------------------------

  defp review(proposals, text) do
    {accepted, rejected} =
      Enum.reduce(proposals, {[], []}, fn proposal, {accepted, rejected} ->
        case check(proposal, text) do
          {:ok, entry, evidence} ->
            {[{entry, evidence} | accepted], rejected}

          {:error, reason} ->
            {accepted, [%{"id" => id_of(proposal), "reason" => reason} | rejected]}
        end
      end)

    {Enum.reverse(accepted), Enum.reverse(rejected)}
  end

  defp check(%{"evidence" => [_ | _] = evidence} = proposal, text) do
    cited? = &(is_binary(&1) and String.trim(&1) != "" and String.contains?(text, &1))

    with {:ok, entry} <- entry(proposal),
         true <- Enum.all?(evidence, cited?) || {:error, "evidence is not in the trajectory"} do
      {:ok, entry, evidence}
    end
  end

  defp check(_proposal, _text), do: {:error, "evidence is required"}

  defp id_of(%{"id" => id}) when is_binary(id), do: id
  defp id_of(_proposal), do: nil

  # All accepted proposals land, or none: a full store fails the whole call.
  defp apply_refinement(before, trigger, accepted, rejected) do
    applied =
      Enum.reduce_while(accepted, {:ok, before, []}, fn {entry, _evidence}, {:ok, state, done} ->
        case put(state, entry) do
          {:ok, state, saved} -> {:cont, {:ok, state, [saved | done]}}
          {:error, _} = error -> {:halt, error}
        end
      end)

    with {:ok, state, saved} <- applied do
      event = %{
        "trigger" => trigger,
        "evidence" => Enum.flat_map(accepted, fn {_entry, evidence} -> evidence end),
        "applied" => Enum.map(accepted, fn {entry, _} -> key(entry["kind"], entry["id"]) end),
        "at" => now()
      }

      snapshot = %{"at" => now(), "entries" => before["entries"]}

      state = %{
        state
        | "snapshots" => Enum.take([snapshot | state["snapshots"]], @max_snapshots),
          "refinements" => Enum.take([event | state["refinements"]], @max_events)
      }

      {:ok, state, %{"applied" => Enum.reverse(saved), "rejected" => rejected}}
    end
  end

  defp address(kind, id) do
    cond do
      kind not in @kinds -> {:error, kind_error()}
      not (is_binary(id) and id =~ @id) -> {:error, id_error()}
      true -> :ok
    end
  end

  defp id_error, do: "id must be 1 to 128 letters, digits, dots, dashes or underscores"

  defp tag?(tag), do: is_binary(tag) and byte_size(tag) <= @max_title

  defp entry(%{"kind" => kind, "id" => id, "title" => title, "body" => body} = args) do
    tags = args["tags"] || []

    cond do
      kind not in @kinds ->
        {:error, kind_error()}

      not (is_binary(id) and id =~ @id) ->
        {:error, id_error()}

      not (is_binary(title) and title != "" and byte_size(title) <= @max_title) ->
        {:error, "title must be 1 to #{@max_title} bytes"}

      not (is_binary(body) and byte_size(body) <= @max_body) ->
        {:error, "body must be a string of at most #{@max_body} bytes"}

      not (is_list(tags) and length(tags) <= @max_tags and Enum.all?(tags, &tag?/1)) ->
        {:error, "tags must be at most #{@max_tags} strings of at most #{@max_title} bytes"}

      true ->
        {:ok, %{"kind" => kind, "id" => id, "title" => title, "body" => body, "tags" => tags}}
    end
  end

  defp entry(_args), do: {:error, "kind, id, title and body are required"}

  defp put(state, entry) do
    key = key(entry["kind"], entry["id"])
    existing = state["entries"][key]

    if is_nil(existing) and map_size(state["entries"]) >= @max_entries do
      {:error, "the store is full (#{@max_entries} entries)"}
    else
      saved =
        Map.merge(entry, %{
          "created_at" => (existing && existing["created_at"]) || now(),
          "updated_at" => now()
        })

      {:ok, put_in(state, ["entries", key], saved), saved}
    end
  end

  defp key(kind, id), do: "#{kind}/#{id}"

  defp kind_error, do: "kind must be one of #{Enum.join(@kinds, ", ")}"

  # Without a session there is no local store, rather than one shared by
  # every caller that has none.
  defp scope(args) do
    case {Map.get(args, "global_", false), args["correlation"]} do
      {true, _} -> {:ok, :global}
      {false, owner} when is_binary(owner) and owner != "" -> {:ok, :local}
      {false, _} -> {:error, "correlation is required unless global_ is true"}
      _ -> {:error, "global_ must be true or false"}
    end
  end

  # A session's file is named by a digest, so no caller text reaches a path.
  defp path(:global, _args), do: Path.join(root(), "global.json")

  defp path(:local, args) do
    digest = :crypto.hash(:sha256, args["correlation"]) |> Base.encode16(case: :lower)
    Path.join(root(), "local-" <> binary_part(digest, 0, 32) <> ".json")
  end

  defp root do
    :cosmo_host
    |> Application.get_env(:harness_state_dir, "~/.omega-host/harness-state")
    |> Path.expand()
  end

  # One writer per file at a time, and a whole file or the old one on disk.
  defp change(args, scope, fun) do
    path = path(scope, args)

    :global.trans({{__MODULE__, path}, self()}, fn ->
      with {:ok, state} <- load(path),
           {:ok, next, result} <- fun.(state),
           :ok <- if(next == state, do: :ok, else: save(path, next)) do
        {:ok, result}
      end
    end)
  end

  defp load(path) do
    empty = %{"entries" => %{}, "refinements" => [], "snapshots" => []}

    case File.read(path) do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, %{"entries" => %{}} = state} -> shaped(Map.merge(empty, state))
          _ -> unreadable()
        end

      {:error, :enoent} ->
        {:ok, empty}

      {:error, reason} ->
        {:error, "the harness store cannot be read: #{:file.format_error(reason)}"}
    end
  end

  defp shaped(%{"snapshots" => snapshots, "refinements" => refinements} = state)
       when is_list(snapshots) and is_list(refinements) do
    if Enum.all?(snapshots, &match?(%{"entries" => %{}}, &1)),
      do: {:ok, state},
      else: unreadable()
  end

  defp shaped(_state), do: unreadable()

  defp unreadable, do: {:error, "the harness store is unreadable; nothing was changed"}

  defp save(path, state) do
    case CosmoHost.PrivateFile.write(path, Jason.encode!(state)) do
      :ok -> :ok
      {:error, reason} -> {:error, "the harness store cannot be written: #{inspect(reason)}"}
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
