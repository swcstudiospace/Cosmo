defmodule CosmoHost.AnchorTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Anchor

  defmodule FakeRpc do
    @behaviour CosmoHost.Anchor

    @impl true
    def call(method, params, _opts) do
      handler = Process.get(:anchor_fake_rpc) || raise "no fake anchor RPC handler installed"
      handler.(method, params)
    end
  end

  @rows [
    %{"seq" => 1, "kind" => "turn", "payload" => %{"b" => 2, "a" => 1}},
    %{"seq" => 2, "kind" => "turn", "payload" => %{"a" => 3}}
  ]

  defp keypair_file do
    {public, secret} = :crypto.generate_key(:eddsa, :ed25519)
    bytes = :binary.bin_to_list(secret <> public)

    path =
      Path.join(System.tmp_dir!(), "cosmo-anchor-test-#{System.unique_integer([:positive])}.json")

    File.write!(path, Jason.encode!(bytes))
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp random_blockhash, do: :crypto.strong_rand_bytes(32) |> Anchor.base58_encode()
  defp random_signature, do: :crypto.strong_rand_bytes(64) |> Anchor.base58_encode()

  defp manifest do
    Anchor.window_manifest(1, 2, @rows, ~U[2026-12-30 10:00:00Z], ~U[2026-12-30 11:00:00Z])
  end

  defp submit_opts(keypair_path, overrides \\ []) do
    Keyword.merge(
      [
        rpc_module: FakeRpc,
        keypair_path: keypair_path,
        rpc_url: "https://api.devnet.solana.com",
        confirm_interval_ms: 0
      ],
      overrides
    )
  end

  describe "merkle_root/1" do
    test "is deterministic over canonical rows and counts leaves" do
      first = Anchor.merkle_root(@rows)
      assert first.leaf_count == 2
      assert Regex.match?(~r/^[0-9a-f]{64}$/, first.root)
      assert Anchor.merkle_root(@rows) == first

      reordered = [
        %{"kind" => "turn", "seq" => 1, "payload" => %{"a" => 1, "b" => 2}},
        %{"kind" => "turn", "seq" => 2, "payload" => %{"a" => 3}}
      ]

      assert Anchor.merkle_root(reordered).root == first.root
    end

    test "changes when any row changes" do
      changed =
        List.replace_at(@rows, 1, %{"seq" => 2, "kind" => "turn", "payload" => %{"a" => 4}})

      refute Anchor.merkle_root(changed).root == Anchor.merkle_root(@rows).root
    end

    test "roots an empty window at sha256 of the empty string" do
      expected = :crypto.hash(:sha256, "") |> Base.encode16(case: :lower)

      assert Anchor.merkle_root([]) == %{root: expected, leaf_count: 0}
    end

    test "a single leaf roots at its canonical row hash" do
      row = hd(@rows)
      expected = :crypto.hash(:sha256, Anchor.canonical_json(row)) |> Base.encode16(case: :lower)

      assert Anchor.merkle_root([row]) == %{root: expected, leaf_count: 1}
    end
  end

  describe "window_manifest/5" do
    test "carries the root, leaf count, bounds and ISO timestamps" do
      manifest = Anchor.window_manifest(1, 2, @rows, ~U[2026-12-30 10:00:00Z], 1_800_000_000)

      assert manifest["root"] == Anchor.merkle_root(@rows).root
      assert manifest["leaf_count"] == 2
      assert manifest["from_seq"] == 1
      assert manifest["to_seq"] == 2
      assert manifest["opened_at"] == "2026-12-30T10:00:00Z"
      assert manifest["closed_at"] == "2027-01-15T08:00:00Z"
    end
  end

  describe "base58" do
    test "round-trips arbitrary binaries including leading zero bytes" do
      for bytes <- [<<>>, <<0>>, <<0, 0, 1, 2, 3>>, :crypto.strong_rand_bytes(64)] do
        encoded = Anchor.base58_encode(bytes)
        assert {:ok, ^bytes} = Anchor.base58_decode(encoded)
      end

      assert Anchor.base58_decode("0OIl") == {:error, :invalid_base58}
    end
  end

  describe "load_keypair/1 and build_transaction/3" do
    test "reads a generated keypair file and builds a verifiable signed memo transaction" do
      path = keypair_file()
      assert {:ok, keypair} = Anchor.load_keypair(path)
      blockhash = random_blockhash()
      root = Anchor.merkle_root(@rows).root

      assert {:ok, tx} = Anchor.build_transaction(root, blockhash, keypair)
      assert tx.memo == "cosmo:" <> root

      {:ok, wire} = Anchor.base58_decode(tx.wire_base58)
      <<1, signature::binary-size(64), message::binary>> = wire
      assert signature == tx.signature
      assert message == tx.message
      assert Anchor.base58_decode(tx.message_base58) == {:ok, message}
      assert Anchor.base58_decode(tx.signature_base58) == {:ok, signature}

      assert :binary.match(message, "cosmo:" <> root) != :nomatch
      assert :crypto.verify(:eddsa, :none, message, signature, [keypair.public, :ed25519])
    end

    test "rejects a keypair whose public key does not match its secret" do
      {_public, secret} = :crypto.generate_key(:eddsa, :ed25519)
      {other_public, _other_secret} = :crypto.generate_key(:eddsa, :ed25519)

      path =
        Path.join(
          System.tmp_dir!(),
          "cosmo-anchor-bad-#{System.unique_integer([:positive])}.json"
        )

      File.write!(path, Jason.encode!(:binary.bin_to_list(secret <> other_public)))
      on_exit(fn -> File.rm(path) end)

      assert {:error, :keypair_mismatch} = Anchor.load_keypair(path)
    end
  end

  describe "submit/2" do
    test "signs, sends and confirms a manifest on devnet" do
      path = keypair_file()
      blockhash = random_blockhash()
      signature = random_signature()

      Process.put(:anchor_fake_rpc, fn
        "getLatestBlockhash", [%{"commitment" => "confirmed"}] ->
          {:ok, %{"value" => %{"blockhash" => blockhash, "lastValidBlockHeight" => 99}}}

        "sendTransaction",
        [wire, %{"encoding" => "base58", "preflightCommitment" => "confirmed"}] ->
          assert {:ok, bytes} = Anchor.base58_decode(wire)
          assert byte_size(bytes) > 100
          {:ok, signature}

        "getSignatureStatuses", [[^signature], %{"searchTransactionHistory" => true}] ->
          {:ok,
           %{
             "value" => [
               %{
                 "slot" => 11,
                 "confirmations" => 1,
                 "err" => nil,
                 "confirmationStatus" => "confirmed"
               }
             ]
           }}
      end)

      assert {:ok, result} = Anchor.submit(manifest(), submit_opts(path))
      assert result.signature == signature
      assert result.slot == 11
      assert result.confirmations == 1
      assert result.confirmation_status == "confirmed"
      assert result.root == manifest()["root"]
      assert result.attempt == 1
    end

    test "retries with a fresh blockhash when the first one has expired" do
      path = keypair_file()
      hashes = [random_blockhash(), random_blockhash()]
      signature = random_signature()
      Process.put(:anchor_attempts, 0)
      Process.put(:anchor_wires, [])

      Process.put(:anchor_fake_rpc, fn
        "getLatestBlockhash", _params ->
          hash = Enum.at(hashes, Process.get(:anchor_attempts))
          Process.put(:anchor_attempts, Process.get(:anchor_attempts) + 1)
          {:ok, %{"value" => %{"blockhash" => hash}}}

        "sendTransaction", [wire, _opts] ->
          wires = Process.get(:anchor_wires)

          if wires == [] do
            Process.put(:anchor_wires, [wire])
            {:error, {:rpc_error, -32002, "Transaction simulation failed: Blockhash not found"}}
          else
            Process.put(:anchor_wires, wires ++ [wire])
            {:ok, signature}
          end

        "getSignatureStatuses", _params ->
          {:ok,
           %{
             "value" => [
               %{
                 "slot" => 5,
                 "confirmations" => nil,
                 "err" => nil,
                 "confirmationStatus" => "finalized"
               }
             ]
           }}
      end)

      assert {:ok, result} =
               Anchor.submit(
                 manifest(),
                 submit_opts(path, rpc_url: "http://127.0.0.1:8899", allow_non_devnet: true)
               )

      assert result.signature == signature
      assert result.slot == 5
      assert result.attempt == 2
      assert Process.get(:anchor_attempts) == 2
      assert [first_wire, second_wire] = Process.get(:anchor_wires)
      refute first_wire == second_wire
    end

    test "gives up after max_attempts blockhash expiries" do
      path = keypair_file()
      hashes = for _ <- 1..3, do: random_blockhash()
      Process.put(:anchor_attempts, 0)
      Process.put(:anchor_send_count, 0)

      Process.put(:anchor_fake_rpc, fn
        "getLatestBlockhash", _params ->
          hash = Enum.at(hashes, Process.get(:anchor_attempts))
          Process.put(:anchor_attempts, Process.get(:anchor_attempts) + 1)
          {:ok, %{"value" => %{"blockhash" => hash}}}

        "sendTransaction", _params ->
          Process.put(:anchor_send_count, Process.get(:anchor_send_count) + 1)
          {:error, {:rpc_error, -32002, "Transaction simulation failed: Blockhash not found"}}
      end)

      assert {:error, {:blockhash_expired, _reason}} =
               Anchor.submit(manifest(), submit_opts(path, max_attempts: 3))

      assert Process.get(:anchor_attempts) == 3
      assert Process.get(:anchor_send_count) == 3
    end

    test "returns an RPC error without raising" do
      path = keypair_file()

      Process.put(:anchor_fake_rpc, fn "getLatestBlockhash", _params ->
        {:error, {:rpc_error, -32005, "Node is behind"}}
      end)

      assert {:error, {:rpc_error, -32005, "Node is behind"}} =
               Anchor.submit(manifest(), submit_opts(path))
    end

    test "refuses an RPC URL whose host is not devnet unless allowed" do
      path = keypair_file()

      Process.put(:anchor_fake_rpc, fn _method, _params ->
        flunk("no RPC call may be made for a non-devnet endpoint")
      end)

      assert {:error, {:non_devnet_rpc_url, "https://api.mainnet-beta.solana.com"}} =
               Anchor.submit(
                 manifest(),
                 submit_opts(path, rpc_url: "https://api.mainnet-beta.solana.com")
               )
    end
  end

  describe "verify/3" do
    test "accepts a confirmed transaction whose memo matches the manifest root" do
      signature = random_signature()
      window = manifest()

      Process.put(:anchor_fake_rpc, fn
        "getTransaction",
        [
          ^signature,
          %{
            "encoding" => "jsonParsed",
            "commitment" => "confirmed",
            "maxSupportedTransactionVersion" => 0
          }
        ] ->
          {:ok,
           %{
             "slot" => 42,
             "meta" => %{"err" => nil},
             "transaction" => %{
               "signatures" => [signature],
               "message" => %{
                 "instructions" => [
                   %{
                     "programId" => Anchor.memo_program_id(),
                     "program" => "spl-memo",
                     "parsed" => "cosmo:" <> window["root"]
                   }
                 ]
               }
             }
           }}
      end)

      assert {:ok, result} =
               Anchor.verify(window, signature,
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )

      assert result.verified
      assert result.root == window["root"]
      assert result.slot == 42
      assert result.signature == signature
    end

    test "rejects a transaction whose memo names another root" do
      signature = random_signature()
      window = manifest()
      other_root = Anchor.merkle_root([%{"seq" => 99}]).root

      Process.put(:anchor_fake_rpc, fn "getTransaction", [^signature, _opts] ->
        {:ok,
         %{
           "slot" => 42,
           "meta" => %{"err" => nil},
           "transaction" => %{
             "message" => %{
               "instructions" => [
                 %{
                   "programId" => Anchor.memo_program_id(),
                   "program" => "spl-memo",
                   "parsed" => "cosmo:" <> other_root
                 }
               ]
             }
           }
         }}
      end)

      assert {:error, {:memo_mismatch, expected, actual}} =
               Anchor.verify(window, signature,
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )

      assert expected == "cosmo:" <> window["root"]
      assert actual == "cosmo:" <> other_root
    end

    test "rejects a failed transaction" do
      signature = random_signature()
      window = manifest()
      failure = %{"InstructionError" => [0, "Custom"]}

      Process.put(:anchor_fake_rpc, fn "getTransaction", [^signature, _opts] ->
        {:ok, %{"slot" => 42, "meta" => %{"err" => failure}}}
      end)

      assert {:error, {:transaction_failed, ^failure}} =
               Anchor.verify(window, signature,
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )
    end
  end

  describe "submit_window/4" do
    test "skips when known_root matches the window root without calling RPC" do
      root = Anchor.merkle_root(@rows).root
      ledger_fun = fn 1, 2 -> {:ok, @rows} end

      Process.put(:anchor_fake_rpc, fn _method, _params ->
        flunk("no RPC call may be made for an already anchored root")
      end)

      assert {:ok, result} =
               Anchor.submit_window(ledger_fun, 1, 2,
                 known_root: root,
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )

      assert result.skipped
      assert result.reason == :already_confirmed
      assert result.root == root
      assert result.manifest["root"] == root
    end

    test "skips when an existing confirmed anchor row has the same root" do
      root = Anchor.merkle_root(@rows).root

      ledger_fun = fn 1, 2 ->
        {:ok,
         %{
           rows: @rows,
           opened_at: ~U[2026-12-30 10:00:00Z],
           closed_at: ~U[2026-12-30 11:00:00Z]
         }}
      end

      Process.put(:anchor_fake_rpc, fn _method, _params ->
        flunk("no RPC call may be made for an already confirmed anchor")
      end)

      assert {:ok, result} =
               Anchor.submit_window(ledger_fun, 1, 2,
                 existing_anchor: %{"root" => root, "status" => "confirmed", "signature" => "sig"},
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )

      assert result.skipped
      assert result.signature == "sig"
      assert result.manifest["opened_at"] == "2026-12-30T10:00:00Z"
      assert result.manifest["closed_at"] == "2026-12-30T11:00:00Z"
    end

    test "refuses a confirmed anchor row for a different root" do
      root = Anchor.merkle_root(@rows).root
      other_root = Anchor.merkle_root([%{"seq" => 99}]).root
      ledger_fun = fn 1, 2 -> {:ok, @rows} end

      Process.put(:anchor_fake_rpc, fn _method, _params ->
        flunk("no RPC call may be made for a conflicting anchor")
      end)

      assert {:error, {:root_conflict, ^other_root, ^root}} =
               Anchor.submit_window(ledger_fun, 1, 2,
                 existing_anchor: %{"root" => other_root, "status" => "confirmed"},
                 rpc_module: FakeRpc,
                 rpc_url: "https://api.devnet.solana.com"
               )
    end

    test "submits when no confirmed anchor exists for the window" do
      path = keypair_file()
      blockhash = random_blockhash()
      signature = random_signature()

      Process.put(:anchor_fake_rpc, fn
        "getLatestBlockhash", _params ->
          {:ok, %{"value" => %{"blockhash" => blockhash}}}

        "sendTransaction", _params ->
          {:ok, signature}

        "getSignatureStatuses", _params ->
          {:ok,
           %{
             "value" => [
               %{
                 "slot" => 9,
                 "confirmations" => 0,
                 "err" => nil,
                 "confirmationStatus" => "confirmed"
               }
             ]
           }}
      end)

      ledger_fun = fn 1, 2 -> {:ok, @rows} end

      assert {:ok, result} =
               Anchor.submit_window(ledger_fun, 1, 2, submit_opts(path))

      refute result.skipped
      assert result.signature == signature
      assert result.slot == 9
      assert result.manifest["root"] == Anchor.merkle_root(@rows).root
      assert result.manifest["leaf_count"] == 2
    end
  end
end
