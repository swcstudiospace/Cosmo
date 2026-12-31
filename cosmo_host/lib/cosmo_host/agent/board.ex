defmodule CosmoHost.Agent.Board do
  @moduledoc """
  Journal-backed shared claim board scoped to a parent/sibling family.

  A claim is a durable `board_claim` record in the family root's journal with
  an `owner`, `item`, `ttl_ms` and `expires_at`. An unexpired claim blocks
  another owner; an expired claim is ignored and may be reclaimed (the new
  claim records which one it reclaimed). Release appends a `board_release`
  record; history is never rewritten.
  """

  alias CosmoHost.Agent.{Family, Journal, Tools}

  @default_ttl_ms 60_000
  @max_ttl_ms 86_400_000
  @max_item 200

  @doc """
  Claim `item` for `session_id`. Options: `:ttl_ms`, `:root`, `:journal`,
  `:rate_limit`. Returns `{:error, :already_claimed}` while another claim is
  unexpired.
  """
  @spec claim(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def claim(session_id, item, opts \\ []) do
    journal = Keyword.get(opts, :journal, Journal.default())
    root = opts[:root] || Family.root(session_id)
    ttl = ttl_ms(opts)

    with :ok <- check_item(item),
         :ok <- check_ttl(ttl),
         {:ok, records} <- journal.load(root),
         :ok <-
           Family.check_rate(records, session_id, "board_claim", opts, :agent_board_rate_limit) do
      now = Family.now_ms()
      claims = derive(records)
      current = claims[item]

      cond do
        is_map(current) and is_integer(current["expires_at"]) and current["expires_at"] > now ->
          {:error, :already_claimed}

        true ->
          parent = parent_of(session_id)
          depth = depth_of(session_id)

          claim = %{
            "kind" => "board_claim",
            "id" => Family.new_id("claim-"),
            "family" => root,
            "item" => item,
            "owner" => session_id,
            "sender" => session_id,
            "parent_id" => parent,
            "depth" => depth,
            "ttl_ms" => ttl,
            "created_at" => Family.iso(),
            "created_at_ms" => now,
            "expires_at" => now + ttl
          }

          claim =
            if is_map(current), do: Map.put(claim, "reclaimed", current["id"]), else: claim

          with :ok <- Family.append_journal(journal, root, [claim]) do
            {:ok, claim}
          end
      end
    end
  end

  @doc "Alias of `claim/3`."
  @spec add(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def add(session_id, item, opts \\ []), do: claim(session_id, item, opts)

  @doc "The active unexpired claims visible in `session_id`'s family."
  @spec list(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def list(session_id, opts \\ []) do
    journal = Keyword.get(opts, :journal, Journal.default())
    root = opts[:root] || Family.root(session_id)
    now = Family.now_ms()

    with {:ok, records} <- journal.load(root) do
      active =
        records
        |> derive()
        |> Map.values()
        |> Enum.filter(fn claim ->
          claim["family"] == root and is_integer(claim["expires_at"]) and
            claim["expires_at"] > now
        end)
        |> Enum.sort_by(& &1["item"])

      {:ok, active}
    end
  end

  @doc "Alias of `list/2`."
  @spec claims(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def claims(session_id, opts \\ []), do: list(session_id, opts)

  @doc "Release `session_id`'s active claim on `item`."
  @spec release(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def release(session_id, item, opts \\ []) do
    journal = Keyword.get(opts, :journal, Journal.default())
    root = opts[:root] || Family.root(session_id)
    now = Family.now_ms()

    with :ok <- check_item(item),
         {:ok, records} <- journal.load(root) do
      case Map.get(derive(records), item) do
        %{"expires_at" => expires_at} = claim
        when is_integer(expires_at) and expires_at > now ->
          if claim["owner"] == session_id do
            entry = %{
              "kind" => "board_release",
              "family" => root,
              "item" => item,
              "claim_id" => claim["id"],
              "owner" => session_id,
              "sender" => session_id,
              "at" => Family.iso(),
              "at_ms" => now
            }

            with :ok <- Family.append_journal(journal, root, [entry]) do
              {:ok, claim}
            end
          else
            {:error, :not_owner}
          end

        _none ->
          {:error, :not_found}
      end
    end
  end

  @doc "Tool descriptors for the claim board, for a session given them."
  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: "board_claim",
        class: "write",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: ["item"],
        description: "Claim a shared board item for your family, with a TTL.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "item" => %{"type" => "string"},
            "ttl_ms" => %{"type" => "integer", "minimum" => 1}
          },
          "required" => ["item"]
        },
        timeout_ms: 30_000,
        run: &tool_claim/2
      },
      %{
        name: "board_list",
        class: "read",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "List the active claims of your family board.",
        schema: %{"type" => "object", "properties" => %{}},
        timeout_ms: 30_000,
        run: &tool_list/2
      },
      %{
        name: "board_release",
        class: "write",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: ["item"],
        description: "Release your active claim on a board item.",
        schema: %{
          "type" => "object",
          "properties" => %{"item" => %{"type" => "string"}},
          "required" => ["item"]
        },
        timeout_ms: 30_000,
        run: &tool_release/2
      }
    ]
  end

  defp tool_claim(%{"item" => item} = args, context) do
    opts =
      case args["ttl_ms"] do
        ttl when is_integer(ttl) -> [ttl_ms: ttl]
        _other -> []
      end

    case claim(context.session_id, item, opts) do
      {:ok, claim} -> {:ok, Jason.encode!(claim)}
      {:error, reason} -> {:error, "board_claim failed: #{inspect(reason)}"}
    end
  end

  defp tool_claim(_args, _context), do: {:error, "item is required"}

  defp tool_list(_args, context) do
    case list(context.session_id) do
      {:ok, claims} -> {:ok, Jason.encode!(claims)}
      {:error, reason} -> {:error, "board_list failed: #{inspect(reason)}"}
    end
  end

  defp tool_release(%{"item" => item}, context) do
    case release(context.session_id, item) do
      {:ok, claim} -> {:ok, Jason.encode!(claim)}
      {:error, reason} -> {:error, "board_release failed: #{inspect(reason)}"}
    end
  end

  defp tool_release(_args, _context), do: {:error, "item is required"}

  # Latest claim per item, ignoring releases of superseded claims.
  defp derive(records) do
    records
    |> Enum.sort_by(&(&1["seq"] || 0))
    |> Enum.reduce(%{}, fn
      %{"kind" => "board_claim", "item" => item} = claim, acc ->
        Map.put(acc, item, claim)

      %{"kind" => "board_release", "item" => item, "claim_id" => claim_id}, acc ->
        case acc[item] do
          %{"id" => ^claim_id} -> Map.delete(acc, item)
          _other -> acc
        end

      _entry, acc ->
        acc
    end)
  end

  defp check_item(item) when is_binary(item) do
    if String.valid?(item) and String.trim(item) != "" and byte_size(item) <= @max_item,
      do: :ok,
      else: {:error, :invalid_item}
  end

  defp check_item(_item), do: {:error, :invalid_item}

  defp ttl_ms(opts) do
    opts[:ttl_ms] ||
      Application.get_env(:cosmo_host, :agent_board_claim_ttl_ms, @default_ttl_ms)
  end

  defp check_ttl(ttl) when is_integer(ttl) and ttl > 0 and ttl <= @max_ttl_ms, do: :ok
  defp check_ttl(_ttl), do: {:error, :invalid_ttl}

  defp parent_of(session_id) do
    case safe_status(session_id) do
      {:ok, %{"parent" => parent}} -> parent
      _other -> nil
    end
  end

  defp depth_of(session_id) do
    case safe_status(session_id) do
      {:ok, %{"depth" => depth}} when is_integer(depth) -> depth
      _other -> 0
    end
  end

  defp safe_status(id) do
    CosmoHost.Agent.status(id)
  catch
    :exit, _reason -> {:error, :unavailable}
  end
end
