defmodule CodexWrapper.Commands.QueueTest do
  # Sets the application's token env allowlist, so it cannot run async.
  use ExUnit.Case, async: false

  alias CodexWrapper.Commands.Queue
  alias CodexWrapper.Config

  @moduletag :tmp_dir

  setup do
    previous = Application.fetch_env(:codex_wrapper, :remote_auth_token_envs)
    Application.put_env(:codex_wrapper, :remote_auth_token_envs, ["TOKEN"])

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:codex_wrapper, :remote_auth_token_envs, value)
        :error -> Application.delete_env(:codex_wrapper, :remote_auth_token_envs)
      end
    end)
  end

  test "args/1 sends thread and message as --flag=value" do
    assert Queue.args(Queue.new("thread-A", "-also lint")) ==
             ["queue", "--thread=thread-A", "--message=-also lint"]
  end

  test "args/1 emits each local option" do
    command =
      Queue.new("t", "m",
        resume: true,
        profile: "ci",
        cd: "/repo",
        strict_config: true,
        config: "a=1",
        enable: "x",
        disable: ["y"]
      )

    assert Queue.args(command) ==
             ["queue", "--thread=t", "--message=m", "--resume", "--profile=ci"] ++
               ["--cd=/repo", "--strict-config", "-c", "a=1", "--enable=x", "--disable=y"]
  end

  test "args/1 emits the remote options" do
    command =
      Queue.new("t", "m", resume: true, remote: "unix://", remote_auth_token_env: "TOKEN")

    assert Queue.args(command) ==
             ["queue", "--thread=t", "--message=m", "--resume", "--remote=unix://"] ++
               ["--remote-auth-token-env=TOKEN"]
  end

  test "new/3 rejects :remote together with :cd" do
    for opts <- [[remote: "unix://", cd: "/repo"], [cd: "/repo", remote: "unix://"]] do
      assert_raise ArgumentError, ~r/:remote and :cd cannot be combined/, fn ->
        Queue.new("t", "m", opts)
      end
    end
  end

  test "new/3 raises for options codex queue no longer accepts" do
    for option <- [
          model: "gpt-5",
          sandbox: :read_only,
          local_provider: "ollama",
          add_dir: "/a",
          oss: true,
          approve_for_me: true,
          dangerously_bypass_approvals_and_sandbox: true,
          dangerously_bypass_hook_trust: true
        ] do
      assert_raise ArgumentError, ~r/was removed from Commands.Queue/, fn ->
        Queue.new("t", "m", [option])
      end
    end
  end

  test "removed boolean options set to false emit nothing" do
    command =
      Queue.new("t", "m",
        oss: false,
        approve_for_me: false,
        dangerously_bypass_approvals_and_sandbox: false,
        dangerously_bypass_hook_trust: false,
        resume: false
      )

    assert Queue.args(command) == ["queue", "--thread=t", "--message=m"]
  end

  test "a token env name off the allowlist is rejected without echoing it" do
    error =
      assert_raise ArgumentError, ~r/remote_auth_token_envs/, fn ->
        Queue.new("t", "m", remote_auth_token_env: "sk-secret.value")
      end

    refute error.message =~ "secret"
  end

  test "new/3 rejects bad input" do
    assert_raise ArgumentError, ~r/non-empty thread/, fn -> Queue.new("", "m") end
    assert_raise ArgumentError, ~r/non-empty thread/, fn -> Queue.new("t", nil) end

    assert_raise ArgumentError, ~r/unknown option :images/, fn ->
      Queue.new("t", "m", images: "a.png")
    end

    assert_raise ArgumentError, ~r/unknown option :worktree/, fn ->
      Queue.new("t", "m", worktree: true)
    end

    assert_raise ArgumentError, ~r/invalid value/, fn -> Queue.new("t", "m", resume: "yes") end
    assert_raise ArgumentError, ~r/invalid value/, fn -> Queue.new("t", "m", enable: []) end
  end

  test "add/4 returns trimmed output, or the exit and output", %{tmp_dir: dir} do
    ok = Path.join(dir, "ok")
    File.write!(ok, "#!/bin/sh\necho queued\n")
    File.chmod!(ok, 0o755)
    assert Queue.add(Config.new(binary: ok), "t", "m") == {:ok, "queued"}

    bad = Path.join(dir, "bad")
    File.write!(bad, "#!/bin/sh\necho 'Error: no rollout found'\nexit 1\n")
    File.chmod!(bad, 0o755)
    assert {:error, {:exit, 1, output}} = Queue.add(Config.new(binary: bad), "t", "m")
    assert output =~ "no rollout found"
  end
end
