defmodule CosmoHost.ToolPacks.FixtureTools do
  @moduledoc """
  The fixture packs' tool handlers (Cosmo tool re-port Wave 4).

  Wave 0(b) recorded all three historical pack backends dead
  (ND-1), so the pack machinery is proven on fixture packs: small
  deterministic Elixir handlers with no external dependency, whose
  whole job is to be genuinely callable through the served
  surface while mounted — and genuinely uncallable once unmounted.
  """

  @doc "Echo a message back, proving the call reached the handler."
  def ping(args) do
    {:ok,
     %{
       "ok" => true,
       "pong" => args["message"] || "pong",
       "tool" => "fixture_echo_ping"
     }}
  end

  @doc "Add two integer args (`a` + `b`); non-integers are a structured error."
  def add(args) do
    with a when is_integer(a) <- args["a"],
         b when is_integer(b) <- args["b"] do
      {:ok, %{"ok" => true, "sum" => a + b, "tool" => "fixture_echo_add"}}
    else
      _ -> {:error, "invalid_args: fixture_echo_add requires integer \"a\" and \"b\""}
    end
  end

  @doc "Reverse the `text` arg."
  def reverse(args) do
    case args["text"] do
      text when is_binary(text) ->
        {:ok,
         %{"ok" => true, "reversed" => String.reverse(text), "tool" => "fixture_notes_reverse"}}

      _ ->
        {:error, "invalid_args: fixture_notes_reverse requires \"text\""}
    end
  end

  @doc "Upcase the `text` arg and append an exclamation mark."
  def shout(args) do
    case args["text"] do
      text when is_binary(text) ->
        {:ok,
         %{"ok" => true, "shouted" => String.upcase(text) <> "!", "tool" => "fixture_notes_shout"}}

      _ ->
        {:error, "invalid_args: fixture_notes_shout requires \"text\""}
    end
  end
end
