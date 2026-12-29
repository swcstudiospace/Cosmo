defmodule CosmoHost.Lsp.Servers do
  @moduledoc """
  The language-server registry for the LSP broker (Cosmo LSP B1).

  Adopted 1:1 from the omp-polyglot plugin's `lsp.json` (the estate's
  measured server catalogue): server ids, commands, args, file types,
  root markers and warmup timeouts are carried over unchanged. Two
  rows are adopted but disabled in v1, per the B1 design: the PHP row
  (`intelephense`, a proprietary freemium server) and the C# row
  (`csharp-ls`, whose executable is also absent on Texas). The only
  host-side addition is per-server environment: `rust-analyzer` is
  pinned to the one Texas toolchain that carries the component
  (`RUSTUP_TOOLCHAIN=nightly-2026-12-14`, measured in B0).

  A deployment may replace the whole registry with the
  `:cosmo_host, :lsp_servers` application env (a list of maps in this
  same shape); the broker's tests use that seam to register a fixture
  server. Nothing else about a row is interpreted loosely: a row the
  broker cannot spawn is reported `unavailable`, never faked.
  """

  @registry [
    %{
      id: "typescript-language-server",
      command: "typescript-language-server",
      args: ["--stdio"],
      file_types: [".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs"],
      root_markers: ["package.json", "tsconfig.json", "jsconfig.json", "*.ts", ".git"],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: true
    },
    %{
      id: "pyright",
      command: "pyright-langserver",
      args: ["--stdio"],
      file_types: [".py", ".pyi"],
      root_markers: [
        "pyproject.toml",
        "setup.py",
        "setup.cfg",
        "requirements.txt",
        "*.py",
        ".git"
      ],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: true
    },
    %{
      id: "rust-analyzer",
      command: "rust-analyzer",
      args: [],
      file_types: [".rs"],
      root_markers: ["Cargo.toml", "*.rs", ".git"],
      warmup_timeout_ms: nil,
      env: %{"RUSTUP_TOOLCHAIN" => "nightly-2026-12-14"},
      enabled: true
    },
    %{
      id: "elixirls",
      command: "elixir-ls",
      args: [],
      file_types: [".ex", ".exs", ".heex", ".eex"],
      root_markers: ["mix.exs", "mix.lock"],
      warmup_timeout_ms: 60_000,
      env: %{},
      enabled: true
    },
    %{
      id: "elp",
      command: "elp",
      args: ["server"],
      file_types: [".erl", ".hrl"],
      root_markers: [
        "rebar.config",
        "rebar.config.script",
        ".elp.toml",
        "erlang.mk",
        "rebar.lock"
      ],
      warmup_timeout_ms: 30_000,
      env: %{},
      enabled: true
    },
    %{
      id: "rattle-lsp",
      command: "rattle-lsp",
      args: [],
      file_types: [".rt"],
      root_markers: ["MODULE.bazel", "BUILD.bazel", "*.rt", ".git"],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: true
    },
    %{
      id: "antt",
      command: "antt",
      args: ["lsp", "--stdio"],
      file_types: [".antt"],
      root_markers: ["antt-project.json", "MODULE.bazel", "BUILD.bazel", "*.antt", ".git"],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: true
    },
    %{
      id: "intelephense",
      command: "intelephense",
      args: ["--stdio"],
      file_types: [".php"],
      root_markers: ["composer.json", "index.php", "*.php", ".git"],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: false
    },
    %{
      id: "csharp-ls",
      command: "csharp-ls",
      args: [],
      file_types: [".cs"],
      root_markers: ["*.sln", "*.csproj", "*.cs", "global.json", ".git"],
      warmup_timeout_ms: nil,
      env: %{},
      enabled: false
    }
  ]

  @doc "Every registry row, in registry order."
  def all do
    case Application.get_env(:cosmo_host, :lsp_servers) do
      rows when is_list(rows) -> Enum.map(rows, &normalize/1)
      _ -> @registry
    end
  end

  @doc "One registry row by server id, or nil."
  def get(server_id) when is_binary(server_id) do
    Enum.find(all(), &(&1.id == server_id))
  end

  @doc "The enabled registry row that serves this file path, by extension, or nil."
  def for_path(path) when is_binary(path) do
    ext = path |> Path.extname() |> String.downcase()
    Enum.find(all(), &(ext in &1.file_types and &1.enabled))
  end

  @doc "True when the row's executable resolves on the current PATH."
  def executable_available?(%{command: command}) do
    System.find_executable(command) != nil
  end

  # Rows supplied through application env may use string keys (config
  # files) or atom keys (tests); both land in the one internal shape.
  # The fetch is presence-aware: a present `false` (an atom-keyed
  # `enabled: false`, say) must survive — a `||` chain would
  # collapse it to the string-keyed miss and resurrect the row.
  defp normalize(row) do
    get = fn key ->
      cond do
        Map.has_key?(row, key) -> Map.get(row, key)
        Map.has_key?(row, Atom.to_string(key)) -> Map.get(row, Atom.to_string(key))
        true -> nil
      end
    end

    %{
      id: get.(:id),
      command: get.(:command),
      args: get.(:args) || [],
      file_types: get.(:file_types) || get.(:fileTypes) || [],
      root_markers: get.(:root_markers) || get.(:rootMarkers) || [],
      warmup_timeout_ms: get.(:warmup_timeout_ms) || get.(:warmupTimeoutMs),
      env: get.(:env) || %{},
      enabled: get.(:enabled) != false
    }
  end
end
