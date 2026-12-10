defmodule CodexWrapper.DuplexSessionPortTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.{Config, DuplexSession}
  alias CodexWrapper.DuplexSession.Adapter.Port, as: PortAdapter

  @fake Path.expand("../fixtures/fake_codex_app_server.sh", __DIR__)

  test "runs a turn against a codex app-server double" do
    {:ok, session} = DuplexSession.start_link(config: Config.new(binary: @fake))

    assert DuplexSession.thread_id(session) == "thr_port"
    assert DuplexSession.initialize_response(session)["userAgent"] == "fake/1.0"

    assert {:ok, result} = DuplexSession.send(session, "ping")
    assert result.status == :completed
    assert result.final_response == "pong"

    assert :ok = DuplexSession.stop(session)
  end

  test "reports the exit status and the stderr tail" do
    Process.flag(:trap_exit, true)
    {:ok, session} = DuplexSession.start_link(config: Config.new(binary: @fake))
    :ok = DuplexSession.subscribe(session)

    assert :ok = DuplexSession.notify(session, "test/exit")

    assert_receive {:codex, {:exit, %{reason: {:exit_status, 3}, stderr: stderr}}}, 5_000
    assert stderr =~ "fake app-server starting"
    assert stderr =~ "fake app-server exiting"
    assert_receive {:EXIT, ^session, {:shutdown, {:exit_status, 3}}}
  end

  test "fails to start when the executable is missing" do
    Process.flag(:trap_exit, true)
    config = Config.new(binary: "/nonexistent/codex")

    assert {:error, {:executable_not_found, "/nonexistent/codex"}} =
             DuplexSession.start_link(config: config)
  end

  test "lifeline_args/1 passes the pid as an argument and checks it before each signal" do
    assert ["-c", script, _name, "4242"] = PortAdapter.lifeline_args(4242)

    for signal <- ["INT", "TERM", "KILL"] do
      assert script =~ ~s(kill -0 "$t" || exit 0\nkill -s #{signal} "$t")
    end
  end
end
