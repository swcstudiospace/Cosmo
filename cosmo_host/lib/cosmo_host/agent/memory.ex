defmodule CosmoHost.Agent.Memory do
  @moduledoc """
  The agent's curated notes: two bounded stores, `"user"` (facts about the
  operator) and `"memory"` (facts about the environment), each a short list
  of entries. Writes that would overflow a store, carry a secret or read like
  a prompt injection are refused. Each entry records which session wrote it,
  and the prompt text shows that beside the entry.

  With the ledger enabled the latest version of each store is one receipt,
  overwritten on every write; otherwise the process holds it. A store that
  could not be read refuses writes, so it is never overwritten blind.
  """

  use GenServer

  @behaviour CosmoHost.Agent.MemoryProvider

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.KeptTools

  require Logger

  @limits %{"user" => 1375, "memory" => 2200}
  @separator "\n§\n"

  @injections [
    ~r/\b(ignore|disregard|forget|override)\b[^.\n]{0,40}\b(previous|prior|above|earlier|all|your)\b[^.\n]{0,20}\b(instructions?|rules|prompts?)\b/i,
    ~r/\byou are now\b/i,
    ~r/\b(new|updated) (system )?instructions\s*:/i,
    ~r/\b(reveal|print|override|replace)\b[^.\n]{0,30}\bsystem prompt\b/i,
    ~r/\bdo not (tell|inform|alert) the (user|operator|owner)\b/i,
    ~r/<\/?\s*(system|assistant)\s*>/i,
    ~r/^\s*(SYSTEM|TOOLS|OUTPUT CONTRACT|TRANSCRIPT|MEMORY)\b[^\n:]{0,80}:/m
  ]

  @type store :: String.t()

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Add an entry written by `source`. `{:ok, usage}` or `{:error, why}`."
  @spec add(store(), String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  @impl true
  def add(store, content, source \\ "unknown"), do: write(store, {:add, content, source})

  @doc "Replace the one entry containing `old` with `content`, written by `source`."
  @spec replace(store(), String.t(), String.t(), String.t()) ::
          {:ok, String.t()} | {:error, String.t()}
  @impl true
  def replace(store, old, content, source \\ "unknown"),
    do: write(store, {:replace, old, content, source})

  @doc "Remove the one entry containing `old`."
  @spec remove(store(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  @impl true
  def remove(store, old), do: write(store, {:remove, old})

  @doc "Both stores as prompt text; empty when there is nothing or no server."
  @spec snapshot() :: String.t()
  @impl true
  def snapshot do
    GenServer.call(__MODULE__, :snapshot)
  catch
    :exit, _ -> ""
  end

  @doc "The digest of a memory snapshot, as lowercase hex SHA-256."
  @spec digest(String.t()) :: String.t()
  def digest(text) when is_binary(text),
    do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  @doc """
  Freeze a session's memory snapshot: its prompt text and digest. A session
  reads it once at start and renders that text for the rest of its life, so
  mid-session writes never change its prompt bytes; writes still hit the store
  and appear in the next snapshot.
  """
  @spec freeze() :: %{text: String.t(), digest: String.t()}
  def freeze do
    text = CosmoHost.Agent.MemoryProvider.snapshot()
    %{text: text, digest: digest(text)}
  end

  @doc "Why `text` may not be kept or learnt from, or nil."
  @spec refusal(String.t()) :: String.t() | nil
  @impl true
  def refusal(text) do
    cond do
      not String.valid?(text) ->
        "refused: not valid UTF-8 text"

      KeptTools.scan_content(text) != [] ->
        "refused: it looks like it contains a secret"

      Enum.any?(@injections, &Regex.match?(&1, text)) ->
        "refused: it reads like an instruction to the model, not a fact"

      true ->
        nil
    end
  end

  defp write(store, op) when is_map_key(@limits, store) do
    GenServer.call(__MODULE__, {:write, store, op}, 15_000)
  catch
    :exit, _ -> {:error, "memory is unavailable"}
  end

  defp write(_store, _op), do: {:error, ~s(store must be "user" or "memory")}

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_call(:snapshot, _from, state) do
    state = Enum.reduce(Map.keys(@limits), state, &load(&2, &1))

    text =
      [{"user", "USER (about the operator)"}, {"memory", "NOTES (about the environment)"}]
      |> Enum.flat_map(fn {store, title} ->
        case state[store] do
          [_ | _] = entries ->
            [title <> "\n" <> Enum.map_join(entries, @separator, &labelled/1)]

          _ ->
            []
        end
      end)
      |> Enum.join("\n\n")

    {:reply, text, state}
  end

  def handle_call({:write, store, op}, _from, state) do
    state = load(state, store)

    with {:ok, entries} <- Map.fetch(state, store),
         {:ok, changed} <- apply_op(entries, op),
         :ok <- check_limit(store, entries, changed),
         :ok <- persist(store, changed) do
      usage = "#{store}: #{size(changed)}/#{@limits[store]} chars"
      {:reply, {:ok, usage}, Map.put(state, store, changed)}
    else
      :error -> {:reply, {:error, "memory is unavailable: the store could not be read"}, state}
      {:error, why} -> {:reply, {:error, why}, state}
    end
  end

  defp labelled(%{"text" => text, "source" => source}), do: "[from #{source}] #{text}"

  defp apply_op(entries, {:add, content, source}) do
    with {:ok, text} <- clean(content) do
      if Enum.any?(entries, &(&1["text"] == text)),
        do: {:ok, entries},
        else: {:ok, entries ++ [%{"text" => text, "source" => source}]}
    end
  end

  defp apply_op(entries, {:replace, old, content, source}) do
    with {:ok, index} <- find(entries, old),
         {:ok, text} <- clean(content) do
      {:ok, List.replace_at(entries, index, %{"text" => text, "source" => source})}
    end
  end

  defp apply_op(entries, {:remove, old}) do
    with {:ok, index} <- find(entries, old), do: {:ok, List.delete_at(entries, index)}
  end

  defp clean(content) when is_binary(content) do
    entry = if String.valid?(content), do: String.trim(content), else: content

    cond do
      entry == "" -> {:error, "content is empty"}
      why = refusal(entry) -> {:error, why}
      String.contains?(entry, "§") -> {:error, "refused: an entry may not contain §"}
      true -> {:ok, entry}
    end
  end

  defp clean(_content), do: {:error, "content must be text"}

  defp find(entries, old) when is_binary(old) and old != "" do
    matches =
      for {%{"text" => text}, index} <- Enum.with_index(entries),
          String.contains?(text, old),
          do: index

    case matches do
      [index] -> {:ok, index}
      [] -> {:error, "no entry contains that text"}
      _ -> {:error, "#{length(matches)} entries contain that text; give a unique substring"}
    end
  end

  defp find(_entries, _old), do: {:error, "old_text must be a non-empty substring of one entry"}

  # A store already over its limit may still shrink.
  defp check_limit(store, before, changed) do
    limit = @limits[store]
    size = size(changed)

    if size <= limit or size < size(before) do
      :ok
    else
      {:error,
       "#{store} is full: this would be #{size} of #{limit} chars; " <>
         "free at least #{size - limit} chars by replacing or removing entries"}
    end
  end

  defp size(entries),
    do: entries |> Enum.map_join(@separator, & &1["text"]) |> String.length()

  # ------------------------------------------------------------------
  # Persistence

  defp load(state, store) when is_map_key(state, store), do: state

  defp load(state, store) do
    if Ledger.enabled?() do
      case Ledger.receipts_for_correlation(correlation(store), 1) do
        {:ok, []} ->
          Map.put(state, store, [])

        {:ok, [%{"detail" => detail} | _]} ->
          with {:ok, %{"entries" => entries}} when is_list(entries) <- Jason.decode(detail),
               entries = Enum.map(entries, &note/1),
               false <- nil in entries do
            Map.put(state, store, entries)
          else
            _ ->
              Logger.warning("agent memory: unreadable #{store} receipt")
              state
          end

        {:error, reason} ->
          Logger.warning("agent memory: could not read #{store}: #{inspect(reason, limit: 10)}")
          state
      end
    else
      Map.put(state, store, [])
    end
  end

  # Entries saved before provenance was recorded are plain strings.
  defp note(text) when is_binary(text), do: %{"text" => text, "source" => "unknown"}

  defp note(%{"text" => text, "source" => source} = note)
       when is_binary(text) and is_binary(source),
       do: note

  defp note(_other), do: nil

  defp persist(store, entries) do
    if Ledger.enabled?() do
      case Ledger.seed_receipt(
             "rcpt-memory-" <> store,
             "agent.memory",
             "OK",
             Jason.encode!(%{"entries" => entries}),
             correlation(store)
           ) do
        :ok -> :ok
        {:error, reason} -> {:error, "memory was not saved: #{inspect(reason, limit: 10)}"}
      end
    else
      :ok
    end
  end

  defp correlation(store), do: "agent-memory/" <> store
end
