defmodule CosmoHost.Board.Chain do
  @moduledoc """
  A task's tamper-evident audit chain, in the console's construction
  (actions.ts). Fields are joined by US, checkpoint records by RS;
  createdAt is epoch milliseconds; null fields encode as "".
  """

  @doc "Recompute a task's chain verdict; `entries` are its rows in id order."
  @spec verify(map(), [map()]) :: {:ok, map()} | {:error, term()}
  def verify(task, entries) do
    genesis_id = task.chain_genesis_entry_id

    genesis =
      case genesis_id do
        nil -> Enum.find(entries, &(&1.kind == "chain_genesis"))
        id -> Enum.find(entries, &(&1.id == id))
      end

    cond do
      # The task declares a genesis entry that is not in the stored
      # thread (truncated/tampered import): a failure, not "no-chain".
      genesis_id != nil and is_nil(genesis) ->
        {:ok, verdict("head-mismatch", 0, genesis_id, genesis_id, task.chain_head_hash)}

      is_nil(genesis) and chain_declared?(task) ->
        {:ok, verdict("head-mismatch", 0, nil, nil, task.chain_head_hash)}

      is_nil(genesis) ->
        {:ok, verdict("no-chain", 0, nil, nil, task.chain_head_hash)}

      not (is_binary(genesis.entry_hash) and is_binary(genesis.prev_hash)) ->
        {:ok, verdict("head-mismatch", 0, genesis.id, genesis.id, task.chain_head_hash)}

      true ->
        verify_from(task, entries, genesis)
    end
  end

  defp chain_declared?(task) do
    task.chain_head_hash != nil or task.chain_head_entry_id != nil or
      task.chain_checkpoint != nil
  end

  defp verify_from(task, entries, genesis) do
    {pre, chained} = Enum.split_with(entries, &(&1.id < genesis.id))
    fail = fn reason, at -> {:ok, verdict(reason, 0, genesis.id, at, task.chain_head_hash)} end

    cond do
      task.chain_genesis_entry_id != genesis.id or task.chain_checkpoint != genesis.prev_hash ->
        fail.("head-mismatch", genesis.id)

      bad = Enum.find(pre, &(&1.entry_hash != nil or &1.prev_hash != nil)) ->
        fail.("pre-chain-entry-hashed", bad.id)

      true ->
        case checkpoint(pre) do
          {:ok, hashed} when hashed != genesis.prev_hash ->
            fail.("checkpoint-mismatch", genesis.id)

          {:ok, _} ->
            walk(chained, genesis.prev_hash, 0, task, genesis.id, nil)

          {:error, _} = error ->
            error
        end
    end
  end

  defp walk([], head, checked, task, genesis_id, last_id) do
    if task.chain_head_hash == head and task.chain_head_entry_id == last_id do
      {:ok, verdict(nil, checked, genesis_id, nil, head)}
    else
      {:ok, verdict("head-mismatch", checked, genesis_id, last_id, head)}
    end
  end

  defp walk([entry | rest], expected_prev, checked, task, genesis_id, _last_id) do
    case entry_hash(entry) do
      {:error, _} = error ->
        error

      {:ok, hashed} ->
        reason =
          cond do
            entry.prev_hash == nil or entry.entry_hash == nil -> "unchained-entry"
            entry.prev_hash != expected_prev -> "prev-hash-mismatch"
            hashed != entry.entry_hash -> "entry-hash-mismatch"
            true -> nil
          end

        if reason do
          {:ok, verdict(reason, checked, genesis_id, entry.id, task.chain_head_hash)}
        else
          walk(rest, entry.entry_hash, checked + 1, task, genesis_id, entry.id)
        end
    end
  end

  defp verdict(reason, checked, genesis_id, mismatch_id, head) do
    %{
      ok: reason == nil,
      reason: reason,
      entries_checked: checked,
      genesis_entry_id: genesis_id,
      first_mismatch_entry_id: mismatch_id,
      head_hash: head
    }
  end

  @doc "The checkpoint digest over the pre-genesis entries, in id order."
  @spec checkpoint([map()]) :: {:ok, String.t()} | {:error, term()}
  def checkpoint(pre_entries) do
    pre_entries
    |> Enum.reduce_while({:ok, []}, fn e, {:ok, acc} ->
      case epoch_ms(e.created_at) do
        {:ok, ms} ->
          {:cont, {:ok, [join([e.id, e.kind, e.author, ms, e.body]) | acc]}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, reversed |> Enum.reverse() |> Enum.intersperse("\x1E") |> sha256()}
      {:error, _} = error -> error
    end
  end

  @doc "An entry's hash, linked to its own `prev_hash`."
  @spec entry_hash(map()) :: {:ok, String.t()} | {:error, term()}
  def entry_hash(e) do
    case epoch_ms(e.created_at) do
      {:ok, ms} ->
        {:ok,
         sha256(
           join([e.prev_hash, e.id, e.kind, e.author, ms, e.body, e.tool_name, e.tool_status])
         )}

      {:error, _} = error ->
        error
    end
  end

  defp join(fields), do: Enum.map_intersperse(fields, "\x1F", &to_string/1)

  defp sha256(iodata), do: :sha256 |> :crypto.hash(iodata) |> Base.encode16(case: :lower)

  # DateTime.to_unix/2 accounts for the parsed offset, giving the same
  # absolute epoch-ms JS Date.parse produces. Unparseable stored values
  # (rows written outside import validation) are an error, not a crash.
  defp epoch_ms(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _offset} -> {:ok, DateTime.to_unix(at, :millisecond)}
      {:error, _} -> {:error, {:invalid_timestamp, iso}}
    end
  end

  defp epoch_ms(iso), do: {:error, {:invalid_timestamp, iso}}
end
