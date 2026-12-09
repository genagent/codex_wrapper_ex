defmodule CodexwTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  @fake Path.expand("support/fake_codex.sh", __DIR__)
  @fixture Path.expand("support/rollout-0.167.0.jsonl", __DIR__)
  @id "00000000-0000-4000-8000-000000000001"
  @id2 "00000000-0000-4000-8000-0000000000ff"

  setup do
    home = Path.join(System.tmp_dir!(), "codexw-#{System.unique_integer([:positive])}")
    day = Path.join([home, "sessions", "2026", "12", "03"])
    File.mkdir_p!(day)
    path = Path.join(day, "rollout-2026-12-03T23-07-22-#{@id}.jsonl")
    File.cp!(@fixture, path)

    other = Path.join(day, "rollout-2026-12-03T22-00-00-#{@id2}.jsonl")

    File.write!(other, [
      Jason.encode!(%{type: "session_meta", payload: %{id: @id2, cwd: "/elsewhere"}}),
      "\n"
    ])

    log = Path.join(home, "argv.log")
    System.put_env("FAKE_CODEX_LOG", log)

    on_exit(fn ->
      System.delete_env("FAKE_CODEX_LOG")
      System.delete_env("FAKE_CODEX_FAIL")
      File.rm_rf!(home)
    end)

    %{home: home, path: path, log: log}
  end

  defp run(argv), do: Cheer.Test.run(Codexw.CLI, argv, prog: "codexw")

  defp quietly(fun) do
    err = capture_io(:stderr, fn -> send(self(), {:result, fun.()}) end)
    assert_received {:result, result}
    {result, err}
  end

  describe "exec" do
    test "prints agent messages and a footer", %{log: log} do
      {r, err} = quietly(fn -> run(["--codex-bin", @fake, "exec", "-t", "hi"]) end)
      assert r.return == :ok
      assert r.output == "All done.\n"
      assert err =~ "$ ls (exit 0)"
      assert err =~ "thread thr-1"
      assert File.read!(log) =~ "exec\n"
    end

    test "--json passes events through" do
      r = run(["--codex-bin", @fake, "exec", "--json", "hi"])
      lines = r.output |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
      assert Enum.map(lines, & &1["type"]) |> Enum.member?("turn.completed")
    end

    test "a failed turn exits 1" do
      System.put_env("FAKE_CODEX_FAIL", "1")
      {r, err} = quietly(fn -> run(["--codex-bin", @fake, "exec", "hi"]) end)
      assert Codexw.exit_code(r.return) == 1
      assert err =~ "model refused"
    end

    test "--resume resolves a prefix and runs exec resume", %{home: home, log: log} do
      quietly(fn ->
        run([
          "--codex-bin",
          @fake,
          "--codex-home",
          home,
          "exec",
          "-q",
          "-r",
          "00000000-0000-4000-8000-0000000000f",
          "hi"
        ])
      end)

      assert File.read!(log) =~ ~r/resume\n.*--\n#{@id2}/s
    end
  end

  describe "sessions" do
    test "list shows cwd from session_meta", %{home: home} do
      r = run(["--codex-home", home, "sessions", "list"])
      assert r.output =~ "/fixture/workspace"
      assert r.output =~ "/elsewhere"
    end

    test "list --here filters by directory", %{home: home} do
      r = run(["--codex-home", home, "s", "ls", "--here", "-C", "/elsewhere"])
      assert r.output =~ "/elsewhere"
      refute r.output =~ "/fixture/workspace"
    end

    test "show renders prompts, answers, and tools", %{home: home} do
      r = run(["--codex-home", home, "s", "show", "-t", @id])
      assert r.output =~ "first prompt"
      assert r.output =~ "fixture answer"
      assert r.output =~ "exec_command"
      assert r.output =~ "turn aborted (interrupted)"
      refute r.output =~ "environment_context"
    end

    test "last prints the final answer", %{home: home} do
      assert run(["--codex-home", home, "last", "-C", "/fixture/workspace"]).output ==
               "fixture answer\n"
    end

    test "an ambiguous prefix fails", %{home: home} do
      {r, err} = quietly(fn -> run(["--codex-home", home, "last", "0000"]) end)
      assert {:error, {:ambiguous, "0000", _}} = r.return
      assert err =~ "matches"
    end

    test "follow prints new entries and stops at a turn end", %{home: home, path: path} do
      task =
        Task.async(fn ->
          run(["--codex-home", home, "s", "follow", @id, "--until-turn-end", "--interval", "20"])
        end)

      Process.sleep(200)

      msg = %{
        type: "response_item",
        payload: %{
          type: "message",
          role: "assistant",
          content: [%{type: "output_text", text: "live"}]
        }
      }

      File.write!(path, Jason.encode!(msg) <> "\n", [:append])
      done = %{type: "event_msg", payload: %{type: "task_complete", last_agent_message: "live"}}
      File.write!(path, Jason.encode!(done) <> "\n", [:append])

      r = Task.await(task, 5_000)
      assert r.return == :ok
      assert r.output =~ "live"
      refute r.output =~ "fixture answer"
    end
  end

  test "version", %{} do
    assert run(["--codex-bin", @fake, "version"]).output =~ "0.174.0"
  end

  describe "Follow" do
    test "--json gives entries as written" do
      assert Codexw.Follow.to_map(%{
               timestamp: "t",
               type: "event_msg",
               payload: %{},
               ordinal: nil
             }) ==
               %{"timestamp" => "t", "type" => "event_msg", "payload" => %{}}

      assert Codexw.Follow.to_map(%{
               timestamp: nil,
               type: nil,
               payload: %{"a" => 1},
               ordinal: nil
             }) ==
               %{"a" => 1}
    end

    test "a missing rollout is a read error" do
      assert {:error, {:read, :enoent}} = Codexw.Follow.run("/nonexistent/x.jsonl", [])
    end
  end
end
