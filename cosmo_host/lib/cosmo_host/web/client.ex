defmodule CosmoHost.Web.Client do
  @moduledoc """
  A bounded GET over `:httpc`: every hop is checked by `CosmoHost.Web.Guard`,
  the connection goes to the checked address with TLS verified against the
  name, redirects are followed here, and the body stops at a byte limit.
  """

  alias CosmoHost.Web.Guard

  @profile :cosmo_web
  @max_redirects 5
  @timeout_ms 20_000
  @redirects [301, 302, 303, 307, 308]

  @type response :: %{
          status: non_neg_integer(),
          url: String.t(),
          headers: %{String.t() => String.t()},
          body: binary(),
          truncated: boolean()
        }

  @doc """
  Fetch a public URL, keeping at most `limit` bytes of the body. With
  `follow: false` a redirect is returned as it is.
  """
  @spec get(String.t(), pos_integer(), keyword()) :: {:ok, response()} | {:error, String.t()}
  def get(url, limit, opts \\ []) do
    ensure_profile()
    deadline = System.monotonic_time(:millisecond) + @timeout_ms

    # Its own process: a late reply or stream part dies with it.
    redirects = if Keyword.get(opts, :follow, true), do: @max_redirects, else: :none
    task = Task.async(fn -> follow(url, limit, deadline, redirects) end)

    case Task.yield(task, @timeout_ms + 1_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, "the request timed out"}
    end
  end

  defp follow(url, limit, deadline, redirects) do
    with {:ok, target} <- Guard.check(url),
         {:ok, response} <- request(target, limit, deadline) do
      redirected = redirects != :none and response.status in @redirects

      case {redirected, response.headers["location"]} do
        {true, location} when is_binary(location) and redirects > 0 ->
          next = target.uri |> URI.merge(location) |> URI.to_string()
          follow(next, limit, deadline, redirects - 1)

        {true, location} when is_binary(location) ->
          {:error, "too many redirects"}

        _ ->
          {:ok, Map.put(response, :url, URI.to_string(target.uri))}
      end
    end
  end

  defp request(%{uri: uri, host: host, address: address}, limit, deadline) do
    headers = [
      {~c"host", String.to_charlist(authority(uri))},
      {~c"user-agent", ~c"cosmo-host-web/1"},
      {~c"accept",
       ~c"text/html,application/xhtml+xml,application/json,text/plain;q=0.9,*/*;q=0.5"},
      {~c"accept-encoding", ~c"identity"},
      {~c"connection", ~c"close"}
    ]

    pinned = %{uri | host: address |> :inet.ntoa() |> to_string(), authority: nil}
    pinned = URI.to_string(%{pinned | fragment: nil})

    http_options = [
      autoredirect: false,
      connect_timeout: 8_000,
      timeout: remaining(deadline),
      ssl: tls(host)
    ]

    options = [sync: false, stream: :self, body_format: :binary]

    case :httpc.request(
           :get,
           {String.to_charlist(pinned), headers},
           http_options,
           options,
           @profile
         ) do
      {:ok, ref} -> receive_reply(ref, limit, deadline)
      {:error, reason} -> failed(reason)
    end
  end

  # `:httpc` streams a 200 or 206; any other status arrives whole.
  defp receive_reply(ref, limit, deadline) do
    receive do
      {:http, {^ref, :stream_start, headers}} ->
        receive_stream(ref, limit, deadline, headers, [], 0)

      {:http, {^ref, {{_version, status, _phrase}, headers, body}}} ->
        {:ok, response(status, headers, IO.iodata_to_binary(body), limit)}

      {:http, {^ref, {:error, reason}}} ->
        failed(reason)
    after
      remaining(deadline) -> {:error, "the request timed out"}
    end
  end

  defp receive_stream(ref, limit, deadline, headers, parts, size) do
    receive do
      {:http, {^ref, :stream, part}} when size + byte_size(part) > limit ->
        :httpc.cancel_request(ref, @profile)
        body = IO.iodata_to_binary([parts, part])
        {:ok, response(200, headers, body, limit)}

      {:http, {^ref, :stream, part}} ->
        receive_stream(ref, limit, deadline, headers, [parts, part], size + byte_size(part))

      {:http, {^ref, :stream_end, _headers}} ->
        {:ok, response(200, headers, IO.iodata_to_binary(parts), limit)}

      {:http, {^ref, {:error, reason}}} ->
        failed(reason)
    after
      remaining(deadline) -> {:error, "the request timed out"}
    end
  end

  defp response(status, headers, body, limit) do
    %{
      status: status,
      headers:
        Map.new(headers, fn {name, value} ->
          {name |> to_string() |> String.downcase(), to_string(value)}
        end),
      body: binary_part(body, 0, min(byte_size(body), limit)),
      truncated: byte_size(body) > limit
    }
  end

  defp failed(reason), do: {:error, "the request failed: #{inspect(reason, limit: 5)}"}

  defp authority(%URI{host: host, port: port, scheme: scheme}) do
    host = if String.contains?(host, ":"), do: "[#{host}]", else: host
    if port == URI.default_port(scheme), do: host, else: "#{host}:#{port}"
  end

  @doc "Client TLS options that verify the peer against `host`."
  @spec tls(String.t()) :: keyword()
  def tls(host) do
    base = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 5,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :inet.parse_strict_address(String.to_charlist(host)) do
      {:ok, _} -> base
      {:error, _} -> [{:server_name_indication, String.to_charlist(host)} | base]
    end
  end

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  # A profile of its own: no proxy, cookies or kept connections from other users
  # of `:httpc` in this node.
  defp ensure_profile do
    case :inets.start(:httpc, profile: @profile) do
      {:ok, _} ->
        :ok = :httpc.set_options([ipfamily: :inet6fb4, max_keep_alive_length: 0], @profile)

      {:error, {:already_started, _}} ->
        :ok
    end
  end
end
