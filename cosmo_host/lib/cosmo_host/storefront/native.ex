defmodule CosmoHost.Storefront.Native do
  @moduledoc """
  Shared JSON plumbing for the storefront Rust crates
  (`CosmoHost.Storefront.Native.Margin` / `.Match` / `.Compliance` /
  `.Tags` / `.Upsell`, DESIGN §5).

  Every crate function takes a JSON string and returns a JSON
  string: the evaluation on success, or `{"error": "..."}` naming
  the exact missing/invalid input. `call/2` encodes the params,
  invokes the crate function and decodes the result into the host's
  `{:ok, map} | {:error, binary}` shape.
  """

  @doc "Encode params, call a crate JSON function, decode its result."
  @spec call((binary() -> binary()), map()) :: {:ok, map()} | {:error, binary()}
  def call(fun, params) when is_function(fun, 1) and is_map(params) do
    params
    |> Jason.encode!()
    |> fun.()
    |> decode()
  end

  @doc "Decode a crate JSON result into the host result shape."
  @spec decode(binary()) :: {:ok, map()} | {:error, binary()}
  def decode(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{"error" => error}} when is_binary(error) -> {:error, error}
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _other} -> {:error, "storefront crate returned a non-object JSON result"}
      {:error, _} -> {:error, "storefront crate returned non-JSON output"}
    end
  end
end
