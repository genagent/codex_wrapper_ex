defmodule CodexWrapper.ExecTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.Exec

  describe "new/1" do
    test "sets the prompt" do
      exec = Exec.new("fix the test")
      assert exec.prompt == "fix the test"
    end

    test "defaults" do
      exec = Exec.new("prompt")
      assert exec.prompt_input == :stdin
      assert exec.model == nil
      assert exec.profile == nil
      assert exec.sandbox == nil
      assert exec.approval_policy == nil
      assert exec.full_auto == false
      assert exec.dangerously_bypass_approvals_and_sandbox == false
      assert exec.cd == nil
      assert exec.skip_git_repo_check == false
      assert exec.add_dirs == []
      assert exec.search == nil
      assert exec.ephemeral == false
      assert exec.output_schema == nil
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
      assert exec.color == nil
      assert exec.oss == false
      assert exec.local_provider == nil
    end
  end

  describe "builder functions" do
    test "model/2" do
      exec = Exec.new("p") |> Exec.model("o3")
      assert exec.model == "o3"
    end

    test "profile/2" do
      exec = Exec.new("p") |> Exec.profile("fast")
      assert exec.profile == "fast"
    end

    test "sandbox/2" do
      exec = Exec.new("p") |> Exec.sandbox(:workspace_write)
      assert exec.sandbox == :workspace_write
    end

    test "approval_policy/2" do
      exec = Exec.new("p") |> Exec.approval_policy(:on_request)
      assert exec.approval_policy == :on_request
    end

    test "approval_policy/2 rejects the removed :on_failure policy" do
      assert_raise ArgumentError, ~r/no longer a valid approval policy/, fn ->
        Exec.new("p") |> Exec.approval_policy(:on_failure)
      end
    end

    test "full_auto/1" do
      exec = Exec.new("p") |> Exec.full_auto()
      assert exec.full_auto == true
    end

    test "dangerously_bypass_approvals_and_sandbox/1" do
      exec = Exec.new("p") |> Exec.dangerously_bypass_approvals_and_sandbox()
      assert exec.dangerously_bypass_approvals_and_sandbox == true
    end

    test "cd/2" do
      exec = Exec.new("p") |> Exec.cd("/tmp")
      assert exec.cd == "/tmp"
    end

    test "skip_git_repo_check/1" do
      exec = Exec.new("p") |> Exec.skip_git_repo_check()
      assert exec.skip_git_repo_check == true
    end

    test "add_dir/2 accumulates" do
      exec = Exec.new("p") |> Exec.add_dir("/a") |> Exec.add_dir("/b")
      assert exec.add_dirs == ["/a", "/b"]
    end

    test "search/1 defaults to live" do
      exec = Exec.new("p") |> Exec.search()
      assert exec.search == :live
    end

    test "search/2 sets the mode" do
      assert (Exec.new("p") |> Exec.search(:cached)).search == :cached
      assert (Exec.new("p") |> Exec.search(:disabled)).search == :disabled
    end

    test "ephemeral/1" do
      exec = Exec.new("p") |> Exec.ephemeral()
      assert exec.ephemeral == true
    end

    test "output_schema/2" do
      exec = Exec.new("p") |> Exec.output_schema("schema.json")
      assert exec.output_schema == "schema.json"
    end

    test "json/1" do
      exec = Exec.new("p") |> Exec.json()
      assert exec.json == true
    end

    test "output_last_message/2" do
      exec = Exec.new("p") |> Exec.output_last_message("/tmp/msg.json")
      assert exec.output_last_message == "/tmp/msg.json"
    end

    test "image/2 accumulates" do
      exec = Exec.new("p") |> Exec.image("a.png") |> Exec.image("b.png")
      assert exec.images == ["a.png", "b.png"]
    end

    test "config/2 accumulates" do
      exec = Exec.new("p") |> Exec.config("key=val") |> Exec.config("k2=v2")
      assert exec.config_overrides == ["key=val", "k2=v2"]
    end

    test "enable/2 accumulates" do
      exec = Exec.new("p") |> Exec.enable("feat1") |> Exec.enable("feat2")
      assert exec.enabled_features == ["feat1", "feat2"]
    end

    test "disable/2 accumulates" do
      exec = Exec.new("p") |> Exec.disable("feat1")
      assert exec.disabled_features == ["feat1"]
    end
  end

  describe "args/1" do
    test "minimal args" do
      args = Exec.new("fix the test") |> Exec.args()
      assert args == ["exec", "--", "-"]
    end

    test "argv mode preserves leading-hyphen and dash positionals" do
      assert Exec.new("-x") |> Exec.prompt_input(:argv) |> Exec.args() == ["exec", "--", "-x"]
      assert Exec.new("-") |> Exec.prompt_input(:argv) |> Exec.args() == ["exec", "--", "-"]
    end

    test "full args match Rust ordering" do
      args =
        Exec.new("fix the test")
        |> Exec.model("gpt-5")
        |> Exec.sandbox(:workspace_write)
        |> Exec.approval_policy(:on_request)
        |> Exec.skip_git_repo_check()
        |> Exec.ephemeral()
        |> Exec.json()
        |> Exec.args()

      assert args == [
               "exec",
               "-c",
               ~s(approval_policy="on-request"),
               "--model",
               "gpt-5",
               "--sandbox",
               "workspace-write",
               "--skip-git-repo-check",
               "--ephemeral",
               "--json",
               "--",
               "-"
             ]
    end

    test "profile emits --profile after --model" do
      args =
        Exec.new("prompt")
        |> Exec.model("o3")
        |> Exec.profile("fast")
        |> Exec.args()

      assert args == ["exec", "--model", "o3", "--profile", "fast", "--", "-"]
    end

    test "profile is omitted when unset" do
      args = Exec.new("prompt") |> Exec.model("o3") |> Exec.args()
      refute "--profile" in args
    end

    test "config overrides come first" do
      args =
        Exec.new("prompt")
        |> Exec.config("key=val")
        |> Exec.model("o3")
        |> Exec.args()

      config_idx = Enum.find_index(args, &(&1 == "-c"))
      model_idx = Enum.find_index(args, &(&1 == "--model"))
      assert config_idx < model_idx
    end

    test "list flags repeat" do
      args =
        Exec.new("prompt")
        |> Exec.image("a.png")
        |> Exec.image("b.png")
        |> Exec.add_dir("/x")
        |> Exec.add_dir("/y")
        |> Exec.args()

      assert "--image" in args
      assert "a.png" in args
      assert "b.png" in args
      assert "--add-dir" in args
      assert "/x" in args
      assert "/y" in args
    end

    test "boolean flags" do
      args =
        Exec.new("prompt")
        |> Exec.full_auto()
        |> Exec.dangerously_bypass_approvals_and_sandbox()
        |> Exec.args()

      refute "--full-auto" in args
      assert "--sandbox" in args
      assert "workspace-write" in args
      assert "--dangerously-bypass-approvals-and-sandbox" in args
    end

    test "search/1 emits the web_search config key set to live" do
      args = Exec.new("p") |> Exec.search() |> Exec.args()
      assert args == ["exec", "-c", ~s(web_search="live"), "--", "-"]
    end

    test "search/2 emits each web search mode" do
      for {mode, value} <- [
            {:cached, "cached"},
            {:indexed, "indexed"},
            {:live, "live"},
            {:disabled, "disabled"}
          ] do
        args = Exec.new("p") |> Exec.search(mode) |> Exec.args()
        idx = Enum.find_index(args, &(&1 == "-c"))
        assert Enum.at(args, idx + 1) == ~s(web_search="#{value}")
      end
    end

    test "the removed --search flag is never emitted" do
      args = Exec.new("p") |> Exec.search() |> Exec.args()
      refute "--search" in args
    end

    test "no web_search override when search is unset" do
      args = Exec.new("p") |> Exec.args()
      refute "-c" in args
      refute Enum.any?(args, &String.starts_with?(&1, "web_search="))
    end

    test "user config overrides precede the web_search override" do
      args =
        Exec.new("p")
        |> Exec.config(~s(model_reasoning_effort="high"))
        |> Exec.search()
        |> Exec.args()

      assert args == [
               "exec",
               "-c",
               ~s(model_reasoning_effort="high"),
               "-c",
               ~s(web_search="live"),
               "--",
               "-"
             ]
    end

    test "an explicit web_search config override is left alone" do
      args = Exec.new("p") |> Exec.config(~s(web_search="cached")) |> Exec.args()
      assert args == ["exec", "-c", ~s(web_search="cached"), "--", "-"]
    end

    test "sandbox modes" do
      assert "--sandbox" in (Exec.new("p") |> Exec.sandbox(:read_only) |> Exec.args())

      args = Exec.new("p") |> Exec.sandbox(:read_only) |> Exec.args()
      idx = Enum.find_index(args, &(&1 == "--sandbox"))
      assert Enum.at(args, idx + 1) == "read-only"

      args = Exec.new("p") |> Exec.sandbox(:danger_full_access) |> Exec.args()
      idx = Enum.find_index(args, &(&1 == "--sandbox"))
      assert Enum.at(args, idx + 1) == "danger-full-access"
    end

    test "approval policies emit the approval_policy config key" do
      for {policy, value} <- [
            {:untrusted, "untrusted"},
            {:on_request, "on-request"},
            {:never, "never"}
          ] do
        args = Exec.new("p") |> Exec.approval_policy(policy) |> Exec.args()
        idx = Enum.find_index(args, &(&1 == "-c"))
        assert Enum.at(args, idx + 1) == ~s(approval_policy="#{value}")
      end
    end

    test "the removed --ask-for-approval flag is never emitted" do
      args = Exec.new("p") |> Exec.approval_policy(:never) |> Exec.args()
      refute "--ask-for-approval" in args
    end

    test "no approval_policy override when unset" do
      args = Exec.new("p") |> Exec.args()
      refute "-c" in args
      refute Enum.any?(args, &String.starts_with?(&1, "approval_policy="))
    end

    test "user config overrides precede the approval_policy override" do
      args =
        Exec.new("p")
        |> Exec.config("model_reasoning_effort=\"high\"")
        |> Exec.approval_policy(:never)
        |> Exec.args()

      assert args == [
               "exec",
               "-c",
               ~s(model_reasoning_effort="high"),
               "-c",
               ~s(approval_policy="never"),
               "--",
               "-"
             ]
    end

    test "an explicit approval_policy config override is left alone" do
      args =
        Exec.new("p")
        |> Exec.config(~s(approval_policy="untrusted"))
        |> Exec.args()

      assert args == ["exec", "-c", ~s(approval_policy="untrusted"), "--", "-"]
    end

    test "prompt is always last" do
      args =
        Exec.new("the prompt")
        |> Exec.model("o3")
        |> Exec.json()
        |> Exec.args()

      assert List.last(args) == "-"
    end
  end

  describe "parse_output/2" do
    test "returns result for exit code 0" do
      assert {:ok, result} = Exec.parse_output("output text\n", 0)
      assert result.stdout == "output text\n"
      assert result.exit_code == 0
      assert result.success == true
    end

    test "returns result for non-zero exit code" do
      assert {:ok, result} = Exec.parse_output("error\n", 1)
      assert result.stdout == "error\n"
      assert result.exit_code == 1
      assert result.success == false
    end
  end

  describe "full_auto translation" do
    test "full_auto translates to --sandbox workspace-write" do
      args = Exec.new("p") |> Exec.full_auto() |> Exec.args()
      idx = Enum.find_index(args, &(&1 == "--sandbox"))
      assert Enum.at(args, idx + 1) == "workspace-write"
      refute "--full-auto" in args
    end

    test "an explicit sandbox wins over full_auto" do
      args = Exec.new("p") |> Exec.full_auto() |> Exec.sandbox(:read_only) |> Exec.args()
      idx = Enum.find_index(args, &(&1 == "--sandbox"))
      assert Enum.at(args, idx + 1) == "read-only"
      refute "workspace-write" in args
    end

    test "no --sandbox when neither is set" do
      args = Exec.new("p") |> Exec.args()
      refute "--sandbox" in args
    end
  end

  describe "config and trust flags" do
    test "strict_config/1" do
      exec = Exec.new("p") |> Exec.strict_config()
      assert exec.strict_config == true
      assert "--strict-config" in Exec.args(exec)
    end

    test "ignore_user_config/1" do
      exec = Exec.new("p") |> Exec.ignore_user_config()
      assert exec.ignore_user_config == true
      assert "--ignore-user-config" in Exec.args(exec)
    end

    test "ignore_rules/1" do
      exec = Exec.new("p") |> Exec.ignore_rules()
      assert exec.ignore_rules == true
      assert "--ignore-rules" in Exec.args(exec)
    end

    test "dangerously_bypass_hook_trust/1" do
      exec = Exec.new("p") |> Exec.dangerously_bypass_hook_trust()
      assert exec.dangerously_bypass_hook_trust == true
      assert "--dangerously-bypass-hook-trust" in Exec.args(exec)
    end

    test "the config-isolation pair composes" do
      args =
        Exec.new("p")
        |> Exec.ignore_user_config()
        |> Exec.strict_config()
        |> Exec.config(~s(model="o3"))
        |> Exec.args()

      assert "--ignore-user-config" in args
      assert "--strict-config" in args
      assert ~s(model="o3") in args
    end

    test "none of the flags are emitted when unset" do
      args = Exec.new("p") |> Exec.args()

      refute "--strict-config" in args
      refute "--ignore-user-config" in args
      refute "--ignore-rules" in args
      refute "--dangerously-bypass-hook-trust" in args
    end

    test "hook trust is independent of the approvals-and-sandbox bypass" do
      args = Exec.new("p") |> Exec.dangerously_bypass_hook_trust() |> Exec.args()

      assert "--dangerously-bypass-hook-trust" in args
      refute "--dangerously-bypass-approvals-and-sandbox" in args
    end
  end

  describe "color and provider options" do
    test "color/2 accepts each mode" do
      for {mode, flag} <- [always: "always", never: "never", auto: "auto"] do
        args = Exec.new("p") |> Exec.color(mode) |> Exec.args()
        idx = Enum.find_index(args, &(&1 == "--color"))
        assert Enum.at(args, idx + 1) == flag
      end
    end

    test "color/2 rejects an unknown mode" do
      color = Function.capture(Exec, :color, 2)

      assert_raise FunctionClauseError, fn ->
        color.(Exec.new("p"), :sometimes)
      end
    end

    test "oss/1" do
      exec = Exec.new("p") |> Exec.oss()
      assert exec.oss == true
      assert "--oss" in Exec.args(exec)
    end

    test "local_provider/2" do
      args = Exec.new("p") |> Exec.oss() |> Exec.local_provider("ollama") |> Exec.args()
      idx = Enum.find_index(args, &(&1 == "--local-provider"))
      assert Enum.at(args, idx + 1) == "ollama"
    end

    test "neither is emitted when unset" do
      args = Exec.new("p") |> Exec.args()

      refute "--color" in args
      refute "--oss" in args
      refute "--local-provider" in args
    end
  end

  describe "approve_for_me, worktree, thread_source and cyber_access_program" do
    test "emit their flags before the prompt" do
      args =
        Exec.new("fix the failing test")
        |> Exec.worktree()
        |> Exec.approve_for_me()
        |> Exec.thread_source("nightly")
        |> Exec.cyber_access_program(:standard)
        |> Exec.args()

      assert "--approve-for-me" in args
      assert "--worktree" in args

      assert ["--thread-source", "nightly"] ==
               Enum.drop_while(args, &(&1 != "--thread-source")) |> Enum.take(2)

      assert ["--cyber-access-program", "standard"] ==
               Enum.drop_while(args, &(&1 != "--cyber-access-program")) |> Enum.take(2)

      assert Enum.take(args, -2) == ["--", "-"]
    end

    test "cyber_access_program accepts only the three programs" do
      for program <- [:standard, :daybreak_blue, :daybreak_red] do
        assert Exec.new("x")
               |> Exec.cyber_access_program(program)
               |> Exec.args()
               |> Enum.member?(Atom.to_string(program))
      end

      # Read at runtime so the type checker does not flag the invalid call.
      program = Process.get(:cyber_access_program_probe, :other)

      assert_raise FunctionClauseError, fn ->
        Exec.cyber_access_program(Exec.new("x"), program)
      end
    end

    test "approve_for_me with a sandbox raises when the argv is built" do
      for exec <- [
            Exec.new("x") |> Exec.approve_for_me() |> Exec.sandbox(:read_only),
            Exec.new("x") |> Exec.approve_for_me() |> Exec.full_auto()
          ] do
        assert_raise ArgumentError, ~r/approve_for_me/, fn -> Exec.args(exec) end
      end
    end

    test "approve_for_me with the bypass flag raises" do
      exec =
        Exec.new("x") |> Exec.approve_for_me() |> Exec.dangerously_bypass_approvals_and_sandbox()

      assert_raise ArgumentError, ~r/approve_for_me/, fn -> Exec.args(exec) end
    end

    test "worktree with ephemeral raises" do
      exec = Exec.new("x") |> Exec.worktree() |> Exec.ephemeral()
      assert_raise ArgumentError, ~r/worktree/, fn -> Exec.args(exec) end
    end

    test "execute raises before spawning on a rejected combination" do
      config = CodexWrapper.Config.new(binary: "/nonexistent/codex")
      exec = Exec.new("x") |> Exec.worktree() |> Exec.ephemeral()
      assert_raise ArgumentError, fn -> Exec.execute(exec, config) end
    end
  end

  describe "extra_args/2" do
    test "follow the generated options and precede the prompt separator" do
      for {mode, prompt} <- [stdin: "-", argv: "prompt"] do
        args =
          Exec.new("prompt")
          |> Exec.prompt_input(mode)
          |> Exec.extra_args(["--native"])
          |> Exec.model("gpt-5")
          |> Exec.extra_args(["value with spaces", "", "--json"])
          |> Exec.extra_args(["literal $HOME; echo nope"])
          |> Exec.json()
          |> Exec.args()

        assert args == [
                 "exec",
                 "--model",
                 "gpt-5",
                 "--json",
                 "--native",
                 "value with spaces",
                 "",
                 "--json",
                 "literal $HOME; echo nope",
                 "--",
                 prompt
               ]
      end
    end

    test "come after --output-last-message, the last generated option" do
      args =
        Exec.new("p")
        |> Exec.output_last_message("/out.txt")
        |> Exec.extra_args(["--native"])
        |> Exec.args()

      assert Enum.take(args, -5) == ["--output-last-message", "/out.txt", "--native", "--", "-"]
    end

    test "an empty list adds nothing" do
      assert Exec.new("p") |> Exec.extra_args([]) |> Exec.args() == ["exec", "--", "-"]
    end

    test "reject anything but a list of strings" do
      for bad <- ["--native", ["--native", :atom], [~c"x"], nil] do
        assert_raise ArgumentError, ~r/extra_args must be a list of strings/, fn ->
          Exec.extra_args(Exec.new("p"), bad)
        end
      end
    end

    test "reject a -- element" do
      assert_raise ArgumentError, ~r/must not contain "--"/, fn ->
        Exec.extra_args(Exec.new("p"), ["--native", "--"])
      end
    end

    test "a struct built without extra_args/2 is checked when argv is built" do
      assert_raise ArgumentError, ~r/must not contain "--"/, fn ->
        Exec.args(%{Exec.new("p") | extra_args: ["--"]})
      end

      assert_raise ArgumentError, ~r/list of strings/, fn ->
        Exec.args(%{Exec.new("p") | extra_args: [1]})
      end
    end
  end
end
