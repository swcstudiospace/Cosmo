defmodule CosmoHost.Web.Guard do
  @moduledoc """
  Which addresses the web tools may reach: public HTTP and HTTPS only.

  Every address a name resolves to must be public, and the connection is made to
  the address that was checked, so a name cannot be re-pointed between the check
  and the request. Loopback, private, link-local, carrier-grade NAT (which
  covers Tailscale), documentation, multicast and reserved ranges are refused,
  and so is any IPv6 address outside global unicast.
  """

  import Bitwise

  @type target :: %{uri: URI.t(), host: String.t(), address: :inet.ip_address()}

  @doc "Check one URL and resolve the address to connect to."
  @spec check(term()) :: {:ok, target()} | {:error, String.t()}
  def check(url) when is_binary(url) and byte_size(url) <= 4096 do
    with {:ok, uri} <- parse(url),
         {:ok, addresses} <- resolve(uri.host),
         :ok <- all_public(addresses) do
      {:ok, %{uri: uri, host: uri.host, address: hd(addresses)}}
    end
  end

  def check(_url), do: {:error, "url must be a string of at most 4096 bytes"}

  @doc "Is this a public unicast address?"
  @spec public?(:inet.ip_address()) :: boolean()
  def public?({a, b, c, _d}) do
    not (a in [0, 10, 127] or a >= 224 or
           (a == 100 and b in 64..127) or
           (a == 169 and b == 254) or
           (a == 172 and b in 16..31) or
           (a == 192 and b == 168) or
           (a == 192 and b == 0 and c in [0, 2]) or
           (a == 192 and b == 88 and c == 99) or
           (a == 198 and b in [18, 19]) or
           (a == 198 and b == 51 and c == 100) or
           (a == 203 and b == 0 and c == 113))
  end

  def public?({a, b, _, _, _, _, _, _}) do
    # Global unicast is 2000::/3. Teredo, 6to4 and documentation prefixes inside
    # it can carry a private IPv4 address or lead nowhere.
    (a &&& 0xE000) == 0x2000 and a != 0x2002 and not (a == 0x2001 and b in [0, 0x0DB8])
  end

  defp parse(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = uri}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, uri}

      {:ok, %URI{userinfo: userinfo}} when is_binary(userinfo) ->
        {:error, "a url with a user name or password is refused"}

      _ ->
        {:error, "url must be an absolute http or https address"}
    end
  end

  defp resolve(host) do
    case resolver().(host) do
      [] -> {:error, "#{host} does not resolve"}
      addresses -> {:ok, addresses}
    end
  end

  defp resolver do
    Application.get_env(:cosmo_host, :web, [])[:resolver] || (&lookup/1)
  end

  defp lookup(host) do
    name = String.to_charlist(host)

    case :inet.parse_strict_address(name) do
      {:ok, address} ->
        [address]

      {:error, _} ->
        Enum.flat_map([:inet, :inet6], fn family ->
          case :inet.getaddrs(name, family) do
            {:ok, addresses} -> addresses
            {:error, _} -> []
          end
        end)
    end
  end

  # `:allow` names addresses exempt from the public rule; only tests set it.
  defp all_public(addresses) do
    allowed = Application.get_env(:cosmo_host, :web, [])[:allow] || []

    if Enum.all?(addresses, &(&1 in allowed or public?(&1))),
      do: :ok,
      else: {:error, "the address is not public"}
  end
end
