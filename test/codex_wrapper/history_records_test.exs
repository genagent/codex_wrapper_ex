defmodule CodexWrapper.HistoryRecordsTest do
  # Ported from the Rust crate's history tests, against the same fixtures
  # (test/fixtures/history/README.md).
  use ExUnit.Case, async: true

  alias CodexWrapper.History
  alias CodexWrapper.History.Entry

  doctest Entry

  @fixtures Path.expand("../fixtures/history", __DIR__)

  defp fixture(name), do: Path.join(@fixtures, name)

  defp entry(type, payload), do: %{timestamp: nil, type: type, payload: payload, ordinal: nil}

  defp record(type, payload), do: Entry.record(entry(type, payload))

  # The Rust test's description of each record, with its assertions.
  defp describe_record({:meta, meta}) do
    assert meta["cwd"] == "/fixture/workspace"
    "meta #{meta["cli_version"]}"
  end

  defp describe_record({:turn_context, %{turn_id: turn_id, cwd: cwd, model: model}}) do
    assert turn_id
    "context #{cwd} #{model}"
  end

  defp describe_record({:turn_started, %{turn_id: turn_id, trigger: trigger}}) do
    assert turn_id
    "started #{inspect(trigger)}"
  end

  defp describe_record({:message, %{role: role, text: text, phase: phase}}) do
    [first | _] = String.split(text, "\n")
    "message #{role} #{first} #{inspect(phase)}"
  end

  defp describe_record({:prompt, %{text: text}}), do: "prompt #{text}"

  defp describe_record({:tool_call, %{call_id: call_id, name: name, input: input}}) do
    assert Jason.encode!(input) =~ "fixture"
    "call #{name} #{inspect(call_id)}"
  end

  defp describe_record({:tool_result, %{call_id: call_id, output: output}}) do
    assert is_binary(output) or is_list(output)
    "result #{call_id}"
  end

  defp describe_record({:turn_complete, %{turn_id: turn_id} = complete}) do
    assert turn_id
    "complete #{inspect(complete.last_agent_message)} #{inspect(complete.error)}"
  end

  defp describe_record({:turn_aborted, %{turn_id: turn_id, reason: reason}}) do
    assert turn_id
    "aborted #{reason}"
  end

  describe "record/1 on the fixtures of each tested CLI version" do
    for {version, started} <- [{"0.145.0", "started nil"}, {"0.167.0", ~s(started "exec")}] do
      test "types the records of #{version}" do
        version = unquote(version)
        started = unquote(started)

        assert {:ok, {:appended, entries, _}} = History.read_from(fixture("#{version}.jsonl"))

        records =
          entries
          |> Enum.map(&Entry.record/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.map(&describe_record/1)

        assert records == [
                 "meta #{version}",
                 started,
                 "message user <environment_context></environment_context> nil",
                 "context /fixture/workspace gpt-5.2-codex",
                 "message user first prompt nil",
                 "prompt first prompt",
                 ~s(call exec_command "call_1"),
                 "result call_1",
                 ~s(call apply_patch "call_2"),
                 "result call_2",
                 ~s(call tool_search "call_3"),
                 "result call_3",
                 "call web_search nil",
                 "message assistant fixture answer nil",
                 ~s(complete "fixture answer" nil),
                 started,
                 "context /fixture/workspace gpt-5.2-codex",
                 "message user interrupted prompt nil",
                 "prompt interrupted prompt",
                 "message user <turn_aborted> nil",
                 "aborted interrupted"
               ]
      end
    end

    test "the same records come from lines/2 and read_session/2", %{} do
      path = fixture("0.167.0.jsonl")
      {:ok, {:appended, entries, _}} = History.read_from(path)

      from_lines =
        path
        |> History.lines()
        |> Enum.map(fn line ->
          {:ok, entry} = History.Line.entry(line)
          entry
        end)

      assert from_lines == entries

      assert Enum.map(History.stream_entries(path), &Entry.record/1) ==
               Enum.map(entries, &Entry.record/1)
    end
  end

  describe "record/1 on the 0.163.0 history-mode fixtures" do
    @tag :tmp_dir
    test "discovers both modes and keeps their payloads", %{tmp_dir: dir} do
      history = History.at(dir)

      for {mode, id, item_type} <- [
            {"legacy", "00000000-0000-4000-8000-000000000001", "user_message"},
            {"paginated", "00000000-0000-4000-8000-000000000002", "item_completed"}
          ] do
        contents = File.read!(fixture("0.163.0-#{mode}.jsonl"))
        name = "rollout-2026-10-20T17-20-49-#{id}.jsonl"
        path = Path.join([dir, "sessions/2026/10/20", name])
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, contents)

        assert {:ok, log} = History.read_session(history, id)
        assert log.meta["id"] == id
        assert log.meta["cli_version"] == "0.163.0"
        assert log.meta["history_mode"] == mode

        [_meta | entries] = Enum.to_list(log.entries)
        assert length(entries) == 4

        captured = contents |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)

        for {entry, envelope} <- Enum.zip(entries, tl(captured)) do
          assert entry.type == "event_msg"
          assert entry.payload == envelope["payload"]
        end

        assert Enum.at(entries, 0).payload["type"] == item_type
        assert Enum.at(entries, 2).payload["type"] == item_type

        assert {:prompt, %{text: "synthetic offline history fixture", turn_id: turn_id}} =
                 Entry.record(Enum.at(entries, 0))

        # Not recorded in legacy history mode.
        assert is_nil(turn_id) == (mode == "legacy")
      end

      assert {:ok, [_, _]} = History.list_sessions(history, cwd: "/fixture/workspace")
    end

    test "a failed turn has its error" do
      {:ok, {:appended, entries, _}} = History.read_from(fixture("0.163.0-legacy.jsonl"))

      assert [error | _] =
               for(
                 entry <- entries,
                 {:turn_complete, %{error: error}} <- [Entry.record(entry)],
                 error != nil,
                 do: error
               )

      assert error =~ "intentional offline fixture"
    end
  end

  describe "record/1" do
    test "a web search without an action is still a call" do
      assert {:tool_call, %{name: "web_search", input: nil, call_id: nil, namespace: nil}} =
               record("response_item", %{"type" => "web_search_call"})
    end

    # No captured log has these. The fields are those in codex's source.
    test "types records without a captured sample" do
      action = %{"type" => "local_shell_call", "action" => %{"command" => ["ls"]}}
      call = &{:tool_call, %{call_id: &1, name: "local_shell", namespace: nil, input: &2}}

      assert record("response_item", Map.merge(action, %{"id" => "a", "call_id" => "b"})) ==
               call.("b", %{"command" => ["ls"]})

      assert record("response_item", Map.merge(action, %{"id" => "a", "call_id" => nil})) ==
               call.("a", %{"command" => ["ls"]})

      assert record("response_item", %{
               "type" => "message",
               "role" => "assistant",
               "content" => [
                 %{"type" => "output_text", "text" => "a"},
                 %{"type" => "output_text", "text" => "b"}
               ],
               "phase" => "final_answer"
             }) == {:message, %{role: "assistant", text: "a\nb", phase: "final_answer"}}
    end

    test "a function call keeps its namespace and input as written" do
      assert record("response_item", %{
               "type" => "function_call",
               "name" => "search",
               "namespace" => "mcp__docs",
               "arguments" => ~s({"q":"x"}),
               "call_id" => "c"
             }) ==
               {:tool_call,
                %{call_id: "c", name: "search", namespace: "mcp__docs", input: ~s({"q":"x"})}}

      assert record("response_item", %{"type" => "function_call"}) == nil
      assert record("response_item", %{"type" => "custom_tool_call", "input" => "x"}) == nil
    end

    test "a result needs its output key, which may be null" do
      assert record("response_item", %{"type" => "function_call_output", "output" => nil}) ==
               {:tool_result, %{call_id: nil, output: nil}}

      assert record("response_item", %{"type" => "custom_tool_call_output"}) == nil
      assert record("response_item", %{"type" => "tool_search_output", "output" => []}) == nil
    end

    test "a prompt needs its text" do
      assert record("event_msg", %{"type" => "user_message"}) == nil

      item = fn item -> record("event_msg", %{"type" => "item_completed", "item" => item}) end

      assert item.(%{"type" => "UserMessage", "content" => [%{"text" => "a"}, %{"text" => "b"}]}) ==
               {:prompt, %{turn_id: nil, text: "ab"}}

      assert item.(%{"type" => "UserMessage"}) == nil
      assert item.(%{"type" => "AgentMessage", "content" => []}) == nil
      assert item.(nil) == nil
    end

    test "a message needs its role, not its content" do
      assert record("response_item", %{"type" => "message", "role" => "user"}) ==
               {:message, %{role: "user", text: "", phase: nil}}

      assert record("response_item", %{"type" => "message", "content" => []}) == nil
    end

    test "metadata is the payload as written" do
      assert record("session_meta", %{"id" => "x", "extra" => 1}) ==
               {:meta, %{"id" => "x", "extra" => 1}}

      assert record("session_meta", "odd") == {:meta, %{}}
    end

    test "fields of the wrong JSON type are nil" do
      assert record("turn_context", %{"turn_id" => 1, "cwd" => ["/"], "model" => "m"}) ==
               {:turn_context, %{turn_id: nil, cwd: nil, model: "m"}}

      assert record("event_msg", %{"type" => "task_started", "turn_attribution" => "x"}) ==
               {:turn_started, %{turn_id: nil, trigger: nil}}

      assert record("event_msg", %{"type" => "task_complete", "error" => "boom"}) ==
               {:turn_complete, %{turn_id: nil, last_agent_message: nil, error: nil}}

      assert record("turn_context", [1, 2]) ==
               {:turn_context, %{turn_id: nil, cwd: nil, model: nil}}
    end

    test "untyped and legacy entries are nil" do
      assert record("event_msg", %{"type" => "token_count"}) == nil
      assert record("response_item", %{"type" => "reasoning"}) == nil
      assert record("response_item", %{"type" => "image_generation_call"}) == nil
      assert record("something_new", %{}) == nil
      assert record("event_msg", "not a map") == nil
      assert record(nil, %{"type" => "message", "role" => "user"}) == nil
    end
  end
end
