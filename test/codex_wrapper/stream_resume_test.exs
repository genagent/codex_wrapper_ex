defmodule CodexWrapper.StreamResumeTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.{JsonLineEvent, StreamError}

  @moduletag :tmp_dir

  @events """
  printf '%s\\n' '{"type":"thread.started","thread_id":"thread-A"}'
  printf '%s\\n' 'not json'
  printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"hi"}}'
  printf '%s\\n' '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":2}}'
  """

  describe "stream/2 with :resume" do
    test "streams codex exec resume with the thread id and the prompt on stdin", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      events =
        "next step"
        |> CodexWrapper.stream(binary: binary, resume: "thread-A", model: "m1")
        |> Enum.to_list()

      assert [{argv, stdin}] = read_log(log)
      assert ["exec", "resume" | _] = argv
      assert contains?(argv, ["--model", "m1"])
      assert "--json" in argv
      assert Enum.take(argv, -3) == ["--", "thread-A", "-"]
      assert stdin == "next step"

      assert Enum.map(events, & &1.event_type) == [
               "thread.started",
               "item.completed",
               "turn.completed"
             ]
    end

    test "yields the same events as a new-thread stream", ctx do
      {binary, _log} = fake(ctx.tmp_dir, @events)

      fresh = "p" |> CodexWrapper.stream(binary: binary) |> Enum.to_list()
      resumed = "p" |> CodexWrapper.stream(binary: binary, resume: "thread-A") |> Enum.to_list()

      assert [%JsonLineEvent{} | _] = resumed
      assert resumed == fresh
    end

    test "resume: :last emits --last and the prompt as the only positional", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      _ = "p" |> CodexWrapper.stream(binary: binary, resume: :last) |> Enum.to_list()

      assert [{argv, "p"}] = read_log(log)
      assert ["exec", "resume", "--last" | _] = argv
      assert Enum.take(argv, -2) == ["--", "-"]
    end

    test "resume: nil starts a new thread", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      _ = "p" |> CodexWrapper.stream(binary: binary, resume: nil) |> Enum.to_list()

      assert [{["exec" | rest], "p"}] = read_log(log)
      refute "resume" in rest
    end

    test "exec-level options go before resume", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      _ =
        "p"
        |> CodexWrapper.stream(
          binary: binary,
          resume: "thread-A",
          profile: "ci",
          sandbox: :read_only
        )
        |> Enum.to_list()

      assert [{argv, _stdin}] = read_log(log)
      assert Enum.take(argv, 4) == ["exec", "--profile", "ci", "resume"]
      assert contains?(argv, ["-c", ~s(sandbox_mode="read-only")])
      refute "--sandbox" in argv
    end

    test "a nonzero exit ends with the same exit_status StreamError", ctx do
      {binary, _log} = fake(ctx.tmp_dir, @events <> "exit 2\n")

      for opts <- [[], [resume: "thread-A"]] do
        events = "p" |> CodexWrapper.stream([binary: binary] ++ opts) |> Enum.to_list()
        assert %StreamError{reason: {:exit_status, 2}} = List.last(events)
        assert [%JsonLineEvent{event_type: "thread.started"} | _] = events
      end
    end

    test "an idle timeout ends with the same idle_timeout StreamError", ctx do
      {binary, _log} = fake(ctx.tmp_dir, "sleep 5\n")

      for opts <- [[], [resume: "thread-A"]] do
        events =
          "p"
          |> CodexWrapper.stream([binary: binary, idle_timeout_ms: 200, timeout: 10_000] ++ opts)
          |> Enum.to_list()

        assert [%StreamError{reason: {:idle_timeout, 200}}] = events
      end
    end

    test "a missing binary ends with a StreamError", ctx do
      binary = Path.join(ctx.tmp_dir, "missing-codex")

      assert [%StreamError{reason: reason}] =
               "p" |> CodexWrapper.stream(binary: binary, resume: "t") |> Enum.to_list()

      assert reason == {:exit_status, 127} or match?({:spawn, _}, reason)
    end

    test "rejects an invalid :resume value before spawning", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      for bad <- ["", :first, 123, true] do
        assert_raise ArgumentError, ~r/option :resume expects/, fn ->
          CodexWrapper.stream("p", binary: binary, resume: bad)
        end
      end

      refute File.exists?(log)
    end

    test "rejects options codex exec resume does not take", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      for opt <- [worktree: true, thread_source: "ci"] do
        assert_raise ArgumentError, ~r/first turn of a session only/, fn ->
          CodexWrapper.stream("p", [binary: binary, resume: "t"] ++ [opt])
        end
      end

      assert_raise ArgumentError, ~r/unknown option :bogus for a resumed turn/, fn ->
        CodexWrapper.stream("p", binary: binary, resume: "t", bogus: 1)
      end

      refute File.exists?(log)
    end

    test "still rejects :execution_observer", ctx do
      {binary, _log} = fake(ctx.tmp_dir, @events)

      assert_raise ArgumentError, ~r/one-shot/, fn ->
        CodexWrapper.stream("p",
          binary: binary,
          resume: "t",
          execution_observer: {self(), make_ref()}
        )
      end
    end
  end

  describe "exec/2 and exec_json/2 with :resume" do
    test "run codex exec resume", ctx do
      {binary, log} = fake(ctx.tmp_dir, @events)

      assert {:ok, %CodexWrapper.Result{success: true}} =
               CodexWrapper.exec("one", binary: binary, resume: "thread-A")

      assert {:ok, events} = CodexWrapper.exec_json("two", binary: binary, resume: :last)
      assert Enum.map(events, & &1.event_type) == fresh_types()

      assert [{argv1, "one"}, {argv2, "two"}] = read_log(log)
      assert ["exec", "resume" | _] = argv1
      assert Enum.take(argv1, -3) == ["--", "thread-A", "-"]
      refute "--json" in argv1
      assert ["exec", "resume", "--last" | _] = argv2
      assert "--json" in argv2
    end
  end

  defp fresh_types, do: ["thread.started", "item.completed", "turn.completed"]

  # A fake codex that records its argv (one element per line, NUL-free) and
  # its stdin, then runs `body`.
  defp fake(dir, body) do
    path = Path.join(dir, "fake_codex")
    log = Path.join(dir, "calls")

    File.write!(path, """
    #!/bin/sh
    n=$(ls '#{log}' 2>/dev/null | wc -l)
    mkdir -p '#{log}'
    call='#{log}/'$(printf '%03d' "$n")
    for a in "$@"; do printf '%s\\n' "$a"; done > "$call.argv"
    cat > "$call.stdin"
    #{body}
    """)

    File.chmod!(path, 0o755)
    {path, log}
  end

  defp read_log(log) do
    log
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".argv"))
    |> Enum.sort()
    |> Enum.map(fn file ->
      base = Path.join(log, Path.rootname(file))
      argv = (base <> ".argv") |> File.read!() |> String.split("\n", trim: true)
      {argv, File.read!(base <> ".stdin")}
    end)
  end

  defp contains?(list, fragment) do
    n = length(fragment)
    list |> Enum.chunk_every(n, 1, :discard) |> Enum.member?(fragment)
  end
end
