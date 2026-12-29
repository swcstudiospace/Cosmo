# Wave 4 workflow verification (owner requirement, 2026-12-30):
# exercise app_tools_load end-to-end in its business workflow
# against the booted host, through the served surface
# (CosmoHost.KeptTools), and print every input/output as a receipt.
#
# Run: MIX_ENV=dev mix run scripts/w4_workflow_check.exs

alias CosmoHost.KeptTools
alias CosmoHost.ToolPacks

defmodule W4Check do
  def show(label, value) do
    IO.puts("== #{label}")
    IO.inspect(value, limit: :infinity, printable_limit: :infinity)
    value
  end

  def ok_result({:ok, envelope}), do: envelope["result"]
  def err_text({:error, envelope}) when is_map(envelope), do: envelope["error"]
  def err_text({:error, text}) when is_binary(text), do: text

  def load(app, task, extra \\ %{}) do
    KeptTools.run(
      "app_tools_load",
      Map.merge(%{"app" => app, "task_id" => task, "approved" => true}, extra)
    )
  end
end

# 0. Roster before anything is mounted.
before_roster = KeptTools.served_tools()
W4Check.show("roster_before (#{length(before_roster)} tools)", before_roster)
true = "app_tools_load" in before_roster

# 1. Approval gate: no approval, nothing mounted.
W4Check.show(
  "app_tools_load without approval",
  W4Check.err_text(KeptTools.run("app_tools_load", %{"app" => "fixture_echo", "task_id" => "wf-1"}))
)

0 = ToolPacks.live_tools()

# 2. Mount a fixture pack per ticket.
{:ok, mount_env} = W4Check.load("fixture_echo", "wf-1")
W4Check.show("mount fixture_echo for ticket wf-1", mount_env)
{:ok, notes_env} = W4Check.load("fixture_notes", "wf-1")
W4Check.show("mount fixture_notes for ticket wf-1", notes_env)
mounted_roster = KeptTools.served_tools()
W4Check.show("roster_while_mounted (#{length(mounted_roster)} tools)", mounted_roster)
true = "fixture_echo_ping" in mounted_roster
true = "fixture_notes_reverse" in mounted_roster

# 3. Actually call mounted pack tools through the served surface.
{:ok, ping} = KeptTools.run("fixture_echo_ping", %{"message" => "wave-4-live"})
W4Check.show("call fixture_echo_ping", ping)
"wave-4-live" = ping["result"]["pong"]

{:ok, add} = KeptTools.run("fixture_echo_add", %{"a" => 40, "b" => 2})
W4Check.show("call fixture_echo_add", add)
42 = add["result"]["sum"]

{:ok, rev} = KeptTools.run("fixture_notes_reverse", %{"text" => "packs"})
W4Check.show("call fixture_notes_reverse", rev)
"skcap" = rev["result"]["reversed"]

# 4. Dead-backend packs are not mounted as live.
for app <- ["desklanes", "kanbanos", "clippyos"] do
  W4Check.show("mount dead-backend pack #{app}", W4Check.err_text(W4Check.load(app, "wf-1")))
end

# 5. A >5-tool pack is refused at registration.
big_tools = for i <- 1..6, do: %{"name" => "wf_big_#{i}", "handler" => {CosmoHost.ToolPacks.FixtureTools, :ping}}

W4Check.show(
  "register 6-tool pack",
  ToolPacks.register_pack(%{"app" => "wf_big", "backend" => "fixture", "tools" => big_tools})
)

# 6. Ceiling: register + mount four 5-tool packs (20 live), then
#    one more mount must be refused, not silently exceeded.
for app <- ["wf_ceil_a", "wf_ceil_b", "wf_ceil_c", "wf_ceil_d"] do
  tools = for i <- 1..5, do: %{"name" => "#{app}_#{i}", "handler" => {CosmoHost.ToolPacks.FixtureTools, :ping}}
  {:ok, _} = ToolPacks.register_pack(%{"app" => app, "backend" => "fixture", "tools" => tools})
end

# Unmount the two fixture packs first so the ceiling arithmetic is exact.
{:ok, _} = W4Check.load("fixture_echo", "wf-1", %{"unload" => true})
{:ok, _} = W4Check.load("fixture_notes", "wf-1", %{"unload" => true})
0 = ToolPacks.live_tools()

for app <- ["wf_ceil_a", "wf_ceil_b", "wf_ceil_c", "wf_ceil_d"] do
  {:ok, env} = W4Check.load(app, "wf-ceil")
  W4Check.show("mount #{app}", env["result"])
end

20 = ToolPacks.live_tools()
W4Check.show("mount beyond ceiling (fixture_echo)", W4Check.err_text(W4Check.load("fixture_echo", "wf-ceil")))
20 = ToolPacks.live_tools()

for app <- ["wf_ceil_a", "wf_ceil_b", "wf_ceil_c", "wf_ceil_d"] do
  {:ok, _} = W4Check.load(app, "wf-ceil", %{"unload" => true})
end

# 7. Unmount everything: the served roster is exactly as before.
after_roster = KeptTools.served_tools()
W4Check.show("roster_after_unmount_all (#{length(after_roster)} tools)", after_roster)
true = after_roster == before_roster
0 = ToolPacks.live_tools()

{:error, refused} = KeptTools.run("fixture_echo_ping", %{"message" => "gone"})
W4Check.show("call fixture_echo_ping after unmount (refused)", refused)

IO.puts("W4 WORKFLOW CHECK: ALL ASSERTIONS PASSED")
