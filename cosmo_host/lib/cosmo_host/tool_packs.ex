defmodule CosmoHost.ToolPacks do
  @moduledoc """
  The tool-pack machinery (Cosmo tool re-port Wave 4): a dynamic
  tool registry with pack mounting per ticket, restored from the
  shelved Python build's catalogue contract for `app_tools_load`
  (tag `python-build-final-2026-12-23`, `docs/tool-catalog.md` +
  `omega_prime/tools/packs.py` + the pack YAMLs under
  `omega_prime/contracts/tool-packs/`).

  The Python original's semantics, carried exactly:

    * A pack is mounted **per ticket**: `app_tools_load` takes
      `app` + `task_id` (and `unload` to unmount) and is
      approval-required.
    * `MAX_LIVE_TOOLS = 20`: the live tools are the tools of the
      distinct mounted packs; a mount that would put more than
      20 tools live is refused (`ceiling`), never silently
      exceeded. Re-mounting an already-mounted pack for another
      ticket adds a mount record but does not double-count its
      tools (the Python `_live_tools` summed over distinct
      loaded apps).
    * At most **5 tools per pack** (the pack YAMLs' own rule:
      "At most five tools per pack; live tools per seat never
      exceed 20"). A pack declaring more is refused at
      registration, so an oversize pack can never be mounted.
    * An unknown pack is a structured `not_found`; a pack whose
      seats are not absorbed was `forbidden` in Python — here the
      equivalent gate is the backend record (below).

  Backend liveness (Wave 0(b), ND-1): DeskLanes DEAD, KanbanOS
  DEAD, ClippyOS effectively dead (its pack API does not exist).
  The three historical packs are registered with
  `backend: :dead` and their nested tool names from the YAMLs,
  and a dead-backend pack is **never mounted as if live**: a
  mount attempt returns `backend_dead` naming the Wave 0(b)
  record. Wave 8 (the backends) stays gated off; this wave
  builds and proves the machinery only, on fixture packs whose
  handlers are real Elixir functions in
  `CosmoHost.ToolPacks.FixtureTools`.

  Mounted pack tools are callable through the served surface:
  `CosmoHost.KeptTools.run/2` routes a mounted tool name here,
  and `KeptTools.tools/0` lists the mounted names after the
  static roster. Unmounting removes them, leaving the served
  roster exactly as it was before mounting.
  """

  use GenServer

  @max_live_tools 20
  @max_tools_per_pack 5

  @doc "The live-tools ceiling (catalogue: `MAX_LIVE_TOOLS = 20`)."
  def max_live_tools, do: @max_live_tools

  @doc "The per-pack tool cap (pack YAMLs: at most five tools per pack)."
  def max_tools_per_pack, do: @max_tools_per_pack

  # ------------------------------------------------------------------
  # Client API

  def start_link(_arg), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc """
  Register a pack definition. `spec` is a map with string keys:
  `"app"` (name), `"backend"` (`"live"`, `"fixture"` or `"dead"`),
  `"tools"` — a list of maps with `"name"` and, for callable
  tools, `"handler"` as a `{module, function}` tuple (the
  function takes the args map and returns `{:ok, map}` or
  `{:error, binary}`).

  Refusals (structured `{:error, binary}`): more than
  #{@max_tools_per_pack} tools, no tools, duplicate tool names
  inside the pack, a tool name already owned by another pack,
  an invalid backend, or an app that is already registered.
  """
  def register_pack(spec), do: GenServer.call(__MODULE__, {:register_pack, spec})

  @doc "The registered packs, as summaries (app, backend, tool names)."
  def packs, do: GenServer.call(__MODULE__, :packs)

  @doc """
  The `app_tools_load` implementation: mount `app` for ticket
  `task_id`, or unmount it when `"unload" => true`. Args are the
  catalogue's: required `app`, `task_id`; optional `unload`.
  """
  def load(args), do: GenServer.call(__MODULE__, {:load, args})

  @doc "Names of the tools live through mounted packs, sorted."
  def mounted_tool_names, do: GenServer.call(__MODULE__, :mounted_tool_names)

  @doc "The number of live pack tools (distinct mounted packs' tools)."
  def live_tools, do: GenServer.call(__MODULE__, :live_tools)

  @doc "The mount records: one per (app, ticket) load, sorted by app."
  def mounts, do: GenServer.call(__MODULE__, :mounts)

  @doc "True when `name` is a tool of a currently mounted pack."
  def mounted?(name), do: GenServer.call(__MODULE__, {:mounted?, name})

  @doc """
  Call one mounted pack tool by name. Returns the handler's
  `{:ok, map}` / `{:error, binary}`; a name that is not mounted
  is a structured `not_mounted` error. The handler runs in the
  caller's process, not in the registry: the registry only
  resolves the handler, so a slow handler can never stall
  mounts, unmounts or roster reads.
  """
  def call_tool(name, args) do
    case GenServer.call(__MODULE__, {:handler_for, name}) do
      nil ->
        {:error,
         "not_mounted: #{name} is not a tool of any mounted pack — mount its pack with app_tools_load first"}

      {_pack_app, nil} ->
        {:error, "not_callable: #{name} has no handler in its mounted pack"}

      {_pack_app, {mod, fun}} ->
        try do
          case apply(mod, fun, [args]) do
            {:ok, result} when is_map(result) -> {:ok, result}
            {:error, reason} when is_binary(reason) -> {:error, reason}
            other -> {:error, "pack tool #{name} returned an invalid result: #{inspect(other)}"}
          end
        rescue
          e -> {:error, "pack tool #{name} failed: #{Exception.message(e)}"}
        end
    end
  end

  @doc "Drop all mounts and restore the built-in pack set (test support)."
  def reset, do: GenServer.call(__MODULE__, :reset)

  # ------------------------------------------------------------------
  # Built-in packs

  defp builtin_packs do
    alias CosmoHost.ToolPacks.FixtureTools

    fixture = fn name, fun ->
      %{"name" => name, "handler" => {FixtureTools, fun}}
    end

    dead = fn name -> %{"name" => name} end

    [
      %{
        "app" => "fixture_echo",
        "backend" => "fixture",
        "title" => "Fixture Echo (Wave 4 proof pack)",
        "tools" => [fixture.("fixture_echo_ping", :ping), fixture.("fixture_echo_add", :add)]
      },
      %{
        "app" => "fixture_notes",
        "backend" => "fixture",
        "title" => "Fixture Notes (Wave 4 proof pack)",
        "tools" => [
          fixture.("fixture_notes_reverse", :reverse),
          fixture.("fixture_notes_shout", :shout)
        ]
      },
      # The three historical packs (pack YAMLs at the tag), with
      # the Wave 0(b) liveness verdicts as their backend record.
      # Registered so the machinery knows them; never mountable
      # as live while their backends are dead (ND-1, Wave 8 gated).
      %{
        "app" => "desklanes",
        "backend" => "dead",
        "title" => "Desk Lanes",
        "tools" =>
          Enum.map(
            ~w(desklanes_api_smoke desklanes_scoreboard_get desklanes_push_test
               desklanes_store_listing_get desklanes_crash_reports),
            dead
          )
      },
      %{
        "app" => "kanbanos",
        "backend" => "dead",
        "title" => "KanbanOS",
        "tools" =>
          Enum.map(
            ~w(kanbanos_api_smoke kanbanos_supabase_query kanbanos_push_test
               kanbanos_feature_flags kanbanos_crash_reports),
            dead
          )
      },
      %{
        "app" => "clippyos",
        "backend" => "dead",
        "title" => "ClippyOS",
        "tools" =>
          Enum.map(
            ~w(clippyos_api_smoke clippyos_render_job_status clippyos_push_test
               clippyos_crash_reports),
            dead
          )
      }
    ]
  end

  # ------------------------------------------------------------------
  # GenServer

  @impl true
  def init(:ok), do: {:ok, fresh_state()}

  defp fresh_state do
    packs =
      Map.new(builtin_packs(), fn pack ->
        {pack["app"], normalise_pack(pack)}
      end)

    %{packs: packs, mounts: %{}}
  end

  defp normalise_pack(pack) do
    %{
      app: pack["app"],
      backend: pack["backend"],
      title: pack["title"] || pack["app"],
      tools:
        Enum.map(pack["tools"] || [], fn tool ->
          %{name: tool["name"], handler: tool["handler"]}
        end)
    }
  end

  @impl true
  def handle_call({:register_pack, spec}, _from, state) do
    case validate_pack(spec, state) do
      {:ok, pack} ->
        {:reply, {:ok, summary(pack)}, put_in(state.packs[pack.app], pack)}

      {:error, _} = error ->
        {:reply, error, state}
    end
  end

  def handle_call(:packs, _from, state) do
    summaries = state.packs |> Map.values() |> Enum.sort_by(& &1.app) |> Enum.map(&summary/1)
    {:reply, summaries, state}
  end

  def handle_call({:load, args}, _from, state) do
    {reply, state} = do_load(args, state)
    {:reply, reply, state}
  end

  def handle_call(:mounted_tool_names, _from, state) do
    {:reply, mounted_tool_names(state), state}
  end

  def handle_call(:live_tools, _from, state), do: {:reply, live_tools(state), state}

  def handle_call(:mounts, _from, state), do: {:reply, mount_records(state), state}

  def handle_call({:mounted?, name}, _from, state) do
    {:reply, mounted_pack_for(state, name) != nil, state}
  end

  def handle_call({:handler_for, name}, _from, state) do
    reply =
      case mounted_pack_for(state, name) do
        nil -> nil
        pack -> {pack.app, Enum.find(pack.tools, &(&1.name == name)).handler}
      end

    {:reply, reply, state}
  end

  def handle_call(:reset, _from, _state), do: {:reply, :ok, fresh_state()}

  # ------------------------------------------------------------------
  # Load / unload (the Python tools_load semantics)

  defp do_load(args, state) when is_map(args) do
    app = args["app"]
    task_id = args["task_id"]
    unload = args["unload"] == true

    cond do
      not (is_binary(app) and app != "") ->
        {{:error, "invalid_args: app_tools_load requires \"app\" (the pack name)"}, state}

      not (is_binary(task_id) and task_id != "") ->
        {{:error,
          "invalid_args: app_tools_load requires \"task_id\" (the ticket the pack is mounted for)"},
         state}

      not Map.has_key?(state.packs, app) ->
        available = state.packs |> Map.keys() |> Enum.sort()

        {{:error, "not_found: no pack named #{app} (available: #{Enum.join(available, ", ")})"},
         state}

      unload ->
        # Unload is ticket-scoped: it drops this ticket's mount
        # records for the pack; the pack stays mounted while any
        # other ticket still holds it, and unmounts when the last
        # record goes.
        remaining =
          state.mounts
          |> Map.get(app, [])
          |> Enum.reject(&(&1["task_id"] == task_id))

        mounts =
          if remaining == [],
            do: Map.delete(state.mounts, app),
            else: Map.put(state.mounts, app, remaining)

        state = %{state | mounts: mounts}

        {{:ok,
          %{
            "ok" => true,
            "loaded" => mount_records(state),
            "live_tools" => live_tools(state)
          }}, state}

      state.packs[app].backend == "dead" ->
        {{:error,
          "backend_dead: pack #{app}'s backend was recorded DEAD at Wave 0(b) (ND-1) — " <>
            "the pack is not mounted as if live; Wave 8 (the app backends) stays gated off"},
         state}

      true ->
        pack = state.packs[app]

        projected =
          state.mounts
          |> Map.keys()
          |> Enum.reject(&(&1 == app))
          |> Enum.map(fn name -> length(state.packs[name].tools) end)
          |> Enum.sum()
          |> Kernel.+(length(pack.tools))

        if projected > @max_live_tools do
          {{:error,
            "ceiling: loading #{app} would put #{projected} tools live; the ceiling is " <>
              "#{@max_live_tools}. Unload a pack first"}, state}
        else
          record = %{"app" => app, "task_id" => task_id}

          mounts =
            Map.update(state.mounts, app, [record], fn recs ->
              if record in recs, do: recs, else: recs ++ [record]
            end)

          state = %{state | mounts: mounts}

          {{:ok,
            %{
              "ok" => true,
              "loaded" => mount_records(state),
              "tools" => pack.tools |> Enum.map(& &1.name) |> Enum.sort(),
              "live_tools" => live_tools(state),
              "note" => "loaded set recorded; call the pack's tools through the served surface"
            }}, state}
        end
    end
  end

  defp do_load(_args, state),
    do: {{:error, "invalid_args: app_tools_load arguments must be a map"}, state}

  # ------------------------------------------------------------------
  # Validation + helpers

  defp validate_pack(spec, state) when is_map(spec) do
    app = spec["app"]
    backend = spec["backend"]
    tools = spec["tools"]

    cond do
      not (is_binary(app) and app != "") ->
        {:error, "invalid_pack: a pack requires an \"app\" name"}

      Map.has_key?(state.packs, app) ->
        {:error, "invalid_pack: a pack named #{app} is already registered"}

      backend not in ["live", "fixture", "dead"] ->
        {:error,
         "invalid_pack: pack #{app}'s \"backend\" must be \"live\", \"fixture\" or \"dead\""}

      not (is_list(tools) and tools != []) ->
        {:error, "invalid_pack: pack #{app} declares no tools"}

      length(tools) > @max_tools_per_pack ->
        {:error,
         "pack_too_large: pack #{app} declares #{length(tools)} tools; at most " <>
           "#{@max_tools_per_pack} tools per pack are allowed"}

      true ->
        names = Enum.map(tools, &tool_name/1)

        cond do
          Enum.any?(tools, &(not is_map(&1))) ->
            {:error, "invalid_pack: every tool in pack #{app} must be a map"}

          Enum.any?(names, &(not (is_binary(&1) and &1 != ""))) ->
            {:error, "invalid_pack: every tool in pack #{app} requires a \"name\""}

          length(names) != length(Enum.uniq(names)) ->
            {:error, "invalid_pack: pack #{app} declares a tool name twice"}

          Enum.any?(names, fn name ->
            Enum.any?(state.packs, fn {_app, pack} ->
              Enum.any?(pack.tools, &(&1.name == name))
            end)
          end) ->
            {:error, "invalid_pack: a tool in pack #{app} is already owned by another pack"}

          Enum.any?(names, &(&1 in CosmoHost.KeptTools.tools())) ->
            {:error, "invalid_pack: a tool in pack #{app} collides with the static kept roster"}

          backend != "dead" and
              Enum.any?(tools, &(not valid_handler?(&1["handler"]))) ->
            {:error,
             "invalid_pack: every tool in a #{backend} pack #{app} requires a \"handler\" " <>
               "naming an exported arity-1 function"}

          true ->
            {:ok, normalise_pack(spec)}
        end
    end
  end

  defp validate_pack(_spec, _state), do: {:error, "invalid_pack: a pack spec must be a map"}

  defp tool_name(tool) when is_map(tool), do: tool["name"]
  defp tool_name(_tool), do: nil

  defp valid_handler?({mod, fun}) when is_atom(mod) and is_atom(fun) do
    Code.ensure_loaded?(mod) and function_exported?(mod, fun, 1)
  end

  defp valid_handler?(_other), do: false

  defp summary(pack) do
    %{
      "app" => pack.app,
      "backend" => pack.backend,
      "title" => pack.title,
      "tools" => pack.tools |> Enum.map(& &1.name) |> Enum.sort()
    }
  end

  defp mounted_tool_names(state) do
    state.mounts
    |> Map.keys()
    |> Enum.flat_map(fn app -> Enum.map(state.packs[app].tools, & &1.name) end)
    |> Enum.sort()
  end

  defp live_tools(state) do
    state.mounts
    |> Map.keys()
    |> Enum.map(fn app -> length(state.packs[app].tools) end)
    |> Enum.sum()
  end

  defp mount_records(state) do
    state.mounts
    |> Enum.sort_by(fn {app, _recs} -> app end)
    |> Enum.flat_map(fn {_app, recs} -> recs end)
  end

  defp mounted_pack_for(state, name) do
    Enum.find_value(state.mounts, fn {app, _recs} ->
      pack = state.packs[app]
      if Enum.any?(pack.tools, &(&1.name == name)), do: pack
    end)
  end
end
