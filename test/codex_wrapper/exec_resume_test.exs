defmodule CodexWrapper.ExecResumeTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.ExecResume

  describe "new/0" do
    test "defaults" do
      exec = ExecResume.new()
      assert exec.session_id == nil
      assert exec.prompt == nil
      assert exec.last == false
      assert exec.all == false
      assert exec.model == nil
      assert exec.full_auto == false
      assert exec.dangerously_bypass_approvals_and_sandbox == false
      assert exec.skip_git_repo_check == false
      assert exec.ephemeral == false
      assert exec.json == false
      assert exec.output_last_message == nil
      assert exec.images == []
      assert exec.config_overrides == []
      assert exec.enabled_features == []
      assert exec.disabled_features == []
      assert exec.strict_config == false
      assert exec.ignore_user_config == false
      assert exec.ignore_rules == false
      assert exec.dangerously_bypass_hook_trust == false
    end
  end

  describe "builder functions" do
    test "session_id/2" do
      exec = ExecResume.new() |> ExecResume.session_id("abc-123")
      assert exec.session_id == "abc-123"
    end

    test "prompt/2" do
      exec = ExecResume.new() |> ExecResume.prompt("continue")
      assert exec.prompt == "continue"
    end

    test "last/1" do
      exec = ExecResume.new() |> ExecResume.last()
      assert exec.last == true
    end

    test "all/1" do
      exec = ExecResume.new() |> ExecResume.all()
      assert exec.all == true
    end

    test "model/2" do
      exec = ExecResume.new() |> ExecResume.model("o3")
      assert exec.model == "o3"
    end

    test "full_auto/1" do
      exec = ExecResume.new() |> ExecResume.full_auto()
      assert exec.full_auto == true
    end

    test "dangerously_bypass_approvals_and_sandbox/1" do
      exec = ExecResume.new() |> ExecResume.dangerously_bypass_approvals_and_sandbox()
      assert exec.dangerously_bypass_approvals_and_sandbox == true
    end

    test "skip_git_repo_check/1" do
      exec = ExecResume.new() |> ExecResume.skip_git_repo_check()
      assert exec.skip_git_repo_check == true
    end

    test "ephemeral/1" do
      exec = ExecResume.new() |> ExecResume.ephemeral()
      assert exec.ephemeral == true
    end

    test "json/1" do
      exec = ExecResume.new() |> ExecResume.json()
      assert exec.json == true
    end

    test "output_last_message/2" do
      exec = ExecResume.new() |> ExecResume.output_last_message("/tmp/msg.json")
      assert exec.output_last_message == "/tmp/msg.json"
    end

    test "image/2 accumulates" do
      exec = ExecResume.new() |> ExecResume.image("a.png") |> ExecResume.image("b.png")
      assert exec.images == ["a.png", "b.png"]
    end

    test "config/2 accumulates" do
      exec = ExecResume.new() |> ExecResume.config("key=val") |> ExecResume.config("k2=v2")
      assert exec.config_overrides == ["key=val", "k2=v2"]
    end

    test "enable/2 accumulates" do
      exec = ExecResume.new() |> ExecResume.enable("feat1") |> ExecResume.enable("feat2")
      assert exec.enabled_features == ["feat1", "feat2"]
    end

    test "disable/2 accumulates" do
      exec = ExecResume.new() |> ExecResume.disable("feat1")
      assert exec.disabled_features == ["feat1"]
    end
  end

  describe "args/1" do
    test "minimal args" do
      args = ExecResume.new() |> ExecResume.args()
      assert args == ["exec", "resume"]
    end

    test "with session_id only" do
      args = ExecResume.new() |> ExecResume.session_id("abc-123") |> ExecResume.args()
      assert args == ["exec", "resume", "--", "abc-123"]
    end

    test "with session_id and prompt" do
      args =
        ExecResume.new()
        |> ExecResume.session_id("abc-123")
        |> ExecResume.prompt("continue")
        |> ExecResume.args()

      assert args == ["exec", "resume", "--", "abc-123", "-"]
    end

    test "with --last flag" do
      args = ExecResume.new() |> ExecResume.last() |> ExecResume.args()
      assert args == ["exec", "resume", "--last"]
    end

    test "leading-hyphen and stdin prompts follow the session id" do
      base =
        ExecResume.new() |> ExecResume.session_id("abc-123") |> ExecResume.prompt_input(:argv)

      assert base |> ExecResume.prompt("-x") |> ExecResume.args() ==
               ["exec", "resume", "--", "abc-123", "-x"]

      assert base |> ExecResume.prompt("-") |> ExecResume.args() ==
               ["exec", "resume", "--", "abc-123", "-"]
    end

    test "output_schema/2 appears before the positional arguments" do
      args =
        ExecResume.new()
        |> ExecResume.output_schema("/tmp/response.json")
        |> ExecResume.session_id("abc-123")
        |> ExecResume.prompt("continue")
        |> ExecResume.args()

      assert args == [
               "exec",
               "resume",
               "--output-schema",
               "/tmp/response.json",
               "--",
               "abc-123",
               "-"
             ]
    end

    test "full args match Rust ordering" do
      args =
        ExecResume.new()
        |> ExecResume.model("gpt-5")
        |> ExecResume.full_auto()
        |> ExecResume.skip_git_repo_check()
        |> ExecResume.json()
        |> ExecResume.session_id("abc-123")
        |> ExecResume.prompt("continue")
        |> ExecResume.args()

      assert args == [
               "exec",
               "resume",
               "-c",
               ~s(sandbox_mode="workspace-write"),
               "--model",
               "gpt-5",
               "--skip-git-repo-check",
               "--json",
               "--",
               "abc-123",
               "-"
             ]
    end

    test "never emits --profile, which codex exec resume rejects" do
      args =
        ExecResume.new()
        |> ExecResume.model("o3")
        |> ExecResume.prompt("continue")
        |> ExecResume.args()

      refute "--profile" in args
    end

    test "config overrides come first" do
      args =
        ExecResume.new()
        |> ExecResume.config("key=val")
        |> ExecResume.model("o3")
        |> ExecResume.args()

      config_idx = Enum.find_index(args, &(&1 == "-c"))
      model_idx = Enum.find_index(args, &(&1 == "--model"))
      assert config_idx < model_idx
    end

    test "session_id and prompt are last" do
      args =
        ExecResume.new()
        |> ExecResume.model("o3")
        |> ExecResume.json()
        |> ExecResume.session_id("sess-1")
        |> ExecResume.prompt("the prompt")
        |> ExecResume.args()

      assert Enum.slice(args, -2, 2) == ["sess-1", "-"]
    end

    test "boolean flags" do
      args =
        ExecResume.new()
        |> ExecResume.full_auto()
        |> ExecResume.dangerously_bypass_approvals_and_sandbox()
        |> ExecResume.last()
        |> ExecResume.all()
        |> ExecResume.args()

      refute "--full-auto" in args
      refute "--sandbox" in args
      assert ~s(sandbox_mode="workspace-write") in args
      assert "--dangerously-bypass-approvals-and-sandbox" in args
      assert "--last" in args
      assert "--all" in args
    end

    test "list flags repeat" do
      args =
        ExecResume.new()
        |> ExecResume.image("a.png")
        |> ExecResume.image("b.png")
        |> ExecResume.args()

      assert "--image" in args
      assert "a.png" in args
      assert "b.png" in args
    end
  end

  describe "parse_output/2" do
    test "returns result for exit code 0" do
      assert {:ok, result} = ExecResume.parse_output("output text\n", 0)
      assert result.stdout == "output text\n"
      assert result.exit_code == 0
      assert result.success == true
    end

    test "returns result for non-zero exit code" do
      assert {:ok, result} = ExecResume.parse_output("error\n", 1)
      assert result.stdout == "error\n"
      assert result.exit_code == 1
      assert result.success == false
    end
  end

  describe "full_auto translation" do
    test "full_auto translates to sandbox_mode workspace-write" do
      args = ExecResume.new() |> ExecResume.full_auto() |> ExecResume.args()
      idx = Enum.find_index(args, &(&1 == ~s(sandbox_mode="workspace-write")))
      assert Enum.at(args, idx - 1) == "-c"
      refute "--full-auto" in args
    end

    test "an explicit sandbox wins over full_auto" do
      args =
        ExecResume.new()
        |> ExecResume.full_auto()
        |> ExecResume.sandbox(:read_only)
        |> ExecResume.args()

      assert ~s(sandbox_mode="read-only") in args
      refute ~s(sandbox_mode="workspace-write") in args
    end

    test "no sandbox_mode override when neither is set" do
      args = ExecResume.new() |> ExecResume.args()
      refute Enum.any?(args, &String.starts_with?(&1, "sandbox_mode="))
    end
  end

  # `codex exec resume` rejects `--sandbox` with "unexpected argument"; the
  # flag is accepted by `codex exec` only. See issue #80.
  describe "sandbox mode is a -c override, never a flag" do
    test "sandbox/2 emits -c sandbox_mode and no bare --sandbox" do
      for {mode, formatted} <- [
            {:read_only, "read-only"},
            {:workspace_write, "workspace-write"},
            {:danger_full_access, "danger-full-access"}
          ] do
        args = ExecResume.new() |> ExecResume.sandbox(mode) |> ExecResume.args()

        refute "--sandbox" in args
        idx = Enum.find_index(args, &(&1 == ~s(sandbox_mode="#{formatted}")))
        assert Enum.at(args, idx - 1) == "-c"
      end
    end

    test "full_auto/1 emits no bare --sandbox either" do
      args = ExecResume.new() |> ExecResume.full_auto() |> ExecResume.args()
      refute "--sandbox" in args
    end

    test "user config overrides come before the derived sandbox_mode" do
      args =
        ExecResume.new()
        |> ExecResume.config(~s(sandbox_mode="danger-full-access"))
        |> ExecResume.sandbox(:read_only)
        |> ExecResume.args()

      user_idx = Enum.find_index(args, &(&1 == ~s(sandbox_mode="danger-full-access")))
      derived_idx = Enum.find_index(args, &(&1 == ~s(sandbox_mode="read-only")))
      assert user_idx < derived_idx
    end
  end

  describe "config and trust flags" do
    test "strict_config/1" do
      exec = ExecResume.new() |> ExecResume.strict_config()
      assert exec.strict_config == true
      assert "--strict-config" in ExecResume.args(exec)
    end

    test "ignore_user_config/1" do
      exec = ExecResume.new() |> ExecResume.ignore_user_config()
      assert exec.ignore_user_config == true
      assert "--ignore-user-config" in ExecResume.args(exec)
    end

    test "ignore_rules/1" do
      exec = ExecResume.new() |> ExecResume.ignore_rules()
      assert exec.ignore_rules == true
      assert "--ignore-rules" in ExecResume.args(exec)
    end

    test "dangerously_bypass_hook_trust/1" do
      exec = ExecResume.new() |> ExecResume.dangerously_bypass_hook_trust()
      assert exec.dangerously_bypass_hook_trust == true
      assert "--dangerously-bypass-hook-trust" in ExecResume.args(exec)
    end

    test "flags precede the positional session id and prompt" do
      args =
        ExecResume.new()
        |> ExecResume.session_id("abc-123")
        |> ExecResume.prompt("continue")
        |> ExecResume.strict_config()
        |> ExecResume.ignore_user_config()
        |> ExecResume.args()

      assert List.last(args) == "-"
      assert Enum.at(args, -2) == "abc-123"
      assert Enum.find_index(args, &(&1 == "--strict-config")) < length(args) - 2
      assert Enum.find_index(args, &(&1 == "--ignore-user-config")) < length(args) - 2
    end

    test "none of the flags are emitted when unset" do
      args = ExecResume.new() |> ExecResume.args()

      refute "--strict-config" in args
      refute "--ignore-user-config" in args
      refute "--ignore-rules" in args
      refute "--dangerously-bypass-hook-trust" in args
    end
  end

  describe "extra_args/2" do
    test "follow the generated options and precede the session id and prompt" do
      for {mode, prompt} <- [stdin: "-", argv: "prompt"] do
        args =
          ExecResume.new()
          |> ExecResume.session_id("thread-1")
          |> ExecResume.prompt("prompt")
          |> ExecResume.prompt_input(mode)
          |> ExecResume.extra_args(["--native"])
          |> ExecResume.model("gpt-5")
          |> ExecResume.extra_args(["value with spaces", ""])
          |> ExecResume.extra_args(["literal $HOME; echo nope"])
          |> ExecResume.json()
          |> ExecResume.args()

        assert args == [
                 "exec",
                 "resume",
                 "--model",
                 "gpt-5",
                 "--json",
                 "--native",
                 "value with spaces",
                 "",
                 "literal $HOME; echo nope",
                 "--",
                 "thread-1",
                 prompt
               ]
      end
    end

    test "come after --output-last-message, the last generated option" do
      args =
        ExecResume.new()
        |> ExecResume.session_id("t")
        |> ExecResume.output_last_message("/out.txt")
        |> ExecResume.extra_args(["--native"])
        |> ExecResume.args()

      assert Enum.take(args, -4) == ["/out.txt", "--native", "--", "t"]
    end

    test "end the argv when there are no positionals" do
      args = ExecResume.new() |> ExecResume.last() |> ExecResume.extra_args(["--native", "value"])
      assert ExecResume.args(args) == ["exec", "resume", "--last", "--native", "value"]
    end

    test "reject anything but a list of strings, and a -- element" do
      assert_raise ArgumentError, ~r/list of strings/, fn ->
        ExecResume.extra_args(ExecResume.new(), "--native")
      end

      assert_raise ArgumentError, ~r/must not contain "--"/, fn ->
        ExecResume.extra_args(ExecResume.new(), ["--"])
      end

      assert_raise ArgumentError, ~r/must not contain "--"/, fn ->
        ExecResume.args(%{ExecResume.new() | extra_args: ["--"]})
      end
    end
  end
end
