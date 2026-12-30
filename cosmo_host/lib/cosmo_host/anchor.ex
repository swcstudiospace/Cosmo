defmodule CosmoHost.Anchor do
  @moduledoc """
  Solana devnet anchoring for the Databend ledger: a closed ledger window is
  condensed into a deterministic sha256 Merkle root and recorded on-chain as a
  signed SPL Memo transaction.

  The root is computed over canonical JSON rows (object keys stringified and
  sorted, encoded with Jason). Each leaf is the sha256 of one row, adjacent
  pairs hash their concatenation (sha256(left <> right)), and an odd node
  moves up unchanged. A single row roots at its leaf and an empty window roots
  at sha256(""). The manifest carries the hex root, window bounds and leaf
  count.

  A transaction is a Solana legacy message with one signer (the fee payer)
  and one readonly instruction (the SPL Memo program) whose UTF-8 data is
  `cosmo:<root>`. It is signed with ed25519 (`:crypto`), sent as base58 wire
  bytes through `sendTransaction`, and confirmed by polling
  `getSignatureStatuses`. A blockhash-expiry error rebuilds the transaction
  with a fresh blockhash up to `max_attempts` total attempts.

  `submit/2` accepts only an RPC endpoint whose host contains "devnet" unless
  the caller passes `allow_non_devnet: true`. The signing keypair is a Solana
  64-byte keypair JSON array (32-byte secret key followed by its 32-byte
  public key); it is read from the configured path at call time and never
  logged.

  Every RPC call goes through a module implementing the `call/3` callback,
  chosen by `opts[:rpc_module]` and defaulting to `CosmoHost.Anchor.Rpc`.
  """

  import Bitwise

  alias CosmoHost.Anchor.Rpc

  @callback call(String.t(), list(), keyword()) :: {:ok, term()} | {:error, term()}

  @type keypair :: %{secret: binary(), public: binary()}
  @type manifest :: map()

  @memo_program_id "MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr"
  # Base58-decoded bytes of the SPL Memo program id above.
  @memo_program_bytes Base.decode16!(
                        "054a535a992921064d24e87160da387c7c35b5ddbc92bb81e41fa8404105448d",
                        case: :lower
                      )

  @base58_alphabet ~c"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

  @default_rpc_url "https://api.devnet.solana.com"
  @default_max_attempts 3
  @default_confirm_attempts 10
  @default_confirm_interval_ms 500
  @default_timeout_ms 20_000

  @blockhash_expired_regex ~r/blockhash\s*(not\s*found|expired)|block\s*height\s*exceeded/i

  # ------------------------------------------------------------------
  # Configuration

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  @doc "Whether ledger anchoring is enabled by configuration."
  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(cfg(), :enabled, false)

  @doc "The anchoring window length in seconds from configuration."
  @spec window_seconds() :: pos_integer()
  def window_seconds, do: Keyword.get(cfg(), :window_seconds, 3600)

  @doc "The Solana RPC endpoint, from call options, environment or configuration."
  @spec rpc_url(keyword()) :: String.t()
  def rpc_url(opts \\ []) do
    Keyword.get(opts, :rpc_url) ||
      System.get_env("SOLANA_RPC_URL") ||
      Keyword.get(cfg(), :rpc_url, @default_rpc_url)
  end

  @doc "The expanded keypair file path, or nil when none is configured."
  @spec keypair_path(keyword()) :: Path.t() | nil
  def keypair_path(opts \\ []) do
    path =
      Keyword.get(opts, :keypair_path) ||
        System.get_env("SOLANA_ANCHOR_KEYPAIR") ||
        Keyword.get(cfg(), :keypair_path)

    if path, do: Path.expand(path), else: nil
  end

  defp max_attempts(opts) do
    case Keyword.get(opts, :max_attempts) ||
           Keyword.get(cfg(), :max_attempts, @default_max_attempts) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_max_attempts
    end
  end

  defp rpc_module(opts),
    do: Keyword.get(opts, :rpc_module) || Keyword.get(cfg(), :rpc_module) || Rpc

  defp rpc_opts(opts) do
    [
      rpc_url: rpc_url(opts),
      timeout_ms: Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    ]
  end

  # ------------------------------------------------------------------
  # Canonical rows and Merkle root

  @doc """
  Canonical JSON for a row: object keys are stringified and sorted, arrays
  keep their order, and the result is encoded with Jason so map insertion
  order never changes a row's hash.
  """
  @spec canonical_json(term()) :: String.t()
  def canonical_json(term), do: term |> canonical() |> Jason.encode!()

  defp canonical(map) when is_map(map) and not is_struct(map) do
    map
    |> Enum.map(fn {key, value} -> {canonical_key(key), canonical(value)} end)
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Jason.OrderedObject.new()
  end

  defp canonical(list) when is_list(list), do: Enum.map(list, &canonical/1)
  defp canonical(other), do: other

  defp canonical_key(key) when is_binary(key), do: key
  defp canonical_key(key) when is_atom(key), do: Atom.to_string(key)
  defp canonical_key(key) when is_integer(key), do: Integer.to_string(key)
  defp canonical_key(key), do: to_string(key)

  @doc """
  The deterministic sha256 Merkle root of ledger rows. Each leaf is
  `sha256(canonical_json(row))`; adjacent pairs hash their concatenation and
  an odd node is carried up unchanged. A single row roots at its leaf and an
  empty window roots at `sha256("")`.

  Returns `%{root: hex, leaf_count: count}` where `root` is the lowercase hex
  of the 32-byte root.
  """
  @spec merkle_root([term()]) :: %{root: String.t(), leaf_count: non_neg_integer()}
  def merkle_root(rows) when is_list(rows) do
    leaves = Enum.map(rows, fn row -> :crypto.hash(:sha256, canonical_json(row)) end)

    root =
      case leaves do
        [] -> :crypto.hash(:sha256, "")
        leaves -> combine(leaves)
      end

    %{root: Base.encode16(root, case: :lower), leaf_count: length(leaves)}
  end

  defp combine([node]), do: node

  defp combine(nodes) do
    nodes
    |> Enum.chunk_every(2)
    |> Enum.map(fn
      [left, right] -> :crypto.hash(:sha256, left <> right)
      [left] -> left
    end)
    |> combine()
  end

  @doc """
  The manifest of one closed ledger window: `from_seq`, `to_seq`, leaf count,
  hex root and the window timestamps in ISO 8601 UTC form. Timestamps accept
  a `DateTime`, a `NaiveDateTime` (taken as UTC), unix seconds, an ISO 8601
  string, or nil.
  """
  @spec window_manifest(term(), term(), [term()], term(), term()) :: %{String.t() => term()}
  def window_manifest(from_seq, to_seq, rows, opened_at, closed_at) do
    %{root: root, leaf_count: leaf_count} = merkle_root(rows)

    %{
      "kind" => "cosmo.anchor.window",
      "version" => 1,
      "from_seq" => from_seq,
      "to_seq" => to_seq,
      "leaf_count" => leaf_count,
      "root" => root,
      "opened_at" => timestamp(opened_at),
      "closed_at" => timestamp(closed_at)
    }
  end

  defp timestamp(nil), do: nil
  defp timestamp(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp timestamp(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt) <> "Z"

  defp timestamp(seconds) when is_integer(seconds) do
    case DateTime.from_unix(seconds) do
      {:ok, dt} -> DateTime.to_iso8601(dt)
      {:error, _} -> Integer.to_string(seconds)
    end
  end

  defp timestamp(value) when is_binary(value), do: value
  defp timestamp(other), do: to_string(other)

  # ------------------------------------------------------------------
  # Base58

  @doc "Base58 encoding (the Bitcoin/Solana alphabet) of a binary."
  @spec base58_encode(binary()) :: String.t()
  def base58_encode(<<>>), do: ""

  def base58_encode(bin) when is_binary(bin) do
    leading = leading_zeros(bin, 0)
    digits = bin |> :binary.decode_unsigned() |> base58_digits([])
    String.duplicate("1", leading) <> digits
  end

  defp leading_zeros(<<0, rest::binary>>, count), do: leading_zeros(rest, count + 1)
  defp leading_zeros(_bin, count), do: count

  defp base58_digits(0, acc), do: List.to_string(acc)

  defp base58_digits(num, acc) do
    base58_digits(div(num, 58), [Enum.at(@base58_alphabet, rem(num, 58)) | acc])
  end

  @doc """
  Base58 decoding. Returns `{:ok, binary}` or `{:error, :invalid_base58}`.
  """
  @spec base58_decode(String.t()) :: {:ok, binary()} | {:error, :invalid_base58}
  def base58_decode(str) when is_binary(str) do
    leading = leading_ones(str, 0)

    with {:ok, num} <- base58_value(String.to_charlist(str), 0) do
      body = if num == 0, do: <<>>, else: :binary.encode_unsigned(num)
      {:ok, <<0::size(leading * 8), body::binary>>}
    end
  end

  defp leading_ones(<<"1", rest::binary>>, count), do: leading_ones(rest, count + 1)
  defp leading_ones(_str, count), do: count

  defp base58_value([], acc), do: {:ok, acc}

  defp base58_value([char | rest], acc) do
    case base58_index(char) do
      nil -> {:error, :invalid_base58}
      index -> base58_value(rest, acc * 58 + index)
    end
  end

  defp base58_index(char), do: base58_index(char, @base58_alphabet, 0)
  defp base58_index(_char, [], _index), do: nil
  defp base58_index(char, [char | _rest], index), do: index
  defp base58_index(char, [_other | rest], index), do: base58_index(char, rest, index + 1)

  # ------------------------------------------------------------------
  # Keypair and transactions

  @doc """
  Loads a Solana keypair from a JSON file holding the 64-byte array (32-byte
  secret key followed by its 32-byte public key). The public key must match
  the one the secret derives.
  """
  @spec load_keypair(Path.t()) :: {:ok, keypair()} | {:error, term()}
  def load_keypair(path) when is_binary(path) do
    with {:ok, body} <- File.read(path),
         {:ok, list} <- Jason.decode(body),
         {:ok, bytes} <- keypair_bytes(list),
         <<secret::binary-size(32), public::binary-size(32)>> <- bytes,
         :ok <- check_public(secret, public) do
      {:ok, %{secret: secret, public: public}}
    end
  end

  defp keypair_bytes(list) when is_list(list) and length(list) == 64 do
    if Enum.all?(list, &(is_integer(&1) and &1 in 0..255)) do
      {:ok, :erlang.list_to_binary(list)}
    else
      {:error, :invalid_keypair}
    end
  end

  defp keypair_bytes(_other), do: {:error, :invalid_keypair}

  defp check_public(secret, public) do
    case :crypto.generate_key(:eddsa, :ed25519, secret) do
      {^public, _secret} -> :ok
      _other -> {:error, :keypair_mismatch}
    end
  end

  @doc "The SPL Memo program id on Solana."
  @spec memo_program_id() :: String.t()
  def memo_program_id, do: @memo_program_id

  @doc "The memo text anchored for a root: `cosmo:<root>`."
  @spec memo(String.t()) :: String.t()
  def memo(root), do: "cosmo:" <> String.downcase(root)

  @doc """
  Builds and signs the Memo transaction for a root. `blockhash` is the recent
  blockhash as base58 or its 32 raw bytes; `keypair` comes from
  `load_keypair/1`.

  Returns the message, signature and wire bytes (the one-signature legacy
  transaction), each with its base58 encoding for `sendTransaction` with
  `encoding: "base58"`, and the memo text.
  """
  @spec build_transaction(String.t(), String.t() | binary(), keypair()) ::
          {:ok, map()} | {:error, term()}
  def build_transaction(root, blockhash, %{secret: secret, public: public})
      when is_binary(secret) and byte_size(secret) == 32 and is_binary(public) and
             byte_size(public) == 32 do
    with {:ok, root} <- normalize_root(root),
         {:ok, blockhash_bytes} <- blockhash_bytes(blockhash) do
      memo = memo(root)
      message = legacy_message(public, blockhash_bytes, memo)
      signature = :crypto.sign(:eddsa, :none, message, [secret, :ed25519])
      wire = <<1>> <> signature <> message

      {:ok,
       %{
         root: root,
         memo: memo,
         message: message,
         message_base58: base58_encode(message),
         signature: signature,
         signature_base58: base58_encode(signature),
         wire: wire,
         wire_base58: base58_encode(wire)
       }}
    end
  end

  def build_transaction(_root, _blockhash, _keypair), do: {:error, :invalid_keypair}

  defp blockhash_bytes(<<bytes::binary-size(32)>>), do: {:ok, bytes}

  defp blockhash_bytes(hash) when is_binary(hash) do
    case base58_decode(hash) do
      {:ok, <<bytes::binary-size(32)>>} -> {:ok, bytes}
      _other -> {:error, {:invalid_blockhash, hash}}
    end
  end

  defp legacy_message(payer, blockhash, memo) do
    # Header: 1 required signature, 0 readonly signed accounts, 1 readonly
    # unsigned account (the Memo program). Account keys: payer (0), program (1).
    header = <<1, 0, 1>>
    keys = shortvec(2) <> payer <> @memo_program_bytes
    instruction = <<1>> <> shortvec(1) <> <<0>> <> shortvec(byte_size(memo)) <> memo
    header <> keys <> blockhash <> shortvec(1) <> instruction
  end

  defp shortvec(n) when n < 0x80, do: <<n>>
  defp shortvec(n), do: <<0x80 ||| (n &&& 0x7F)>> <> shortvec(n >>> 7)

  # ------------------------------------------------------------------
  # Submit

  @doc """
  Anchors a window manifest on Solana devnet.

  Refuses an RPC endpoint whose host does not contain "devnet" unless
  `allow_non_devnet: true`. Fetches the latest blockhash, signs a Memo
  transaction carrying `cosmo:<root>`, sends it and confirms it by polling
  `getSignatureStatuses`. A blockhash-expiry error starts over with a fresh
  blockhash, up to `max_attempts` total attempts (default 3).

  Options: `:rpc_module`, `:rpc_url`, `:keypair_path` or `:keypair`,
  `:allow_non_devnet`, `:max_attempts`, `:confirm_attempts` (default 10),
  `:confirm_interval_ms` (default 500), `:timeout_ms`.

  Returns `{:ok, %{signature, slot, confirmations, confirmation_status, root,
  attempt}}` or `{:error, reason}`.
  """
  @spec submit(manifest() | String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def submit(manifest, opts \\ []) do
    with :ok <- check_devnet(opts),
         {:ok, root} <- manifest_root(manifest),
         {:ok, keypair} <- resolve_keypair(opts) do
      rpc = rpc_module(opts)
      rpc_opts = rpc_opts(opts)

      attempt_submit(rpc, rpc_opts, root, keypair, opts, 1, max_attempts(opts))
    end
  end

  defp check_devnet(opts) do
    url = rpc_url(opts)
    allow = Keyword.get(opts, :allow_non_devnet, false)

    with {:ok, %URI{host: host}} when is_binary(host) <- URI.new(url),
         true <- allow or String.contains?(String.downcase(host), "devnet") do
      :ok
    else
      false -> {:error, {:non_devnet_rpc_url, url}}
      {:ok, _uri} -> {:error, {:invalid_rpc_url, url}}
      {:error, _part} -> {:error, {:invalid_rpc_url, url}}
    end
  end

  defp resolve_keypair(opts) do
    case Keyword.get(opts, :keypair) do
      %{secret: secret, public: public} = keypair when is_binary(secret) and is_binary(public) ->
        {:ok, keypair}

      nil ->
        case keypair_path(opts) do
          nil -> {:error, :keypair_not_configured}
          path -> load_keypair(path)
        end

      _other ->
        {:error, :invalid_keypair}
    end
  end

  defp attempt_submit(rpc, rpc_opts, root, keypair, opts, attempt, max) do
    with {:ok, blockhash} <- latest_blockhash(rpc, rpc_opts),
         {:ok, tx} <- build_transaction(root, blockhash, keypair) do
      params = [tx.wire_base58, %{"encoding" => "base58", "preflightCommitment" => "confirmed"}]

      case rpc.call("sendTransaction", params, rpc_opts) do
        {:ok, signature} when is_binary(signature) ->
          confirm(rpc, rpc_opts, root, signature, attempt, opts)

        {:error, reason} ->
          cond do
            blockhash_expired?(reason) and attempt < max ->
              attempt_submit(rpc, rpc_opts, root, keypair, opts, attempt + 1, max)

            blockhash_expired?(reason) ->
              {:error, {:blockhash_expired, reason}}

            true ->
              {:error, reason}
          end

        {:ok, other} ->
          {:error, {:unexpected_send_result, other}}
      end
    end
  end

  defp latest_blockhash(rpc, rpc_opts) do
    case rpc.call("getLatestBlockhash", [%{"commitment" => "confirmed"}], rpc_opts) do
      {:ok, result} ->
        value = field(result, "value", :value) || result
        blockhash = field(value, "blockhash", :blockhash)

        if is_binary(blockhash) do
          {:ok, blockhash}
        else
          {:error, {:invalid_blockhash_response, result}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp confirm(rpc, rpc_opts, root, signature, attempt, opts) do
    attempts = Keyword.get(opts, :confirm_attempts, @default_confirm_attempts)
    interval = Keyword.get(opts, :confirm_interval_ms, @default_confirm_interval_ms)
    poll_status(rpc, rpc_opts, root, signature, attempt, 1, attempts, interval, nil)
  end

  defp poll_status(rpc, rpc_opts, root, signature, attempt, poll, max_polls, interval, last_error) do
    params = [[signature], %{"searchTransactionHistory" => true}]

    case rpc.call("getSignatureStatuses", params, rpc_opts) do
      {:ok, response} ->
        case first_status(response) do
          nil ->
            retry_poll(
              rpc,
              rpc_opts,
              root,
              signature,
              attempt,
              poll,
              max_polls,
              interval,
              last_error
            )

          status ->
            err = field(status, "err", :err)

            cond do
              not is_nil(err) ->
                {:error, {:transaction_failed, err}}

              confirmed_status?(status) ->
                {:ok,
                 %{
                   signature: signature,
                   root: root,
                   slot: field(status, "slot", :slot),
                   confirmations: field(status, "confirmations", :confirmations),
                   confirmation_status: field(status, "confirmationStatus", :confirmation_status),
                   attempt: attempt
                 }}

              true ->
                retry_poll(
                  rpc,
                  rpc_opts,
                  root,
                  signature,
                  attempt,
                  poll,
                  max_polls,
                  interval,
                  last_error
                )
            end
        end

      {:error, reason} ->
        retry_poll(
          rpc,
          rpc_opts,
          root,
          signature,
          attempt,
          poll,
          max_polls,
          interval,
          reason
        )
    end
  end

  defp retry_poll(rpc, rpc_opts, root, signature, attempt, poll, max_polls, interval, last_error) do
    if poll < max_polls do
      if interval > 0, do: Process.sleep(interval)

      poll_status(
        rpc,
        rpc_opts,
        root,
        signature,
        attempt,
        poll + 1,
        max_polls,
        interval,
        last_error
      )
    else
      case last_error do
        nil -> {:error, {:not_confirmed, signature}}
        reason -> {:error, reason}
      end
    end
  end

  defp first_status(response) do
    statuses =
      case field(response, "value", :value) do
        list when is_list(list) -> list
        _other -> if is_list(response), do: response, else: []
      end

    case statuses do
      [status | _rest] when is_map(status) -> status
      _other -> nil
    end
  end

  defp confirmed_status?(status) do
    case field(status, "confirmationStatus", :confirmation_status) do
      value when value in ["confirmed", "finalized"] ->
        true

      nil ->
        has_confirmations =
          Map.has_key?(status, "confirmations") or Map.has_key?(status, :confirmations)

        has_confirmations and is_nil(field(status, "confirmations", :confirmations))

      _other ->
        false
    end
  end

  defp blockhash_expired?(reason) do
    message = rpc_error_message(reason)
    is_binary(message) and Regex.match?(@blockhash_expired_regex, message)
  end

  defp rpc_error_message({:rpc_error, _code, message}) when is_binary(message), do: message
  defp rpc_error_message({:rpc_error, message}) when is_binary(message), do: message
  defp rpc_error_message(message) when is_binary(message), do: message
  defp rpc_error_message(%{message: message}) when is_binary(message), do: message
  defp rpc_error_message(%{"message" => message}) when is_binary(message), do: message
  defp rpc_error_message(_other), do: nil

  # ------------------------------------------------------------------
  # Window submission

  @doc """
  Anchors one ledger window idempotently. `ledger_fun.(from_seq, to_seq)` reads
  the window and returns `{:ok, rows}`, `{:ok, %{rows: rows, opened_at: ...,
  closed_at: ...}}` or `{:error, reason}` (atom or string keys).

  Before any RPC call an already confirmed anchor is honoured:
  `opts[:known_root]` (a root hex known to be confirmed) or
  `opts[:existing_anchor]` (an anchor row map with `root` and optionally
  `status`/`confirmationStatus`/`signature`) whose root equals the window's
  root returns `{:ok, %{skipped: true, reason: :already_confirmed, ...}}`
  without sending a transaction. A confirmed anchor for the same window with
  a different root is `{:error, {:root_conflict, existing_root, root}}`.

  Timestamps come from the window map or `opts[:opened_at]`/`opts[:closed_at]`;
  `submit/2` options are passed through.
  """
  @spec submit_window((term(), term() -> term()), term(), term(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def submit_window(ledger_fun, from_seq, to_seq, opts \\ []) when is_function(ledger_fun, 2) do
    with {:ok, window} <- ledger_window(ledger_fun, from_seq, to_seq),
         {:ok, rows, opened_at, closed_at, window_existing} <- normalize_window(window, opts),
         manifest <- window_manifest(from_seq, to_seq, rows, opened_at, closed_at),
         {:ok, root} <- manifest_root(manifest),
         {:ok, existing} <- existing_anchor(opts, window_existing),
         {:ok, decision} <- anchor_decision(existing, root) do
      case decision do
        {:skip, info} ->
          skip_result =
            Map.merge(
              %{skipped: true, reason: :already_confirmed, root: root, manifest: manifest},
              info
            )

          {:ok, skip_result}

        :submit ->
          case submit(manifest, opts) do
            {:ok, result} ->
              {:ok, result |> Map.put(:manifest, manifest) |> Map.put_new(:skipped, false)}

            {:error, reason} ->
              {:error, reason}
          end
      end
    end
  end

  defp ledger_window(ledger_fun, from_seq, to_seq) do
    case ledger_fun.(from_seq, to_seq) do
      {:ok, window} -> {:ok, window}
      {:error, reason} -> {:error, reason}
      rows when is_list(rows) -> {:ok, rows}
      other -> {:error, {:invalid_window, other}}
    end
  end

  defp normalize_window(rows, opts) when is_list(rows) do
    {:ok, rows, Keyword.get(opts, :opened_at), Keyword.get(opts, :closed_at), nil}
  end

  defp normalize_window(%{} = window, opts) do
    rows =
      field(window, "rows", :rows) ||
        field(window, "entries", :entries) ||
        field(window, "leaves", :leaves)

    if is_list(rows) do
      opened_at = Keyword.get(opts, :opened_at) || field(window, "opened_at", :opened_at)
      closed_at = Keyword.get(opts, :closed_at) || field(window, "closed_at", :closed_at)

      existing =
        field(window, "existing_anchor", :existing_anchor) || field(window, "anchor", :anchor)

      {:ok, rows, opened_at, closed_at, existing}
    else
      {:error, {:invalid_window, window}}
    end
  end

  defp normalize_window(other, _opts), do: {:error, {:invalid_window, other}}

  defp existing_anchor(opts, window_existing) do
    existing =
      Keyword.get(opts, :existing_anchor) ||
        Keyword.get(opts, :anchor_row) ||
        window_existing

    known_root = Keyword.get(opts, :known_root)

    known =
      cond do
        is_binary(known_root) -> normalize_root(known_root)
        is_map(known_root) -> normalize_root(field(known_root, "root", :root))
        is_nil(known_root) -> {:ok, nil}
        true -> {:error, {:invalid_root, known_root}}
      end

    with {:ok, known} <- known,
         {:ok, row} <- normalize_anchor_row(existing) do
      {:ok, %{known_root: known, row: row}}
    end
  end

  defp normalize_anchor_row(nil), do: {:ok, nil}

  defp normalize_anchor_row(row) when is_map(row) do
    root = field(row, "root", :root)

    case normalize_root(root) do
      {:ok, normalized} ->
        {:ok,
         %{
           root: normalized,
           confirmed: anchor_row_confirmed?(row),
           signature: field(row, "signature", :signature),
           slot: field(row, "slot", :slot)
         }}

      {:error, _reason} ->
        {:error, {:invalid_anchor_row, row}}
    end
  end

  defp normalize_anchor_row(root) when is_binary(root) do
    case normalize_root(root) do
      {:ok, normalized} -> {:ok, %{root: normalized, confirmed: true, signature: nil, slot: nil}}
      {:error, _reason} -> {:error, {:invalid_anchor_row, root}}
    end
  end

  defp normalize_anchor_row(other), do: {:error, {:invalid_anchor_row, other}}

  defp anchor_row_confirmed?(row) do
    explicit =
      first_present(row, [
        {"confirmed", :confirmed},
        {"confirmation_status", :confirmation_status},
        {"confirmationStatus", :confirmationStatus},
        {"status", :status},
        {"state", :state}
      ])

    case explicit do
      true ->
        true

      value when value in ["confirmed", "finalized"] ->
        true

      value when value in ["pending", "submitted", "sent", "failed", "unconfirmed"] ->
        false

      nil ->
        not is_nil(field(row, "signature", :signature))

      _other ->
        false
    end
  end

  defp first_present(map, keys) do
    keys
    |> Enum.find_value(fn {string_key, atom_key} ->
      cond do
        Map.has_key?(map, string_key) -> {:present, Map.get(map, string_key)}
        Map.has_key?(map, atom_key) -> {:present, Map.get(map, atom_key)}
        true -> nil
      end
    end)
    |> case do
      {:present, value} -> value
      _other -> nil
    end
  end

  defp anchor_decision(%{known_root: known}, root) when not is_nil(known) and known != root do
    {:error, {:root_conflict, known, root}}
  end

  defp anchor_decision(%{known_root: known, row: row}, root) when not is_nil(known) do
    info =
      case row do
        %{root: ^root} -> %{signature: row.signature, slot: row.slot}
        _other -> %{signature: nil, slot: nil}
      end

    {:ok, {:skip, info}}
  end

  defp anchor_decision(%{known_root: nil, row: nil}, _root), do: {:ok, :submit}

  defp anchor_decision(%{known_root: nil, row: %{root: row_root, confirmed: true} = row}, root) do
    if row_root == root do
      {:ok, {:skip, %{signature: row.signature, slot: row.slot}}}
    else
      {:error, {:root_conflict, row_root, root}}
    end
  end

  defp anchor_decision(%{known_root: nil, row: %{}}, _root), do: {:ok, :submit}

  # ------------------------------------------------------------------
  # Verify

  @doc """
  Verifies that `signature` is a confirmed transaction whose SPL Memo
  instruction reads `cosmo:<root>` for the manifest's root. The transaction
  is fetched with `getTransaction` (jsonParsed, commitment confirmed).
  """
  @spec verify(manifest() | String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def verify(manifest, signature, opts \\ []) when is_binary(signature) do
    with {:ok, root} <- manifest_root(manifest),
         {:ok, sig} <- signature_base58(signature) do
      rpc = rpc_module(opts)
      rpc_opts = rpc_opts(opts)

      params = [
        sig,
        %{
          "encoding" => "jsonParsed",
          "commitment" => "confirmed",
          "maxSupportedTransactionVersion" => 0
        }
      ]

      case rpc.call("getTransaction", params, rpc_opts) do
        {:ok, nil} -> {:error, :transaction_not_found}
        {:ok, tx} when is_map(tx) -> check_transaction(tx, root, sig)
        {:ok, other} -> {:error, {:unexpected_transaction, other}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp signature_base58(signature) do
    case base58_decode(signature) do
      {:ok, bytes} when byte_size(bytes) == 64 -> {:ok, base58_encode(bytes)}
      _other -> {:error, {:invalid_signature, signature}}
    end
  end

  defp check_transaction(tx, root, signature) do
    meta = field(tx, "meta", :meta)
    expected = memo(root)

    cond do
      not is_map(meta) ->
        {:error, :transaction_unconfirmed}

      not is_nil(field(meta, "err", :err)) ->
        {:error, {:transaction_failed, field(meta, "err", :err)}}

      not confirmed_meta?(meta) ->
        {:error, {:not_confirmed, field(meta, "confirmationStatus", :confirmation_status)}}

      true ->
        case transaction_memo(tx) do
          ^expected ->
            {:ok,
             %{
               verified: true,
               root: root,
               signature: signature,
               slot: field(tx, "slot", :slot),
               memo: expected
             }}

          other ->
            {:error, {:memo_mismatch, expected, other}}
        end
    end
  end

  defp confirmed_meta?(meta) do
    case field(meta, "confirmationStatus", :confirmation_status) do
      nil -> true
      status -> status in ["confirmed", "finalized"]
    end
  end

  defp transaction_memo(tx) do
    instructions =
      case field(tx, "transaction", :transaction) do
        transaction when is_map(transaction) ->
          message = field(transaction, "message", :message)
          if is_map(message), do: field(message, "instructions", :instructions)

        _other ->
          message = field(tx, "message", :message)
          if is_map(message), do: field(message, "instructions", :instructions)
      end

    if is_list(instructions) do
      Enum.find_value(instructions, fn instruction ->
        if memo_instruction?(instruction), do: instruction_memo(instruction)
      end)
    end
  end

  defp memo_instruction?(instruction) when is_map(instruction) do
    field(instruction, "programId", :program_id) == @memo_program_id or
      field(instruction, "program", :program) == "spl-memo"
  end

  defp memo_instruction?(_other), do: false

  defp instruction_memo(instruction) do
    case field(instruction, "parsed", :parsed) do
      memo when is_binary(memo) ->
        memo

      parsed when is_map(parsed) ->
        case field(parsed, "info", :info) do
          info when is_binary(info) -> info
          _other -> data_memo(field(instruction, "data", :data))
        end

      _other ->
        data_memo(field(instruction, "data", :data))
    end
  end

  defp data_memo(data) when is_binary(data) do
    case base58_decode(data) do
      {:ok, bytes} -> if String.valid?(bytes), do: bytes, else: nil
      _other -> nil
    end
  end

  defp data_memo(_other), do: nil

  # ------------------------------------------------------------------
  # Shared helpers

  defp manifest_root(manifest) when is_map(manifest),
    do: normalize_root(field(manifest, "root", :root))

  defp manifest_root(root) when is_binary(root), do: normalize_root(root)
  defp manifest_root(_other), do: {:error, :invalid_manifest}

  defp normalize_root(root) when is_binary(root) do
    normalized = String.downcase(root)

    if Regex.match?(~r/^[0-9a-f]{64}$/, normalized) do
      {:ok, normalized}
    else
      {:error, {:invalid_root, root}}
    end
  end

  defp normalize_root(other), do: {:error, {:invalid_root, other}}

  defp field(map, string_key, atom_key) when is_map(map) do
    case Map.fetch(map, string_key) do
      {:ok, value} -> value
      :error -> Map.get(map, atom_key)
    end
  end

  defp field(_other, _string_key, _atom_key), do: nil
end
