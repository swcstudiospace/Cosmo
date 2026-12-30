defmodule CosmoHost.Agent.RedactTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Redact

  # Tokens are assembled here so that no secret-shaped literal is committed.
  @body String.duplicate("a1B2", 10)
  @line String.duplicate("MIIEowIBAAKCAQEA0Z3VS5JJcds3", 2)
  @tail "q1w2"
  @begin_key "-----BEGIN " <> "RSA PRIVATE KEY-----"
  @end_key "-----END RSA PRIVATE KEY-----"

  # Scrubs `text`, which must lose every secret, keep its shape and be stable.
  defp assert_masked(text, secrets) do
    out = Redact.scrub(text)

    assert byte_size(out) == byte_size(text)
    assert length(String.split(out, "\n")) == length(String.split(text, "\n"))
    for secret <- secrets, do: refute(out =~ secret)
    assert Redact.scrub(out) == out
  end

  test "masks each kind of secret without moving any byte" do
    for prefix <- ~w(ghp_ gho_ ghu_ ghs_ ghr_ github_pat_ sk- sk-ant- xoxb-) do
      assert_masked("x " <> prefix <> @body <> " y\n", [@body])
    end

    aws = String.duplicate("Q7", 8)
    assert_masked("id=AKIA" <> aws, [aws])
    assert_masked("id=ASIA" <> aws, [aws])

    google = String.duplicate("a1_-b", 7)
    assert_masked("AIza" <> google, [google])
    assert_masked("got eyJ#{@body}.#{@body}.#{@body}.", [@body])

    value = String.duplicate("hunter2", 3)

    for text <- [
          "Authorization: Bearer #{value}\n",
          "postgres://admin:#{value}@db:5432/app",
          ~s({"password": "#{value}"}),
          "AWS_SECRET_ACCESS_KEY=#{value}\n",
          "Api-Key: '#{value}'",
          ~s({"SecretAccessKey": "#{value}"}),
          ~s({"apiKey": "#{value}"}),
          ~s(secretKey = "#{value}"),
          "APIKEY=#{value}\n",
          ~s(%{"password" => "#{value}"}),
          ~s(password := "#{value}")
        ] do
      assert_masked(text, [value])
    end
  end

  test "masks private keys, whole, cut short, or with the head cut off" do
    for text <- [
          "#{@begin_key}\n#{@line}\n#{@tail}\n#{@end_key}\nafter\n",
          "#{@begin_key}\nProc-Type: 4,ENCRYPTED\n\n#{@line}\n#{@tail}\n#{@end_key}\n",
          ~s({"private_key": "#{@begin_key}\\n#{@line}\\n#{@tail}\\n#{@end_key}\\n"}),
          "#{@begin_key}\n#{@line}\n#{@tail}\n",
          "#{@line}\n#{@tail}\n#{@end_key}\n"
        ] do
      assert_masked(text, [@line, @tail])
    end
  end

  test "leaves hashes, identifiers and code alone" do
    for text <- [
          "sha256: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08\n",
          "commit 3f786850e387550fdab836ed7e6dc881de23001b\n",
          "id 550e8400-e29b-41d4-a716-446655440000\n",
          ~s|API_KEY = System.get_env("X")\n|,
          "token = Base.url_encode64(bytes)\n",
          "token = conn.assigns.session_token_v2\n",
          ~S|token: "#{state.token}"| <> "\n",
          ~s|TOKEN="$GITHUB_TOKEN"\n|,
          ~s|token: "{{.Values.token}}"\n|,
          ~s|token: "COSMO_NOMAD_TOKEN"\n|,
          "token = session_token_v2\n",
          "token = OAuth2PasswordBearer\n",
          ~s|header = "#{@begin_key}"\ndo_something_with_it()\n|
        ] do
      assert Redact.scrub(text) == text
    end
  end

  test "masks identifier-shaped passwords outside code" do
    for {text, secret} <- [
          {"PASSWORD=Summer2024Password\n", "Summer2024Password"},
          {"password: Summer2024Password\n", "Summer2024Password"},
          {"DB_PASSWORD=correct_horse_battery_staple42\n", "correct_horse_battery_staple42"}
        ] do
      assert_masked(text, [secret])
    end
  end

  test "masks longer key names, punctuated passwords and PGP key blocks" do
    value = "q7Rk2mV9xLp4Tn8sWz3b"

    for name <- ~w(SECRET_KEY_BASE PRIVATE_KEY SUBSTRATE_TOKEN_GROK_BOT SMTP_PASS DB_PWD) do
      assert_masked("#{name}=#{value}\n", [value])
    end

    for {text, secret} <- [
          {"DB_PASSWORD=Xy7!kLm9@Qp2$Rt5vB8n\n", "Rt5vB8n"},
          {"password = SuperSecret2024Pass\n", "SuperSecret2024Pass"},
          {"-----BEGIN " <> "PGP PRIVATE KEY BLOCK-----\nVersion: 2\n\n#{@line}\n", @line}
        ] do
      assert_masked(text, [secret])
    end
  end

  test "masks a quoted passphrase with spaces" do
    phrase = "correct horse battery staple"

    for text <- [~s(password: "#{phrase}"\n), ~s({"client_secret": "#{phrase}"})] do
      assert_masked(text, [phrase, "horse"])
    end
  end

  test "leaves source references and key-naming constants alone" do
    for text <- [
          "secret_key: Ed25519SecretKey,\n",
          "def f(token: OAuth2PasswordBearer):\n",
          "requests.get(url, auth_token=oauth2_access_token)\n",
          ~s(ExpiredToken => "expired_token",\n),
          ~s(%{invalid_token: "token_is_invalid_or_expired"}\n)
        ] do
      assert Redact.scrub(text) == text
    end
  end

  test "masks a token in input that is not UTF-8" do
    head = <<0xFF, 0xFE, " ghp_">>
    text = head <> String.duplicate("a", 36) <> <<0x80>>

    assert Redact.scrub(text) == head <> String.duplicate("*", 36) <> <<0x80>>
  end

  test "deep/1 scrubs nested text and masks whole what a key names secret" do
    token = "ghp_" <> @body

    term = %{
      "args" => [%{"command" => "push " <> token, "Authorization" => "opaque value"}],
      api_key: ["k1"],
      budgets: %{"max_turn_tokens" => 10}
    }

    assert %{
             "args" => [%{"command" => command, "Authorization" => "************"}],
             api_key: ["**"],
             budgets: %{"max_turn_tokens" => 10}
           } = Redact.deep(term)

    refute command =~ @body
    assert Redact.deep({:boom, token}) == {:boom, Redact.scrub(token)}
  end
end
