defmodule CosmoHost.WebToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools
  alias CosmoHost.Web.Guard

  defmodule Site do
    @behaviour Plug

    @impl true
    def init(options), do: options

    @impl true
    def call(%{request_path: "/page"} = conn, _options) do
      html = """
      <html><head><title> A  page </title><script>secret()</script></head>
      <body><nav>menu</nav><main><h1>Head</h1><p>Body <a href="/next">next</a></p></main></body></html>
      """

      conn |> Plug.Conn.put_resp_content_type("text/html") |> Plug.Conn.send_resp(200, html)
    end

    def call(%{request_path: "/moved"} = conn, _options),
      do: conn |> Plug.Conn.put_resp_header("location", "/page") |> Plug.Conn.send_resp(302, "")

    def call(%{request_path: "/inward"} = conn, _options) do
      conn
      |> Plug.Conn.put_resp_header("location", "http://169.254.169.254/latest")
      |> Plug.Conn.send_resp(302, "")
    end

    def call(%{request_path: "/loop"} = conn, _options),
      do: conn |> Plug.Conn.put_resp_header("location", "/loop") |> Plug.Conn.send_resp(302, "")

    def call(%{request_path: "/big"} = conn, _options),
      do: Plug.Conn.send_resp(conn, 200, String.duplicate("x", 2_500_000))

    def call(%{request_path: "/host"} = conn, _options),
      do: Plug.Conn.send_resp(conn, 200, Plug.Conn.get_req_header(conn, "host"))

    def call(%{request_path: "/search"} = conn, _options) do
      body =
        Jason.encode!(%{results: [%{title: "One", url: "https://one.example", content: "c"}]})

      Plug.Conn.send_resp(conn, 200, body)
    end

    def call(conn, _options), do: Plug.Conn.send_resp(conn, 404, "no such page")
  end

  setup do
    previous = Application.get_env(:cosmo_host, :web)
    search = Application.get_env(:cosmo_host, :web_search)

    server =
      start_supervised!({Bandit, plug: Site, port: 0, ip: {127, 0, 0, 1}, startup_log: false})

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    # `site.test` is the local fixture; every other name keeps the real rule.
    Application.put_env(:cosmo_host, :web,
      resolver: fn
        "site.test" -> [{127, 0, 0, 1}]
        "169.254.169.254" -> [{169, 254, 169, 254}]
      end,
      allow: [{127, 0, 0, 1}]
    )

    on_exit(fn ->
      restore(:web, previous)
      restore(:web_search, search)
    end)

    %{base: "http://site.test:#{port}", port: port}
  end

  defp restore(key, nil), do: Application.delete_env(:cosmo_host, key)
  defp restore(key, value), do: Application.put_env(:cosmo_host, key, value)

  defp run!(tool, args) do
    assert {:ok, %{"result" => result}} = KeptTools.run(tool, args)
    result
  end

  defp refused(tool, args) do
    assert {:error, %{"error" => error}} = KeptTools.run(tool, args)
    error
  end

  test "only public addresses are public" do
    for address <- ~w(0.0.0.0 10.1.2.3 100.64.0.1 127.0.0.1 169.254.169.254 172.16.0.1
                      192.168.1.1 224.0.0.1 255.255.255.255 ::1 :: fe80::1 fc00::1
                      ::ffff:127.0.0.1 64:ff9b::a00:1 2002:a00:1::1 2001:db8::1) do
      {:ok, parsed} = :inet.parse_strict_address(String.to_charlist(address))
      refute Guard.public?(parsed), "#{address} must be refused"
    end

    for address <- ~w(1.1.1.1 8.8.8.8 172.32.0.1 2606:4700:4700::1111) do
      {:ok, parsed} = :inet.parse_strict_address(String.to_charlist(address))
      assert Guard.public?(parsed), "#{address} must be allowed"
    end
  end

  test "a url that is not a plain public http address is refused" do
    for url <- ["file:///etc/passwd", "ftp://site.test/x", "http://user:pw@site.test/", "/page"] do
      assert is_binary(refused("web_fetch", %{"url" => url}))
    end

    assert refused("web_fetch", %{}) == "url must be a string"
  end

  test "fetch follows a redirect and names the address asked for", %{base: base, port: port} do
    result = run!("web_fetch", %{"url" => base <> "/moved"})
    assert result["status"] == 200
    assert result["url"] == base <> "/page"
    assert result["text"] =~ "<h1>Head</h1>"

    assert run!("web_fetch", %{"url" => base <> "/host"})["text"] == "site.test:#{port}"
    assert run!("web_fetch", %{"url" => base <> "/gone"})["status"] == 404
  end

  test "a redirect to a private address is refused, and so is a loop", %{base: base} do
    assert refused("web_fetch", %{"url" => base <> "/inward"}) == "the address is not public"
    assert refused("web_fetch", %{"url" => base <> "/loop"}) == "too many redirects"
  end

  test "a large body is cut", %{base: base} do
    result = run!("web_fetch", %{"url" => base <> "/big"})
    assert result["truncated"]
    assert byte_size(result["text"]) == 100_000
  end

  test "extract returns the readable part and absolute links", %{base: base} do
    result = run!("web_extract", %{"url" => base <> "/page"})
    assert result["title"] == "A page"
    assert result["text"] == "Head\nBody next"
    assert result["links"] == [base <> "/next"]
  end

  test "search needs a provider and returns its results", %{port: port} do
    Application.delete_env(:cosmo_host, :web_search)
    assert "web_search_not_configured" <> _ = refused("web_search", %{"query" => "cosmo"})

    Application.put_env(:cosmo_host, :web_search, searxng_url: "http://127.0.0.1:#{port}")

    assert run!("web_search", %{"query" => "cosmo"})["results"] == [
             %{"title" => "One", "url" => "https://one.example", "snippet" => "c"}
           ]
  end

  test "the web tools are sensitive reads" do
    for tool <- ~w(web_fetch web_extract web_search) do
      assert tool in KeptTools.sensitive_tools()
      refute tool in KeptTools.read_tools()
      refute tool in KeptTools.approval_required_tools()
    end
  end
end
