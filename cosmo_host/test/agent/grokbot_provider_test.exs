defmodule CosmoHost.Agent.GrokBotProviderTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Provider
  alias CosmoHost.Agent.Provider.{GrokBot, Muse}
  alias CosmoHost.SessionProvider

  defmodule FakeGrokBotSession do
    def submit(prompt, opts) do
      if pid = Application.get_env(:cosmo_host, :fake_gb_observer),
        do: send(pid, {:submitted, prompt, opts})

      case Application.get_env(:cosmo_host, :fake_gb_submit_mode, :ok) do
        :ok ->
          {:ok, "gb-dsp-fake"}

        :unconfigured ->
          {:error,
           {:create_failed, 422,
            %{
              "error_code" => "WEBHOOK_UNCONFIGURED",
              "detail" => "Grok Bot webhook is not configured (webhook_url_missing)"
            }}}

        :missing_token ->
          {:error, {:token_unreadable, "/tmp/missing-token"}}

        :capacity ->
          {:error, {:create_failed, 429, %{"error_code" => "CAPACITY_BOUND"}}}

        :transport ->
          {:error, {:create_transport, :econnrefused}}
      end
    end

    def fetch(id, opts \\ []) do
      if pid = Application.get_env(:cosmo_host, :fake_gb_observer),
        do: send(pid, {:fetched, id, opts})

      case Application.fetch_env!(:cosmo_host, :fake_gb_mode) do
        :complete ->
          {:ok, %{"status" => "completed", "result" => %{"text" => "grokbot done"}}}

        :fail ->
          {:ok, %{"status" => "failed", "transient" => false}}

        :transient_fail ->
          {:ok, %{"status" => "failed", "transient" => true}}

        :unconfigured_meta ->
          {:ok,
           %{"status" => "failed", "error_code" => "WEBHOOK_UNCONFIGURED", "error" => "missing"}}

        :raw ->
          {:ok, %{"status" => "completed", "result" => %{"text" => ~s({"score": 1})}}}

        :hang ->
          {:ok, %{"status" => "queued"}}
      end
    end

    def fetch_events(_id, _opts \\ []), do: []
  end

  setup do
    unless Process.whereis(CosmoHost.Agent.TaskSupervisor) do
      start_supervised!({Task.Supervisor, name: CosmoHost.Agent.TaskSupervisor})
    end

    Application.put_env(:cosmo_host, :agent_grokbot_session, FakeGrokBotSession)
    Application.put_env(:cosmo_host, :agent_grokbot_poll_ms, 10)
    Application.put_env(:cosmo_host, :fake_gb_submit_mode, :ok)

    on_exit(fn ->
      for key <- [
            :agent_grokbot_session,
            :agent_grokbot_poll_ms,
            :agent_grokbot_window_ms,
            :fake_gb_mode,
            :fake_gb_submit_mode,
            :fake_gb_observer
          ] do
        Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  defp mode(m), do: Application.put_env(:cosmo_host, :fake_gb_mode, m)

  defp submit do
    ref = make_ref()

    request = %{
      session_id: "agt-0000000000000001",
      turn: 1,
      messages: [%{role: "user", content: "hi"}],
      tools: [],
      nudge: false
    }

    {GrokBot.request(request, self(), ref), ref}
  end

  test "per-work-order provider resolution defaults to Muse and accepts Grok Bot" do
    assert {:ok, :muse} == SessionProvider.resolve_provider(nil)
    assert {:ok, :muse} == SessionProvider.resolve_provider(:muse)
    assert {:ok, :muse} == SessionProvider.resolve_provider("muse")
    assert {:ok, :muse} == SessionProvider.resolve_provider("muse-session-provider")
    assert {:ok, :grokbot} == SessionProvider.resolve_provider(:grokbot)
    assert {:ok, :grokbot} == SessionProvider.resolve_provider("grokbot")
    assert {:ok, :grokbot} == SessionProvider.resolve_provider("grok-bot")
    assert {:ok, :grokbot} == SessionProvider.resolve_provider("grokbot-session-provider")
    assert {:error, {:unknown_provider, "other"}} == SessionProvider.resolve_provider("other")

    assert {:ok, Muse} == Provider.resolve("muse")
    assert {:ok, GrokBot} == Provider.resolve("grokbot")
    assert {:ok, Provider.default()} == Provider.resolve(nil)
    assert {:error, :invalid_provider} == Provider.resolve("unknown")
  end

  test "Muse defaults remain unchanged while Grok Bot uses its own defaults" do
    assert SessionProvider.base_url(:muse) == "http://127.0.0.1:18743"
    assert SessionProvider.base_url(:grokbot) == "http://127.0.0.1:18744"
    assert String.ends_with?(SessionProvider.token_path(), "/.omega-bridge/bridge-token")

    assert String.ends_with?(
             SessionProvider.token_path(:grokbot),
             "/.omega-host/grokbot-provider/bridge-token"
           )
  end

  test "completed Grok Bot dispatch passes provider: :grokbot and delivers text once" do
    mode(:complete)
    Application.put_env(:cosmo_host, :fake_gb_observer, self())
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:submitted, _prompt, opts}, 1_000
    assert Keyword.get(opts, :provider) == :grokbot
    assert_receive {:fetched, "gb-dsp-fake", fetch_opts}, 1_000
    assert Keyword.get(fetch_opts, :provider) == :grokbot

    assert_receive {:agent_model, ^ref, {:ok, %{stop: "end", text: "grokbot done", calls: []}}},
                   1_000

    refute_receive {:agent_model, ^ref, _}, 50
  end

  test "unconfigured webhook surfaces as clear non-transient failure" do
    Application.put_env(:cosmo_host, :fake_gb_submit_mode, :unconfigured)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, {:webhook_unconfigured, detail}}}, 1_000
    assert detail =~ "not configured"
  end

  test "missing bridge token surfaces as non-transient webhook_unconfigured" do
    Application.put_env(:cosmo_host, :fake_gb_submit_mode, :missing_token)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, {:webhook_unconfigured, _}}}, 1_000
  end

  test "transient failure maps to :unavailable and non-transient maps to :dispatch_failed" do
    mode(:transient_fail)
    assert {{:started, _pid}, ref1} = submit()
    assert_receive {:agent_model, ^ref1, {:error, :unavailable}}, 1_000

    mode(:fail)
    assert {{:started, _pid}, ref2} = submit()

    assert_receive {:agent_model, ^ref2, {:error, {:dispatch_failed, "gb-dsp-fake", "failed"}}},
                   1_000
  end

  test "capacity and transport errors follow the provider contract" do
    Application.put_env(:cosmo_host, :fake_gb_submit_mode, :capacity)
    assert {{:started, _pid}, ref1} = submit()
    assert_receive {:agent_model, ^ref1, {:error, {:capacity, _}}}, 1_000

    Application.put_env(:cosmo_host, :fake_gb_submit_mode, :transport)
    assert {{:started, _pid}, ref2} = submit()
    assert_receive {:agent_model, ^ref2, {:error, {:submit_failed, :transport}}}, 1_000
  end

  test "timeout returns :timeout" do
    mode(:hang)
    Application.put_env(:cosmo_host, :agent_grokbot_window_ms, 30)
    assert {{:started, _pid}, ref} = submit()
    assert_receive {:agent_model, ^ref, {:error, :timeout}}, 1_000
  end
end
