defmodule CosmoHost.VendorApi do
  @moduledoc """
  One bounded JSON request to a vendor's API with a secret header. TLS is
  verified, redirects are not followed, and the token is never put in an error.
  """

  alias CosmoHost.Web.Client

  @timeout_ms 20_000
  @max_bytes 4_194_304
  @loopback ["127.0.0.1", "localhost"]

  @type method :: :get | :post | :patch

  @doc """
  Send `body` (POST and PATCH) as JSON with a bearer token and decode the
  reply. A reply outside 2xx is an error naming the vendor, the status and the
  vendor's own message.
  """
  @spec request(String.t(), method(), String.t(), String.t(), map() | nil) ::
          {:ok, term()} | {:error, String.t()}
  def request(vendor, method, url, token, body \\ nil) do
    auth = {"authorization", "Bearer " <> token}

    with {:ok, status, reply} <- exchange(vendor, method, url, auth, body) do
      if status in 200..299,
        do: {:ok, reply},
        else: {:error, refusal(vendor, status, reply)}
    end
  end

  @doc "The error `request/5` gives for a reply outside 2xx."
  @spec refusal(String.t(), pos_integer(), term()) :: String.t()
  def refusal(vendor, status, reply), do: "#{vendor} answered #{status}#{message(reply)}"

  @doc """
  `request/5` for a caller that reads the status itself, or whose vendor takes
  the secret in another header than `authorization`.
  """
  @spec exchange(String.t(), method(), String.t(), {String.t(), String.t()}, map() | nil) ::
          {:ok, pos_integer(), term()} | {:error, String.t()}
  def exchange(vendor, method, url, auth, body \\ nil) do
    with :ok <- encrypted(vendor, url), do: send_request(vendor, method, url, auth, body)
  end

  # Plain HTTP would put the token on the wire; only a local test server may.
  defp encrypted(vendor, url) do
    case URI.parse(url) do
      %URI{scheme: "https"} -> :ok
      %URI{scheme: "http", host: host} when host in @loopback -> :ok
      _ -> {:error, "#{vendor} must be reached over https"}
    end
  end

  defp send_request(vendor, method, url, {name, secret}, body) do
    headers = [
      {String.to_charlist(name), String.to_charlist(secret)},
      {~c"user-agent", ~c"cosmo-host/1"},
      {~c"accept", ~c"application/json"}
    ]

    address = String.to_charlist(url)

    request =
      case method do
        :get -> {address, headers}
        _write -> {address, headers, ~c"application/json", Jason.encode!(body || %{})}
      end

    options = [
      timeout: @timeout_ms,
      connect_timeout: 8_000,
      autoredirect: false,
      ssl: Client.tls(URI.parse(url).host)
    ]

    case :httpc.request(method, request, options, body_format: :binary) do
      {:ok, {{_version, status, _phrase}, _headers, reply}} when byte_size(reply) <= @max_bytes ->
        {:ok, status, decode(reply)}

      {:ok, _} ->
        {:error, "#{vendor} sent more than #{@max_bytes} bytes"}

      {:error, _reason} ->
        {:error, "#{vendor} could not be reached"}
    end
  end

  defp decode(reply) do
    case Jason.decode(reply) do
      {:ok, value} -> value
      {:error, _} -> nil
    end
  end

  defp message(%{"error" => %{"message" => message}}) when is_binary(message),
    do: ": " <> String.slice(message, 0, 200)

  # GitHub names its error at the top level.
  defp message(%{"message" => message}) when is_binary(message),
    do: ": " <> String.slice(message, 0, 200)

  defp message(_reply), do: ""
end
