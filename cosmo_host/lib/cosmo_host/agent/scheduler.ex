defmodule CosmoHost.Agent.Scheduler.Store do
  @moduledoc """
  Keyed records of the engine's between-turn processes (schedules, goals):
  receipts in the continuum ledger when it is enabled, else files. A put
  replaces the record under its key.
  """

  alias CosmoHost.Continuum.Ledger

  @callback put(collection :: String.t(), key :: String.t(), map()) :: :ok | {:error, term()}
  @callback all(collection :: String.t()) :: {:ok, [map()]} | {:error, term()}

  @doc "The configured store, else the ledger when it is enabled, else files."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_store) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.File)
  end

  @doc "Remove the record under `key`."
  @spec delete(module(), String.t(), String.t()) :: :ok | {:error, term()}
  def delete(store, collection, key), do: store.put(collection, key, %{"deleted" => true})
end

defmodule CosmoHost.Agent.Scheduler.Store.Memory do
  @moduledoc false

  @behaviour CosmoHost.Agent.Scheduler.Store

  use Agent

  def start_link(_arg), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @impl true
  def put(collection, key, value),
    do: Agent.update(__MODULE__, &Map.put(&1, {collection, key}, value))

  @impl true
  def all(collection) do
    records =
      Agent.get(__MODULE__, fn map ->
        for {{^collection, _key}, value} <- map, value["deleted"] != true, do: value
      end)

    {:ok, records}
  end
end

defmodule CosmoHost.Agent.Scheduler.Store.File do
  @moduledoc """
  One JSON file per record under `config :cosmo_host, :agent_store_dir`
  (default `~/.omega-host/store`), replaced by rename once it is on disk.
  """

  @behaviour CosmoHost.Agent.Scheduler.Store

  require Logger

  @impl true
  def put(collection, key, %{"deleted" => true}) do
    case File.rm(path(collection, key)) do
      {:error, :enoent} -> :ok
      result -> result
    end
  end

  def put(collection, key, value) do
    path = path(collection, key)
    draft = path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.chmod(Path.dirname(path), 0o700),
         :ok <- write(draft, Jason.encode!(value)),
         :ok <- File.chmod(draft, 0o600) do
      File.rename(draft, path)
    end
  end

  @impl true
  def all(collection) do
    dir = Path.join(root(), collection)

    case File.ls(dir) do
      {:ok, names} ->
        read_all(for(name <- names, String.ends_with?(name, ".json"), do: Path.join(dir, name)))

      {:error, :enoent} ->
        {:ok, []}

      {:error, _} = error ->
        error
    end
  end

  # A damaged record is left where it is: it must not hold back the others.
  defp read_all(paths) do
    Enum.reduce_while(paths, {:ok, []}, fn path, {:ok, records} ->
      case File.read(path) do
        {:ok, bytes} ->
          case Jason.decode(bytes) do
            {:ok, record} ->
              {:cont, {:ok, [record | records]}}

            {:error, _} ->
              Logger.warning("agent store: #{path} is damaged and was skipped")
              {:cont, {:ok, records}}
          end

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp write(path, bytes) do
    case File.open(path, [:write, :raw, :binary], fn io ->
           with :ok <- :file.write(io, bytes), do: :file.sync(io)
         end) do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp path(collection, key),
    do: Path.join([root(), collection, URI.encode_www_form(key) <> ".json"])

  defp root do
    Application.get_env(:cosmo_host, :agent_store_dir) || Path.expand("~/.omega-host/store")
  end
end

defmodule CosmoHost.Agent.Scheduler.Store.Ledger do
  @moduledoc false

  @behaviour CosmoHost.Agent.Scheduler.Store

  alias CosmoHost.Continuum.Ledger

  @tool "agent.store"
  @limit 50_000

  @impl true
  def put(collection, key, value) do
    Ledger.seed_receipt(
      "rcpt-agentstore-" <> collection <> "-" <> key,
      @tool,
      "OK",
      Jason.encode!(value),
      "agent-store/" <> collection
    )
  end

  @impl true
  def all(collection) do
    with {:ok, receipts} <-
           Ledger.receipts_for_correlation("agent-store/" <> collection, @limit) do
      records =
        for %{"tool" => @tool, "detail" => detail} <- receipts,
            value = Jason.decode!(detail),
            value["deleted"] != true,
            do: value

      {:ok, records}
    end
  end
end

defmodule CosmoHost.Agent.Scheduler.Cron do
  @moduledoc """
  Five-field cron expressions (`minute hour day-of-month month day-of-week`)
  with a timezone: UTC/GMT, fixed offsets (`+02:00`) and IANA names read from
  the system zoneinfo database. `next_after/3` returns the next scheduled
  instant strictly after a given UTC millisecond time.
  """

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)
  @days ~w(sun mon tue wed thu fri sat)
  @unix_gregorian_offset 62_167_219_200
  @search_days 366 * 5

  @type cron :: %{
          minutes: MapSet.t(),
          hours: MapSet.t(),
          doms: MapSet.t(),
          months: MapSet.t(),
          dows: MapSet.t(),
          dom_any: boolean(),
          dow_any: boolean()
        }

  @doc "Parse a 5-field cron expression."
  @spec parse(term()) :: {:ok, cron()} | {:error, :invalid_cron}
  def parse(expression) when is_binary(expression) do
    fields = expression |> String.trim() |> String.split(~r/\s+/)

    case fields do
      [minute, hour, dom, month, dow] ->
        with {:ok, minutes} <- parse_field(minute, 0, 59, nil),
             {:ok, hours} <- parse_field(hour, 0, 23, nil),
             {:ok, doms} <- parse_field(dom, 1, 31, nil),
             {:ok, months} <- parse_field(month, 1, 12, {:names, @months, 1}),
             {:ok, dows} <- parse_field(dow, 0, 7, {:names, @days, 0}) do
          dows = Enum.map(dows, fn day -> if day == 7, do: 0, else: day end)

          {:ok,
           %{
             minutes: MapSet.new(minutes),
             hours: MapSet.new(hours),
             doms: MapSet.new(doms),
             months: MapSet.new(months),
             dows: MapSet.new(dows),
             dom_any: String.trim(dom) == "*",
             dow_any: String.trim(dow) == "*"
           }}
        else
          _other -> {:error, :invalid_cron}
        end

      _other ->
        {:error, :invalid_cron}
    end
  end

  def parse(_expression), do: {:error, :invalid_cron}

  @doc "Whether `timezone` resolves to a usable zone."
  @spec valid_timezone?(term()) :: boolean()
  def valid_timezone?(timezone) do
    match?({:ok, _zone}, timezone(timezone))
  end

  @doc "Resolve a timezone name or fixed offset."
  @spec timezone(term()) :: {:ok, map()} | {:error, :invalid_timezone}
  def timezone(nil), do: {:ok, %{offset: 0}}
  def timezone("UTC"), do: {:ok, %{offset: 0}}
  def timezone("Etc/UTC"), do: {:ok, %{offset: 0}}
  def timezone("GMT"), do: {:ok, %{offset: 0}}
  def timezone("Z"), do: {:ok, %{offset: 0}}

  def timezone(name) when is_binary(name) do
    case Regex.run(~r/\A(?:UTC|GMT)?([+-])(\d{1,2})(?::?(\d{2}))?\z/i, name) do
      [_, sign, hours, minutes] ->
        minutes = if minutes == "", do: "0", else: minutes

        with {h, ""} <- Integer.parse(hours),
             {m, ""} <- Integer.parse(minutes),
             true <- h <= 23 and m <= 59 do
          offset = h * 3600 + m * 60
          offset = if sign == "-", do: -offset, else: offset
          {:ok, %{offset: offset}}
        else
          _other -> {:error, :invalid_timezone}
        end

      [_, sign, hours] ->
        with {h, ""} <- Integer.parse(hours),
             true <- h <= 23 do
          offset = h * 3600
          offset = if sign == "-", do: -offset, else: offset
          {:ok, %{offset: offset}}
        else
          _other -> {:error, :invalid_timezone}
        end

      _other ->
        load_zoneinfo(name)
    end
  end

  def timezone(_name), do: {:error, :invalid_timezone}

  @doc "The next scheduled instant strictly after `from_ms` (epoch ms), or nil."
  @spec next_after(cron() | String.t(), String.t() | nil, integer()) :: integer() | nil
  def next_after(expression, timezone_name, from_ms) when is_binary(expression) do
    case parse(expression) do
      {:ok, cron} -> next_after(cron, timezone_name, from_ms)
      {:error, _reason} -> nil
    end
  end

  def next_after(%{} = cron, timezone_name, from_ms) when is_integer(from_ms) do
    case timezone(timezone_name) do
      {:ok, zone} ->
        offset = offset_at(zone, from_ms)
        local_sec = div(from_ms, 1000) + offset

        {date, _time} =
          :calendar.gregorian_seconds_to_datetime(local_sec + @unix_gregorian_offset)

        find_next(cron, zone, date, from_ms, @search_days)

      {:error, _reason} ->
        nil
    end
  end

  # ------------------------------------------------------------------
  # Cron field parsing

  defp parse_field(field, min, max, names) do
    parts = String.split(field, ",")

    result =
      Enum.reduce_while(parts, {:ok, MapSet.new()}, fn part, {:ok, acc} ->
        case parse_part(String.trim(part), min, max, names) do
          {:ok, values} -> {:cont, {:ok, MapSet.union(acc, MapSet.new(values))}}
          :error -> {:halt, :error}
        end
      end)

    case result do
      {:ok, set} ->
        if MapSet.size(set) == 0, do: :error, else: {:ok, MapSet.to_list(set)}

      :error ->
        :error
    end
  end

  defp parse_part(part, min, max, names) when part != "" do
    case String.split(part, "/", parts: 2) do
      [base] ->
        case parse_bounds(base, min, max, names) do
          {:ok, {start, finish}} -> {:ok, Enum.to_list(start..finish)}
          :error -> :error
        end

      [base, step_str] ->
        case {parse_integer(step_str), parse_step_bounds(base, min, max, names)} do
          {step, {:ok, {start, finish}}} when is_integer(step) and step > 0 ->
            {:ok, Enum.take_every(start..finish, step)}

          _other ->
            :error
        end

      _other ->
        :error
    end
  end

  defp parse_part(_part, _min, _max, _names), do: :error

  defp parse_step_bounds("*", min, max, _names), do: {:ok, {min, max}}

  defp parse_step_bounds(base, min, max, names) do
    if String.contains?(base, "-") do
      parse_bounds(base, min, max, names)
    else
      case parse_value(base, min, max, names) do
        {:ok, value} -> {:ok, {value, max}}
        :error -> :error
      end
    end
  end

  defp parse_bounds("*", min, max, _names), do: {:ok, {min, max}}

  defp parse_bounds(base, min, max, names) do
    if String.contains?(base, "-") do
      case String.split(base, "-", parts: 2) do
        [from, to] ->
          with {:ok, start} <- parse_value(from, min, max, names),
               {:ok, finish} <- parse_value(to, min, max, names),
               true <- start <= finish do
            {:ok, {start, finish}}
          else
            _other -> :error
          end

        _other ->
          :error
      end
    else
      case parse_value(base, min, max, names) do
        {:ok, value} -> {:ok, {value, value}}
        :error -> :error
      end
    end
  end

  defp parse_value(token, min, max, names) do
    value =
      case names do
        {:names, list, offset} ->
          lower = String.downcase(token)

          case Enum.find_index(list, &(&1 == lower)) do
            nil -> parse_integer(token)
            index -> index + offset
          end

        _other ->
          parse_integer(token)
      end

    if is_integer(value) and value >= min and value <= max,
      do: {:ok, value},
      else: :error
  end

  defp parse_integer(token) do
    case Integer.parse(token) do
      {value, ""} -> value
      _other -> nil
    end
  rescue
    _error -> nil
  end

  # ------------------------------------------------------------------
  # Next instant search

  defp find_next(_cron, _zone, _date, _from_ms, remaining) when remaining <= 0, do: nil

  defp find_next(cron, zone, {year, month, day} = date, from_ms, remaining) do
    cond do
      not MapSet.member?(cron.months, month) ->
        find_next(cron, zone, next_date(date), from_ms, remaining - 1)

      not date_matches?(cron, date) ->
        find_next(cron, zone, next_date(date), from_ms, remaining - 1)

      true ->
        case first_time(cron, zone, year, month, day, from_ms) do
          {:ok, instant} -> instant
          :none -> find_next(cron, zone, next_date(date), from_ms, remaining - 1)
        end
    end
  end

  defp first_time(cron, zone, year, month, day, from_ms) do
    hours = cron.hours |> MapSet.to_list() |> Enum.sort()
    minutes = cron.minutes |> MapSet.to_list() |> Enum.sort()

    Enum.find_value(hours, fn hour ->
      Enum.find_value(minutes, fn minute ->
        instant = wall_to_utc_ms(zone, year, month, day, hour, minute)
        if instant > from_ms, do: {:ok, instant}, else: nil
      end)
    end) || :none
  end

  defp date_matches?(cron, {year, month, day}) do
    dom = MapSet.member?(cron.doms, day)

    day_of_week = rem(:calendar.day_of_the_week({year, month, day}), 7)
    dow = MapSet.member?(cron.dows, day_of_week)

    cond do
      cron.dom_any and cron.dow_any -> true
      cron.dom_any -> dow
      cron.dow_any -> dom
      true -> dom or dow
    end
  end

  defp next_date(date) do
    date
    |> :calendar.date_to_gregorian_days()
    |> Kernel.+(1)
    |> :calendar.gregorian_days_to_date()
  end

  defp wall_to_utc_ms(zone, year, month, day, hour, minute) do
    wall_sec =
      :calendar.datetime_to_gregorian_seconds({{year, month, day}, {hour, minute, 0}}) -
        @unix_gregorian_offset

    offset = offset_at(zone, wall_sec * 1000)
    utc_sec = wall_sec - offset
    offset2 = offset_at(zone, utc_sec * 1000)
    utc_sec = if offset2 == offset, do: utc_sec, else: wall_sec - offset2
    utc_sec * 1000
  end

  defp offset_at(%{offset: offset}, _ms), do: offset

  defp offset_at(%{transitions: transitions, default: default}, ms) do
    seconds = div(ms, 1000)

    Enum.reduce_while(transitions, default, fn {at, offset}, acc ->
      if at <= seconds, do: {:cont, offset}, else: {:halt, acc}
    end)
  end

  # ------------------------------------------------------------------
  # TZif (zoneinfo) reader

  defp load_zoneinfo(name) do
    root = Application.get_env(:cosmo_host, :agent_zoneinfo_dir, "/usr/share/zoneinfo")

    safe? =
      is_binary(name) and name != "" and name =~ ~r/\A[A-Za-z0-9_+\-\/]+\z/ and
        not String.contains?(name, "..") and not String.starts_with?(name, "/")

    if safe? do
      case File.read(Path.join(root, name)) do
        {:ok, bytes} -> parse_tzif(bytes)
        {:error, _reason} -> {:error, :invalid_timezone}
      end
    else
      {:error, :invalid_timezone}
    end
  end

  defp parse_tzif(
         <<"TZif", version::binary-size(1), _reserved::binary-size(15), ttisgmt::size(32),
           ttisstd::size(32), leap::size(32), timecnt::size(32), typecnt::size(32),
           charcnt::size(32), rest::binary>>
       )
       when version in ["2", "3", "4"] do
    first_size = timecnt * 4 + timecnt + typecnt * 6 + charcnt + leap * 8 + ttisstd + ttisgmt

    second =
      if byte_size(rest) >= first_size do
        binary_part(rest, first_size, byte_size(rest) - first_size)
      else
        ""
      end

    case second do
      <<"TZif", _version::binary-size(1), _reserved::binary-size(15), _isgmt::size(32),
        _isstd::size(32), _leap::size(32), timecnt2::size(32), typecnt2::size(32),
        charcnt2::size(32), block::binary>> ->
        parse_tzif_block(block, timecnt2, typecnt2, charcnt2, 8)

      _other ->
        parse_tzif_block(rest, timecnt, typecnt, charcnt, 4)
    end
  end

  defp parse_tzif(
         <<"TZif", _version::binary-size(1), _reserved::binary-size(15), _ttisgmt::size(32),
           _ttisstd::size(32), _leap::size(32), timecnt::size(32), typecnt::size(32),
           charcnt::size(32), rest::binary>>
       ) do
    parse_tzif_block(rest, timecnt, typecnt, charcnt, 4)
  end

  defp parse_tzif(_bytes), do: {:error, :invalid_timezone}

  defp parse_tzif_block(block, timecnt, typecnt, charcnt, width) do
    times_size = timecnt * width
    types_size = typecnt * 6

    if typecnt <= 0 or byte_size(block) < times_size + timecnt + types_size + charcnt do
      {:error, :invalid_timezone}
    else
      <<times_bin::binary-size(^times_size), indices::binary-size(^timecnt),
        types_bin::binary-size(^types_size), _chars::binary-size(^charcnt), _rest::binary>> =
        block

      times = decode_times(times_bin, width)
      indices = for <<index::size(8) <- indices>>, do: index

      types =
        for <<offset::signed-integer-size(32), isdst::size(8), _abbr::size(8) <- types_bin>> do
          %{offset: offset, dst: isdst == 1}
        end

      default =
        case Enum.find(types, &(not &1.dst)) do
          %{offset: offset} -> offset
          nil -> (List.first(types) || %{offset: 0}).offset
        end

      transitions =
        Enum.zip(times, indices)
        |> Enum.flat_map(fn {at, index} ->
          case Enum.at(types, index) do
            nil -> []
            type -> [{at, type.offset}]
          end
        end)

      {:ok, %{transitions: transitions, default: default}}
    end
  rescue
    _error -> {:error, :invalid_timezone}
  catch
    _, _ -> {:error, :invalid_timezone}
  end

  defp decode_times(bin, 8), do: for(<<value::signed-integer-size(64) <- bin>>, do: value)
  defp decode_times(bin, 4), do: for(<<value::signed-integer-size(32) <- bin>>, do: value)
end

defmodule CosmoHost.Agent.Scheduler do
  alias CosmoHost.Agent.Scheduler.Cron

  @moduledoc """
  Durable schedules of agent sessions: a heartbeat every `n` milliseconds, or
  once at a UTC time. One timer runs to the next due occurrence.

  An occurrence is identified by its scheduled instant. The schedule is
  persisted as past that instant before the prompt is submitted, so an instant
  fires at most once across restarts. One persisted without a result was cut off
  in between: it is submitted again at load, under the same input key, so the
  session records it once. Instants missed while the scheduler was down or busy
  collapse into one catch-up for the latest of them. Catch-ups that collapse
  missed instants, failed firings, and the pauses and terminal failures they
  lead to are recorded per job in `CosmoHost.Agent.Scheduler.Incidents`.

  Prompts are submitted from tasks, one at a time per session, so a session that
  does not answer holds back only its own schedules. A one-shot that could not be
  submitted is `firing` while it is out, then tried again with backoff; after 5
  tries it is `failed` and can be resumed. A heartbeat that fails 5 times in a
  row is paused.

  A fired prompt is submitted in lane `continuation`, source `runtime`.
  """

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Scheduler.Incidents
  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.Telemetry

  require Logger

  @collection "schedules"
  @min_every_ms 60_000
  @max_per_session 20
  @max_done 10
  @max_prompt 16_000
  @history 20
  @max_sleep_ms 3_600_000
  @retry_ms 5_000
  @max_failures 5
  @submit_retry_ms {30_000, 3_600_000}

  @type spec ::
          {:every, pos_integer()}
          | {:at, DateTime.t()}
          | {:cron, String.t()}
          | {:cron, String.t(), String.t()}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Add a schedule for a session. `{:every, ms}` needs at least a minute
  (`:agent_schedule_min_ms`). `{:cron, expression}` or
  `{:cron, expression, timezone}` takes a 5-field cron expression and a
  timezone (`:timezone` defaults to `"UTC"`); option `:catch_up` is `:latest`
  (default: collapse missed instants into the latest), `:skip` or `:all`.
  Option `:tag` marks schedules the engine owns.
  """
  @spec add(String.t(), spec(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def add(session_id, spec, prompt, opts \\ []) do
    with :ok <- check_prompt(prompt),
         :ok <- check_spec(spec, opts),
         {:ok, _status} <- session(session_id) do
      call({:add, session_id, spec, prompt, opts[:tag], opts})
    end
  end

  @doc "The schedules of one session, or of all with `nil`, oldest first."
  @spec list(String.t() | nil) :: {:ok, [map()]} | {:error, term()}
  def list(session_id \\ nil), do: call({:list, session_id})

  @spec pause(String.t()) :: {:ok, map()} | {:error, term()}
  def pause(id), do: call({:pause, id})

  @doc "A resumed heartbeat continues at its next future instant; a failed one-shot fires now."
  @spec resume(String.t()) :: {:ok, map()} | {:error, term()}
  def resume(id), do: call({:resume, id})

  @spec remove(String.t()) :: :ok | {:error, term()}
  def remove(id), do: call({:remove, id})

  @doc "Remove a session's schedules carrying `tag`."
  @spec remove_tagged(String.t(), String.t()) :: :ok | {:error, term()}
  def remove_tagged(session_id, tag), do: call({:remove_tagged, session_id, tag})

  @doc """
  Schedule one durable wake of a running session at `at` (a UTC DateTime or
  epoch milliseconds). A wake does not submit an input: it calls the session
  with `{:quota_wake, id, instant}` when it is due, so a parked turn resumes.
  At most one active wake per session and `:tag` exists; asking again returns
  the existing schedule instead of adding a duplicate.
  """
  @spec wake(String.t(), DateTime.t() | integer(), keyword()) :: {:ok, map()} | {:error, term()}
  def wake(session_id, at, opts \\ []) do
    at_ms =
      case at do
        %DateTime{} = datetime -> DateTime.to_unix(datetime, :millisecond)
        ms when is_integer(ms) -> ms
        _other -> nil
      end

    if is_integer(at_ms),
      do: call({:wake, session_id, at_ms, opts[:tag]}),
      else: {:error, :invalid_time}
  end

  # A scheduler that is down or busy is an error tuple for the caller, not an exit.
  defp call(request) do
    GenServer.call(__MODULE__, request)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init(_opts) do
    state = %{
      store: Store.default(),
      schedules: %{},
      loaded: false,
      timer: nil,
      # The submits that are out: task ref => {schedule id, instant, session id, task pid}.
      in_flight: %{}
    }

    {:ok, state, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state), do: {:noreply, load(state)}

  @impl true
  def handle_call(_request, _from, %{loaded: false} = state),
    do: {:reply, {:error, :unavailable}, state}

  def handle_call({:add, session_id, spec, prompt, tag, opts}, _from, state) do
    live =
      Enum.count(state.schedules, fn {_id, s} ->
        s["session_id"] == session_id and s["state"] not in ["done", "failed"]
      end)

    if live >= @max_per_session do
      {:reply, {:error, :too_many_schedules}, state}
    else
      schedule = new_schedule(session_id, spec, prompt, tag, opts)

      case save(state, schedule) do
        {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
        {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
      end
    end
  end

  def handle_call({:wake, session_id, at_ms, tag}, _from, state) do
    case existing_wake(state, session_id, tag) do
      %{} = existing ->
        {:reply, {:ok, view(existing)}, state}

      nil ->
        schedule = new_wake_schedule(session_id, at_ms, tag)

        case save(state, schedule) do
          {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
          {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
        end
    end
  end

  def handle_call({:list, session_id}, _from, state) do
    schedules =
      state.schedules
      |> Map.values()
      |> Enum.filter(&(session_id == nil or &1["session_id"] == session_id))
      |> Enum.sort_by(&{&1["created_at"], &1["id"]})
      |> Enum.map(&view/1)

    {:reply, {:ok, schedules}, state}
  end

  def handle_call({:pause, id}, _from, state),
    do: change(state, id, ["active"], &%{&1 | "state" => "paused"})

  def handle_call({:resume, id}, _from, state) do
    change(state, id, ["paused", "failed"], fn schedule ->
      next = future(schedule, now())

      schedule
      |> Map.merge(%{"state" => "active", "next_at" => next, "next_run_at" => next})
      |> Map.put("failures", 0)
    end)
  end

  def handle_call({:remove, id}, _from, state) do
    with true <- is_map_key(state.schedules, id),
         {:ok, state} <- drop(state, id) do
      {:reply, :ok, arm(state)}
    else
      false -> {:reply, {:error, :not_found}, state}
      {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
    end
  end

  def handle_call({:remove_tagged, session_id, tag}, _from, state) do
    ids =
      for {id, %{"session_id" => ^session_id, "tag" => ^tag}} <- state.schedules, do: id

    state =
      Enum.reduce(ids, state, fn id, acc ->
        case drop(acc, id) do
          {:ok, acc} -> acc
          {:error, _} -> acc
        end
      end)

    {:reply, :ok, arm(state)}
  end

  @impl true
  def handle_info(:load, state), do: {:noreply, load(state)}

  def handle_info({:timeout, timer, :due}, %{timer: timer} = state) do
    now = now()

    due =
      for {_id, %{"state" => "active", "next_at" => at} = s} <- state.schedules,
          at <= now,
          do: s

    {state, _busy, failed?} =
      due
      |> Enum.sort_by(& &1["next_at"])
      |> Enum.reduce({%{state | timer: nil}, busy(state), false}, fn schedule, acc ->
        {state, busy, failed?} = acc
        session_id = schedule["session_id"]

        # Behind a submit of its session: it fires when that one has answered.
        if MapSet.member?(busy, session_id) do
          acc
        else
          case claim(state, schedule, now) do
            {:ok, state} -> {state, MapSet.put(busy, session_id), failed?}
            {:skip, state} -> {state, busy, failed?}
            {:error, state} -> {state, busy, true}
          end
        end
      end)

    {:noreply, state |> dispatch() |> arm(if(failed?, do: @retry_ms, else: 0))}
  end

  def handle_info({ref, result}, %{in_flight: in_flight} = state)
      when is_map_key(in_flight, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, answered(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{in_flight: in_flight} = state)
      when is_map_key(in_flight, ref),
      do: {:noreply, answered(state, ref, {:error, :session_unavailable})}

  def handle_info(_stale, state), do: {:noreply, state}

  # ------------------------------------------------------------------

  defp load(state) do
    case state.store.all(@collection) do
      {:ok, records} ->
        schedules = Map.new(records, &{&1["id"], &1})
        %{state | loaded: true, schedules: schedules} |> dispatch() |> arm()

      {:error, reason} ->
        Logger.warning("agent scheduler: store unavailable: #{inspect(reason)}")
        Process.send_after(self(), :load, @retry_ms)
        state
    end
  end

  # The claim is durable before the prompt goes out.
  defp claim(state, %{"next_at" => at} = schedule, now) do
    case schedule do
      %{"cron" => expression} when is_binary(expression) ->
        claim_cron(state, schedule, at, now)

      %{"every_ms" => every} when is_integer(every) ->
        missed = div(now - at, every)
        instant = at + missed * every
        next = instant + every
        claim_occurrence(state, schedule, instant, now, missed, next, "active")

      # A retried one-shot keeps its first instant, and so its input key.
      _once ->
        claim_occurrence(state, schedule, schedule["retry_of"] || at, now, 0, nil, "firing")
    end
  end

  defp claim_occurrence(state, schedule, instant, now, missed, next, status) do
    occurrence = %{
      "instant" => instant,
      "fired_at" => now,
      "missed" => missed,
      "key" => "#{schedule["id"]}@#{instant}",
      "claimed_at" => now
    }

    earlier = Enum.reject(schedule["occurrences"] || [], &(&1["instant"] == instant))

    claimed =
      Map.merge(schedule, %{
        "next_at" => next,
        "next_run_at" => next,
        "state" => status,
        "occurrences" => Enum.take([occurrence | earlier], @history)
      })

    case save(state, claimed) do
      {:ok, state} ->
        if missed > 0 do
          Incidents.note(state.store, schedule, "missed_catch_up",
            missed: missed,
            detail: "#{missed} due occurrence(s) collapsed into one catch-up firing"
          )
        end

        {:ok, state}

      {:error, reason} ->
        Logger.warning("agent scheduler: cannot claim #{schedule["id"]}: #{inspect(reason)}")
        {:error, state}
    end
  end

  defp claim_cron(state, schedule, at, now) do
    expression = schedule["cron"]
    timezone = schedule["timezone"] || "UTC"
    catch_up = schedule["catch_up"] || "latest"

    case catch_up do
      "skip" ->
        next = Cron.next_after(expression, timezone, at)

        if now > at + 60_000 or (is_integer(next) and next <= now) do
          future = Cron.next_after(expression, timezone, now) || next || now + 60_000

          skipped =
            Map.merge(schedule, %{
              "next_at" => future,
              "next_run_at" => future,
              "state" => "active"
            })

          case save(state, skipped) do
            {:ok, state} ->
              {:skip, state}

            {:error, reason} ->
              Logger.warning(
                "agent scheduler: cannot claim #{schedule["id"]}: #{inspect(reason)}"
              )

              {:error, state}
          end
        else
          claim_occurrence(state, schedule, at, now, 0, next, "active")
        end

      "all" ->
        next = Cron.next_after(expression, timezone, at)
        claim_occurrence(state, schedule, at, now, 0, next, "active")

      _latest ->
        {instant, missed} = latest_due(expression, timezone, at, now, at, 0)
        next = Cron.next_after(expression, timezone, now) || instant + 60_000
        claim_occurrence(state, schedule, instant, now, missed, next, "active")
    end
  end

  defp latest_due(expression, timezone, at, now, current, missed) do
    case Cron.next_after(expression, timezone, current) do
      next when is_integer(next) and next <= now ->
        latest_due(expression, timezone, at, now, next, missed + 1)

      _other ->
        {current, missed}
    end
  end

  # An occurrence without a result has still to be submitted.
  defp unsent?(%{"occurrences" => [latest | _]}), do: not is_map_key(latest, "result")
  defp unsent?(_schedule), do: false

  # The sessions with a submit out or waiting.
  defp busy(state) do
    out = for {_ref, {_id, _instant, session_id, _pid}} <- state.in_flight, do: session_id
    waiting = for {_id, s} <- state.schedules, unsent?(s), do: s["session_id"]
    MapSet.new(out ++ waiting)
  end

  # Start the waiting submits, one per session at a time.
  defp dispatch(state) do
    out = MapSet.new(state.in_flight, fn {_ref, {_id, _instant, session_id, _}} -> session_id end)

    {state, _out} =
      state.schedules
      |> Map.values()
      |> Enum.filter(&unsent?/1)
      |> Enum.sort_by(&hd(&1["occurrences"])["instant"])
      |> Enum.reduce({state, out}, fn schedule, {state, out} ->
        %{"id" => id, "session_id" => session_id, "occurrences" => [latest | _]} = schedule

        if MapSet.member?(out, session_id) do
          {state, out}
        else
          task =
            Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
              submit(schedule)
            end)

          entry = {id, latest["instant"], session_id, task.pid}
          {put_in(state.in_flight[task.ref], entry), MapSet.put(out, session_id)}
        end
      end)

    state
  end

  # The answer is noted on the schedule as it is now; a removed one is forgotten.
  defp answered(state, ref, result) do
    {{id, instant, _session_id, _pid}, in_flight} = Map.pop(state.in_flight, ref)
    state = %{state | in_flight: in_flight}

    state =
      case state.schedules do
        %{^id => %{"occurrences" => [%{"instant" => ^instant} | _]} = schedule} ->
          state |> record_result(schedule, result) |> prune(schedule["session_id"])

        _ ->
          state
      end

    state |> dispatch() |> arm()
  end

  defp submit(%{"wake" => true} = schedule), do: wake_session(schedule)

  # A heartbeat or cron does not pile up behind an input still queued.
  defp submit(%{"every_ms" => every} = schedule) when is_integer(every) do
    submit_recurring(schedule)
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp submit(%{"cron" => expression} = schedule) when is_binary(expression) do
    submit_recurring(schedule)
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp submit(schedule), do: send_prompt(schedule)

  defp submit_recurring(%{"session_id" => session_id} = schedule) do
    case Agent.status(session_id) do
      {:ok, %{"queued" => queued}} when queued > 0 -> {:error, :input_queued}
      _ -> send_prompt(schedule)
    end
  end

  defp wake_session(%{"session_id" => session_id} = schedule) do
    %{"id" => id, "occurrences" => [%{"instant" => instant} | _]} = schedule

    pid =
      case Agent.whereis(session_id) do
        nil ->
          case Agent.revive(session_id) do
            {:ok, pid} -> pid
            _other -> nil
          end

        pid ->
          pid
      end

    if pid do
      try do
        GenServer.call(pid, {:quota_wake, id, instant}, 5_000)
      catch
        :exit, _reason -> {:error, :session_unavailable}
      end
    else
      {:error, :session_unavailable}
    end
  end

  defp send_prompt(%{"session_id" => session_id, "prompt" => prompt} = schedule) do
    %{"id" => id, "occurrences" => [%{"instant" => instant} | _]} = schedule

    notice = %{
      "type" => "scheduler",
      "content" => prompt,
      "lane" => "continuation",
      "source" => "runtime",
      "key" => "#{id}@#{instant}"
    }

    case Agent.inbox_notice(session_id, notice) do
      {:ok, _input} -> :ok
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, _reason -> {:error, :session_unavailable}
  end

  defp record_result(state, %{"occurrences" => [latest | rest]} = schedule, result) do
    {text, schedule} = outcome(schedule, latest["instant"], result)
    note_incident(state, schedule, result)
    schedule = Map.put(schedule, "occurrences", [Map.put(latest, "result", text) | rest])

    case save(state, schedule) do
      {:ok, state} ->
        state

      # The claim is stored; the outcome note goes with the next write.
      {:error, reason} ->
        detail = "result of #{schedule["id"]} not stored: #{inspect(reason)}"
        correlation = "agent/" <> schedule["session_id"]
        Telemetry.record_later("agent.store", "refused", detail, correlation)
        put_in(state.schedules[schedule["id"]], schedule)
    end
  end

  # Per-job incident records (A-10): a failed firing, and the pause or
  # terminal failure it leads to, are durable records, not just a
  # counter on the schedule. `:input_queued` is a skip, not a failure.
  defp note_incident(_state, _schedule, :ok), do: :ok
  defp note_incident(_state, _schedule, {:error, :input_queued}), do: :ok

  defp note_incident(state, schedule, {:error, reason}) do
    failures = Map.get(schedule, "failures", 0)

    Incidents.note(state.store, schedule, "failure",
      detail: describe(reason),
      failures: failures
    )

    cond do
      schedule["state"] == "paused" ->
        Incidents.note(state.store, schedule, "paused",
          detail: "paused after #{failures} failure(s) in a row: #{describe(reason)}",
          failures: failures
        )

      schedule["state"] == "failed" ->
        Incidents.note(state.store, schedule, "failed",
          detail: "failed after #{failures} failure(s): #{describe(reason)}",
          failures: failures
        )

      true ->
        :ok
    end
  end

  defp outcome(%{"wake" => true} = schedule, _instant, :ok), do: {"woke", succeeded(schedule)}

  defp outcome(%{"cron" => expression} = schedule, _instant, :ok) when is_binary(expression),
    do: {"submitted", succeeded(schedule)}

  defp outcome(%{"every_ms" => every} = schedule, _instant, :ok) when is_integer(every),
    do: {"submitted", succeeded(schedule)}

  defp outcome(schedule, _instant, :ok), do: {"submitted", succeeded(schedule)}

  defp outcome(schedule, _instant, {:error, :input_queued}),
    do: {"skipped: input already queued", schedule}

  defp outcome(%{"every_ms" => every} = schedule, _instant, {:error, reason})
       when is_integer(every) do
    recurring_failure(schedule, reason)
  end

  defp outcome(%{"cron" => expression} = schedule, _instant, {:error, reason})
       when is_binary(expression) do
    recurring_failure(schedule, reason)
  end

  # A session that is gone will not answer a retry either.
  defp outcome(schedule, instant, {:error, reason}) do
    failures = Map.get(schedule, "failures", 0) + 1
    note_failure(schedule, reason, failures)
    schedule = Map.merge(schedule, %{"failures" => failures, "retry_of" => instant})

    schedule =
      if reason == :not_found or failures >= @max_failures do
        Map.merge(schedule, %{"state" => "failed", "next_at" => nil, "next_run_at" => nil})
      else
        next = now() + retry_delay(failures)

        Map.merge(schedule, %{"state" => "active", "next_at" => next, "next_run_at" => next})
      end

    {"failed: " <> describe(reason), schedule}
  end

  defp recurring_failure(schedule, reason) do
    failures = Map.get(schedule, "failures", 0) + 1
    note_failure(schedule, reason, failures)
    schedule = Map.put(schedule, "failures", failures)

    schedule =
      if schedule["state"] == "active" and (reason == :not_found or failures >= @max_failures),
        do: %{schedule | "state" => "paused"},
        else: schedule

    {"failed: " <> describe(reason), schedule}
  end

  defp succeeded(%{"cron" => expression} = schedule) when is_binary(expression),
    do: Map.put(schedule, "failures", 0)

  defp succeeded(%{"every_ms" => every} = schedule) when is_integer(every),
    do: Map.put(schedule, "failures", 0)

  defp succeeded(schedule),
    do: Map.merge(schedule, %{"state" => "done", "next_at" => nil, "next_run_at" => nil})

  defp describe(:not_found), do: "not_found"
  defp describe(reason), do: inspect(reason)

  defp note_failure(schedule, reason, failures) do
    detail = "#{schedule["id"]} failed (#{failures} in a row): #{inspect(reason)}"
    Telemetry.record_later("agent.schedule", "failed", detail, "agent/" <> schedule["session_id"])
  end

  defp retry_delay(failures) do
    {first, longest} =
      Application.get_env(:cosmo_host, :agent_schedule_retry_ms, @submit_retry_ms)

    min(first * Integer.pow(4, failures - 1), longest)
  end

  # Fired and failed one-shots are kept for reading, a few per session: failed
  # ones first, as they can be resumed, then the most recently fired.
  defp prune(state, session_id) do
    state.schedules
    |> Map.values()
    |> Enum.filter(&(&1["session_id"] == session_id and &1["state"] in ["done", "failed"]))
    |> Enum.sort_by(&{&1["state"] == "failed", last_fired(&1)}, :desc)
    |> Enum.drop(@max_done)
    |> Enum.reduce(state, fn schedule, acc ->
      case drop(acc, schedule["id"]) do
        {:ok, acc} -> acc
        {:error, _} -> acc
      end
    end)
  end

  defp last_fired(%{"occurrences" => [%{"fired_at" => at} | _]}), do: at
  defp last_fired(%{"created_at" => at}), do: at

  defp change(state, id, from, fun) do
    case state.schedules do
      %{^id => %{"state" => current} = schedule} ->
        if current in from do
          schedule = fun.(schedule)

          case save(state, schedule) do
            {:ok, state} -> {:reply, {:ok, view(schedule)}, arm(state)}
            {:error, reason} -> {:reply, {:error, {:store, reason}}, state}
          end
        else
          {:reply, {:error, :invalid_state}, state}
        end

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  defp save(state, %{"id" => id} = schedule) do
    with :ok <- state.store.put(@collection, id, schedule),
         do: {:ok, put_in(state.schedules[id], schedule)}
  end

  defp drop(state, id) do
    with :ok <- Store.delete(state.store, @collection, id),
         do: {:ok, %{state | schedules: Map.delete(state.schedules, id)}}
  end

  defp arm(state, at_least \\ 0) do
    if state.timer, do: :erlang.cancel_timer(state.timer)

    busy = busy(state)

    instants =
      for {_id, %{"state" => "active", "next_at" => at} = s} <- state.schedules,
          not MapSet.member?(busy, s["session_id"]),
          do: at

    case instants do
      [] ->
        %{state | timer: nil}

      _ ->
        delay = (Enum.min(instants) - now()) |> max(at_least) |> min(@max_sleep_ms)
        %{state | timer: :erlang.start_timer(delay, self(), :due)}
    end
  end

  defp existing_wake(state, session_id, tag) do
    Enum.find_value(state.schedules, fn
      {_id,
       %{
         "session_id" => ^session_id,
         "wake" => true,
         "tag" => ^tag,
         "state" => state
       } = schedule}
      when state in ["active", "firing"] ->
        schedule

      _other ->
        nil
    end)
  end

  defp new_wake_schedule(session_id, at_ms, tag) do
    %{
      "id" => "sch-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)),
      "session_id" => session_id,
      "every_ms" => nil,
      "next_at" => at_ms,
      "next_run_at" => at_ms,
      "prompt" => nil,
      "wake" => true,
      "tag" => tag,
      "state" => "active",
      "occurrences" => [],
      "created_at" => now()
    }
  end

  defp new_schedule(session_id, spec, prompt, tag, opts) do
    now = now()

    {every, cron, timezone, catch_up, next} =
      case spec do
        {:every, ms} ->
          {ms, nil, nil, nil, now + ms}

        {:at, at} ->
          {nil, nil, nil, nil, DateTime.to_unix(at, :millisecond)}

        {:cron, expression} ->
          timezone = opts[:timezone] || "UTC"
          next = Cron.next_after(expression, timezone, now) || now + 60_000
          {nil, expression, timezone, catch_up_opt(opts), next}

        {:cron, expression, timezone} ->
          next = Cron.next_after(expression, timezone, now) || now + 60_000
          {nil, expression, timezone, catch_up_opt(opts), next}
      end

    %{
      "id" => "sch-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)),
      "session_id" => session_id,
      "every_ms" => every,
      "cron" => cron,
      "timezone" => timezone,
      "catch_up" => catch_up,
      "next_at" => next,
      "next_run_at" => next,
      "prompt" => prompt,
      "tag" => tag,
      "state" => "active",
      "occurrences" => [],
      "created_at" => now
    }
  end

  # The first instant of the heartbeat's grid after `now`; a one-shot keeps its
  # time, and a failed one has none left.
  defp future(%{"every_ms" => every, "next_at" => at}, now)
       when is_integer(every) and at <= now,
       do: at + (div(now - at, every) + 1) * every

  defp future(%{"cron" => expression} = schedule, now) when is_binary(expression) do
    at = schedule["next_at"]
    timezone = schedule["timezone"] || "UTC"

    if is_integer(at) and at > now,
      do: at,
      else: Cron.next_after(expression, timezone, now) || now + 60_000
  end

  defp future(%{"next_at" => nil}, now), do: now
  defp future(%{"next_at" => at}, _now), do: at

  defp view(schedule) do
    kind =
      cond do
        schedule["wake"] == true -> "wake"
        is_binary(schedule["cron"]) -> "cron"
        schedule["every_ms"] -> "every"
        true -> "once"
      end

    %{
      "id" => schedule["id"],
      "session_id" => schedule["session_id"],
      "kind" => kind,
      "every_seconds" => schedule["every_ms"] && div(schedule["every_ms"], 1000),
      "cron" => schedule["cron"],
      "timezone" => schedule["timezone"],
      "catch_up" => schedule["catch_up"],
      "next_at" => iso(schedule["next_at"]),
      "next_run_at" => iso(schedule["next_run_at"] || schedule["next_at"]),
      "prompt" => schedule["prompt"],
      "wake" => schedule["wake"] == true,
      "tag" => schedule["tag"],
      "state" => schedule["state"],
      "occurrences" =>
        Enum.map(schedule["occurrences"], fn o ->
          %{o | "instant" => iso(o["instant"]), "fired_at" => iso(o["fired_at"])}
        end)
    }
  end

  defp iso(nil), do: nil
  defp iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp now, do: System.os_time(:millisecond)

  defp session(session_id) do
    case Agent.status(session_id) do
      {:ok, %{"state" => state} = status} when state != "unreadable" -> {:ok, status}
      _ -> {:error, :unknown_session}
    end
  end

  defp check_prompt(prompt) when is_binary(prompt) do
    if String.valid?(prompt) and String.trim(prompt) != "" and byte_size(prompt) <= @max_prompt,
      do: :ok,
      else: {:error, :invalid_prompt}
  end

  defp check_prompt(_prompt), do: {:error, :invalid_prompt}

  defp check_spec({:every, ms}, _opts) when is_integer(ms) do
    if ms >= Application.get_env(:cosmo_host, :agent_schedule_min_ms, @min_every_ms),
      do: :ok,
      else: {:error, :invalid_interval}
  end

  defp check_spec({:at, %DateTime{utc_offset: 0, std_offset: 0}}, _opts), do: :ok
  defp check_spec({:at, _}, _opts), do: {:error, :invalid_time}

  defp check_spec({:cron, expression}, opts),
    do: check_spec({:cron, expression, opts[:timezone] || "UTC"}, opts)

  defp check_spec({:cron, expression, timezone}, opts) do
    with {:ok, _cron} <- Cron.parse(expression),
         true <- is_binary(timezone) and Cron.valid_timezone?(timezone),
         :ok <- check_catch_up(opts[:catch_up]) do
      :ok
    else
      {:error, :invalid_cron} -> {:error, :invalid_cron}
      {:error, :invalid_catch_up} -> {:error, :invalid_catch_up}
      _other -> {:error, :invalid_timezone}
    end
  end

  defp check_spec(_spec, _opts), do: {:error, :invalid_interval}

  defp check_catch_up(nil), do: :ok

  defp check_catch_up(value) when value in [:latest, :skip, :all, "latest", "skip", "all"],
    do: :ok

  defp check_catch_up(_value), do: {:error, :invalid_catch_up}

  defp catch_up_opt(opts) do
    case opts[:catch_up] do
      nil -> "latest"
      value when is_atom(value) -> Atom.to_string(value)
      value when is_binary(value) -> value
    end
  end
end
