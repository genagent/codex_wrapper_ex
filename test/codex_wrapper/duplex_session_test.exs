defmodule CodexWrapper.DuplexSessionTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias CodexWrapper.DuplexSession
  alias CodexWrapper.DuplexSession.Adapter.Test, as: TestAdapter
  alias CodexWrapper.DuplexSession.TurnResult

  @thread "thr_test"

  defp start_session(opts \\ []) do
    {controller_opts, opts} = Keyword.pop(opts, :controller, [])
    controller = TestAdapter.start_controller(controller_opts)

    {:ok, session} =
      DuplexSession.start_link(
        [adapter: TestAdapter, adapter_opts: [controller: controller]] ++ opts
      )

    drain_handshake(controller)
    {session, controller}
  end

  defp drain_handshake(controller) do
    assert_receive {:codex_test, ^controller, %{"method" => "initialize"}}
    assert_receive {:codex_test, ^controller, %{"method" => "initialized"}}
    assert_receive {:codex_test, ^controller, %{"method" => "thread/" <> _}}
  end

  defp next_message(controller, timeout \\ 500) do
    assert_receive {:codex_test, ^controller, message}, timeout
    message
  end

  defp agent_item(id, text), do: %{"type" => "agentMessage", "id" => id, "text" => text}

  defp item_completed(turn_id, item) do
    %{
      "method" => "item/completed",
      "params" => %{"threadId" => @thread, "turnId" => turn_id, "item" => item}
    }
  end

  defp turn_completed(turn_id, status, extra \\ %{}) do
    turn = Map.merge(%{"id" => turn_id, "status" => status, "items" => []}, extra)
    %{"method" => "turn/completed", "params" => %{"threadId" => @thread, "turn" => turn}}
  end

  defp turn_start_response(id, turn_id) do
    %{"id" => id, "result" => %{"turn" => %{"id" => turn_id, "status" => "inProgress"}}}
  end

  # Start a turn with start_turn/3 and answer turn/start with `turn_id`.
  defp start_async_turn(session, controller, turn_id, input \\ "go") do
    task = Task.async(fn -> DuplexSession.start_turn(session, input) end)
    %{"id" => id, "method" => "turn/start"} = next_message(controller)
    TestAdapter.emit(controller, turn_start_response(id, turn_id))
    assert {:ok, ^turn_id} = Task.await(task)
  end

  describe "start_link/1" do
    test "runs the handshake and starts a thread" do
      controller = TestAdapter.start_controller()

      {:ok, session} =
        DuplexSession.start_link(
          adapter: TestAdapter,
          adapter_opts: [controller: controller],
          thread_params: [model: "o3", approvalPolicy: "on-request"],
          client_info: %{"name" => "bus", "version" => "1.0.0"},
          opt_out_notification_methods: ["thread/tokenUsage/updated"]
        )

      assert_receive {:codex_test, ^controller, %{"id" => 1, "method" => "initialize"} = init}

      assert init["params"] == %{
               "clientInfo" => %{"name" => "bus", "version" => "1.0.0"},
               "capabilities" => %{
                 "experimentalApi" => false,
                 "optOutNotificationMethods" => ["thread/tokenUsage/updated"]
               }
             }

      assert_receive {:codex_test, ^controller, %{"method" => "initialized"} = initialized}
      refute Map.has_key?(initialized, "id")

      assert_receive {:codex_test, ^controller, %{"id" => 2, "method" => "thread/start"} = start}
      assert start["params"] == %{"model" => "o3", "approvalPolicy" => "on-request"}

      assert DuplexSession.thread_id(session) == @thread
      assert DuplexSession.thread(session)["model"] == "test-model"
      assert DuplexSession.initialize_response(session)["userAgent"] =~ "codex_wrapper_test"
    end

    test "resumes an existing thread with :thread_id" do
      controller = TestAdapter.start_controller()

      {:ok, session} =
        DuplexSession.start_link(
          adapter: TestAdapter,
          adapter_opts: [controller: controller],
          thread_id: "thr_existing",
          thread_params: %{"cwd" => "/tmp"}
        )

      assert_receive {:codex_test, ^controller, %{"method" => "thread/resume"} = resume}
      assert resume["params"] == %{"threadId" => "thr_existing", "cwd" => "/tmp"}
      assert DuplexSession.thread_id(session) == "thr_existing"
    end

    test "fails when initialize returns an error" do
      Process.flag(:trap_exit, true)
      error = %{"code" => -32_600, "message" => "nope"}
      controller = TestAdapter.start_controller(replies: %{"initialize" => {:error, error}})

      assert {:error, {:rpc_error, ^error}} =
               DuplexSession.start_link(
                 adapter: TestAdapter,
                 adapter_opts: [controller: controller]
               )
    end

    test "fails when thread/start returns no thread id" do
      Process.flag(:trap_exit, true)
      controller = TestAdapter.start_controller(replies: %{"thread/start" => {:result, %{}}})

      assert {:error, {:unexpected_thread_response, %{}}} =
               DuplexSession.start_link(
                 adapter: TestAdapter,
                 adapter_opts: [controller: controller]
               )
    end

    test "fails with :start_timeout when the server does not answer" do
      Process.flag(:trap_exit, true)
      controller = TestAdapter.start_controller(auto_handshake: false)

      assert {:error, :start_timeout} =
               DuplexSession.start_link(
                 adapter: TestAdapter,
                 adapter_opts: [controller: controller],
                 start_timeout: 50
               )
    end

    test "fails when the server exits during the handshake" do
      controller = TestAdapter.start_controller(auto_handshake: false)

      task =
        Task.async(fn ->
          Process.flag(:trap_exit, true)
          DuplexSession.start_link(adapter: TestAdapter, adapter_opts: [controller: controller])
        end)

      assert_receive {:codex_test, ^controller, %{"method" => "initialize"}}
      TestAdapter.exit_status(controller, 1)
      assert {:error, {:exit_status, 1}} = Task.await(task)
    end
  end

  describe "send/3" do
    test "runs a turn and returns the result" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.send(session, "hello", params: [effort: "low"]) end)

      %{"id" => id, "method" => "turn/start", "params" => params} = next_message(controller)

      assert params == %{
               "threadId" => @thread,
               "input" => [%{"type" => "text", "text" => "hello"}],
               "effort" => "low"
             }

      TestAdapter.emit(controller, [
        turn_start_response(id, "turn_1"),
        item_completed("turn_1", agent_item("m1", "first")),
        item_completed("turn_1", agent_item("m2", "done")),
        turn_completed("turn_1", "completed")
      ])

      assert {:ok, %TurnResult{} = result} = Task.await(task)
      assert result.thread_id == @thread
      assert result.turn_id == "turn_1"
      assert result.status == :completed
      assert result.final_response == "done"
      assert Enum.map(result.items, & &1["id"]) == ["m1", "m2"]
    end

    test "prefers the items in turn/completed and reports failures" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.send(session, %{"type" => "text", "text" => "x"}) end)
      %{"id" => id} = next_message(controller)

      error = %{"message" => "model overloaded"}

      TestAdapter.emit(controller, [
        turn_start_response(id, "turn_1"),
        item_completed("turn_1", agent_item("m1", "partial")),
        turn_completed("turn_1", "failed", %{
          "items" => [agent_item("m9", "from turn")],
          "error" => error
        })
      ])

      assert {:ok, result} = Task.await(task)
      assert result.status == :failed
      assert result.error == error
      assert result.final_response == "from turn"
      assert [%{"id" => "m9"}] = result.items
    end

    test "takes the turn id from turn/started when it arrives first" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.send(session, "hi") end)
      %{"id" => id} = next_message(controller)

      TestAdapter.emit(controller, [
        %{
          "method" => "turn/started",
          "params" => %{"threadId" => @thread, "turn" => %{"id" => "turn_7"}}
        },
        turn_completed("turn_7", "completed"),
        turn_start_response(id, "turn_7")
      ])

      assert {:ok, %TurnResult{turn_id: "turn_7", status: :completed}} = Task.await(task)
    end

    test "ignores notifications for other turns and threads" do
      {session, controller} = start_session()
      start_async_turn(session, controller, "turn_1")
      :ok = DuplexSession.subscribe(session)

      other_thread =
        put_in(turn_completed("turn_1", "completed"), ["params", "threadId"], "thr_x")

      TestAdapter.emit(controller, [
        other_thread,
        turn_completed("turn_other", "completed"),
        turn_completed("turn_1", "completed")
      ])

      assert_receive {:codex, {:turn_completed, %TurnResult{turn_id: "turn_1"}}}
      refute_receive {:codex, {:turn_completed, _}}, 50
    end

    test "returns rpc errors from turn/start and frees the session" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.send(session, "hi") end)
      %{"id" => id} = next_message(controller)

      error = %{"code" => -32_602, "message" => "bad input"}
      TestAdapter.emit(controller, %{"id" => id, "error" => error})
      assert {:error, {:rpc_error, ^error}} = Task.await(task)

      task = Task.async(fn -> DuplexSession.start_turn(session, "again") end)
      %{"id" => id2, "method" => "turn/start"} = next_message(controller)
      TestAdapter.emit(controller, turn_start_response(id2, "turn_2"))
      assert {:ok, "turn_2"} = Task.await(task)
    end

    test "allows one turn at a time" do
      {session, controller} = start_session()
      start_async_turn(session, controller, "turn_1")

      assert {:error, :turn_in_progress} = DuplexSession.send(session, "second")
      assert {:error, :turn_in_progress} = DuplexSession.start_turn(session, "second")
    end

    test "times out, interrupts the turn and stays usable" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.send(session, "slow", timeout: 50) end)
      %{"id" => id} = next_message(controller)
      TestAdapter.emit(controller, turn_start_response(id, "turn_1"))

      assert {:error, :timeout} = Task.await(task)

      %{"id" => int_id, "method" => "turn/interrupt", "params" => params} =
        next_message(controller)

      assert params == %{"threadId" => @thread, "turnId" => "turn_1"}
      TestAdapter.emit(controller, [%{"id" => int_id, "result" => %{}}])

      :ok = DuplexSession.subscribe(session)
      TestAdapter.emit(controller, turn_completed("turn_1", "interrupted"))
      assert_receive {:codex, {:turn_completed, %TurnResult{status: :interrupted}}}

      task = Task.async(fn -> DuplexSession.start_turn(session, "next") end)
      %{"id" => id2, "method" => "turn/start"} = next_message(controller)
      TestAdapter.emit(controller, turn_start_response(id2, "turn_2"))
      assert {:ok, "turn_2"} = Task.await(task)
    end
  end

  describe "events" do
    test "subscribers get notifications and the turn result" do
      {session, controller} = start_session()
      :ok = DuplexSession.subscribe(session)
      start_async_turn(session, controller, "turn_1")

      delta = %{
        "method" => "item/agentMessage/delta",
        "params" => %{
          "threadId" => @thread,
          "turnId" => "turn_1",
          "itemId" => "m1",
          "delta" => "Hel"
        }
      }

      TestAdapter.emit(controller, [delta, turn_completed("turn_1", "completed")])

      assert_receive {:codex, {:notification, "item/agentMessage/delta", %{"delta" => "Hel"}}}
      assert_receive {:codex, {:notification, "turn/completed", _}}
      assert_receive {:codex, {:turn_completed, %TurnResult{turn_id: "turn_1"}}}
    end

    test "unsubscribe stops delivery and dead subscribers are dropped" do
      {session, controller} = start_session()
      :ok = DuplexSession.subscribe(session)
      :ok = DuplexSession.subscribe(session)
      :ok = DuplexSession.unsubscribe(session)

      parent = self()

      subscriber =
        spawn(fn ->
          :ok = DuplexSession.subscribe(session)
          send(parent, :subscribed)
        end)

      assert_receive :subscribed
      ref = Process.monitor(subscriber)
      assert_receive {:DOWN, ^ref, :process, ^subscriber, _}

      TestAdapter.emit(controller, %{"method" => "thread/tokenUsage/updated", "params" => %{}})
      refute_receive {:codex, _}, 50
      assert Process.alive?(session)
    end

    test "split lines and CRLF are reassembled" do
      {session, controller} = start_session()
      :ok = DuplexSession.subscribe(session)

      TestAdapter.emit(controller, [
        ~s({"method":"a","par),
        ~s(ams":{"x":1}}\r\n\n{"method":"b"}\n)
      ])

      assert_receive {:codex, {:notification, "a", %{"x" => 1}}}
      assert_receive {:codex, {:notification, "b", %{}}}
    end

    test "non-object lines are reported as invalid" do
      {session, controller} = start_session()
      :ok = DuplexSession.subscribe(session)

      TestAdapter.emit(controller, ["not json\n", "[1,2]\n", ~s({"x":1}\n)])

      assert_receive {:codex, {:invalid_line, "not json"}}
      assert_receive {:codex, {:invalid_line, "[1,2]"}}
      assert_receive {:codex, {:invalid_line, ~s({"x":1})}}
      assert Process.alive?(session)
    end
  end

  describe "approvals" do
    defp approval(id, kind, params \\ %{}) do
      method =
        case kind do
          :command -> "item/commandExecution/requestApproval"
          :file -> "item/fileChange/requestApproval"
        end

      %{"id" => id, "method" => method, "params" => Map.put(params, "threadId", @thread)}
    end

    test "are declined by default" do
      {_session, controller} = start_session()
      TestAdapter.emit(controller, approval(0, :command))
      assert %{"id" => 0, "result" => %{"decision" => "decline"}} = next_message(controller)
    end

    test "call the handler with the kind and params" do
      handler = fn
        :command_execution, %{"command" => "mix test"} -> :accept
        :file_change, _params -> :accept_for_session
        _kind, _params -> :cancel
      end

      {_session, controller} = start_session(on_approval: handler)

      TestAdapter.emit(controller, [
        approval(10, :command, %{"command" => "mix test"}),
        approval(11, :file),
        approval("s1", :command, %{"command" => "rm -rf /"})
      ])

      assert %{"id" => 10, "result" => %{"decision" => "accept"}} = next_message(controller)

      assert %{"id" => 11, "result" => %{"decision" => "acceptForSession"}} =
               next_message(controller)

      assert %{"id" => "s1", "result" => %{"decision" => "cancel"}} = next_message(controller)
    end

    test "pass the request id to a 3-arity handler and send raw decisions" do
      parent = self()
      amendment = %{"acceptWithExecpolicyAmendment" => %{"execpolicyAmendment" => ["mix"]}}

      handler = fn kind, _params, id ->
        send(parent, {:asked, kind, id})
        {:decision, amendment}
      end

      {_session, controller} = start_session(on_approval: handler)
      TestAdapter.emit(controller, approval(5, :command))

      assert_receive {:asked, :command_execution, 5}
      assert %{"id" => 5, "result" => %{"decision" => ^amendment}} = next_message(controller)
    end

    test "decline on an invalid decision or a raising handler" do
      {_session, controller} = start_session(on_approval: fn _kind, _params -> :maybe end)

      log =
        capture_log(fn ->
          TestAdapter.emit(controller, approval(1, :command))
          assert %{"id" => 1, "result" => %{"decision" => "decline"}} = next_message(controller)
        end)

      assert log =~ ":maybe"

      {_session, controller} = start_session(on_approval: fn _kind, _params -> raise "boom" end)

      log =
        capture_log(fn ->
          TestAdapter.emit(controller, approval(2, :file))
          assert %{"id" => 2, "result" => %{"decision" => "decline"}} = next_message(controller)
        end)

      assert log =~ "boom"
    end

    test "can be deferred and answered later" do
      {session, controller} = start_session(on_approval: fn _kind, _params -> :defer end)
      :ok = DuplexSession.subscribe(session)

      TestAdapter.emit(controller, approval(3, :command, %{"command" => "ls"}))
      method = "item/commandExecution/requestApproval"
      assert_receive {:codex, {:server_request, 3, ^method, %{"command" => "ls"}}}

      assert [%{id: 3, method: ^method, params: %{"command" => "ls"}}] =
               DuplexSession.pending_requests(session)

      assert {:error, :invalid_decision} = DuplexSession.respond_to_approval(session, 3, :defer)
      assert {:error, :unknown_request} = DuplexSession.respond_to_approval(session, 99, :accept)
      assert :ok = DuplexSession.respond_to_approval(session, 3, :accept)
      assert %{"id" => 3, "result" => %{"decision" => "accept"}} = next_message(controller)
      assert [] = DuplexSession.pending_requests(session)
      assert {:error, :unknown_request} = DuplexSession.respond_to_approval(session, 3, :accept)
    end

    test "deferred past :server_request_timeout are declined" do
      {session, controller} =
        start_session(on_approval: fn _kind, _params -> :defer end, server_request_timeout: 30)

      :ok = DuplexSession.subscribe(session)
      TestAdapter.emit(controller, approval(4, :file))

      assert %{"id" => 4, "result" => %{"decision" => "decline"}} = next_message(controller)
      assert_receive {:codex, {:server_request_resolved, 4}}
      assert [] = DuplexSession.pending_requests(session)
    end

    test "deferrals are dropped on serverRequest/resolved" do
      {session, controller} = start_session(on_approval: fn _kind, _params -> :defer end)
      :ok = DuplexSession.subscribe(session)
      TestAdapter.emit(controller, approval(6, :command))
      assert_receive {:codex, {:server_request, 6, _, _}}

      TestAdapter.emit(controller, %{
        "method" => "serverRequest/resolved",
        "params" => %{"threadId" => @thread, "requestId" => 6}
      })

      assert_receive {:codex, {:server_request_resolved, 6}}
      assert [] = DuplexSession.pending_requests(session)
      assert {:error, :unknown_request} = DuplexSession.respond_to_approval(session, 6, :accept)
    end
  end

  describe "other server requests" do
    test "get a JSON-RPC error by default" do
      {_session, controller} = start_session()

      TestAdapter.emit(controller, %{
        "id" => 7,
        "method" => "item/tool/requestUserInput",
        "params" => %{}
      })

      assert %{"id" => 7, "error" => %{"code" => -32_601, "message" => message}} =
               next_message(controller)

      assert message =~ "item/tool/requestUserInput"
    end

    test "go to :on_server_request" do
      handler = fn
        "item/tool/call", %{"tool" => "lookup"}, _id -> {:ok, %{"contentItems" => []}}
        "mcpServer/elicitation/request", _params, _id -> {:error, -32_000, "no", %{"why" => 1}}
        _method, _params, _id -> :bogus
      end

      {_session, controller} = start_session(on_server_request: handler)

      log =
        capture_log(fn ->
          TestAdapter.emit(controller, [
            %{"id" => 1, "method" => "item/tool/call", "params" => %{"tool" => "lookup"}},
            %{"id" => 2, "method" => "mcpServer/elicitation/request", "params" => %{}},
            %{"id" => 3, "method" => "attestation/generate"}
          ])

          assert %{"id" => 1, "result" => %{"contentItems" => []}} = next_message(controller)

          assert %{"id" => 2, "error" => %{"code" => -32_000, "data" => %{"why" => 1}}} =
                   next_message(controller)

          assert %{"id" => 3, "error" => %{"code" => -32_603}} = next_message(controller)
        end)

      assert log =~ "attestation/generate"
    end

    test "can be deferred, answered with respond/3, or timed out" do
      {session, controller} =
        start_session(
          on_server_request: fn _method, _params, _id -> :defer end,
          server_request_timeout: 200
        )

      TestAdapter.emit(controller, [
        %{"id" => 1, "method" => "item/tool/requestUserInput", "params" => %{"q" => 1}},
        %{"id" => 2, "method" => "item/tool/requestUserInput", "params" => %{"q" => 2}}
      ])

      wait_until(fn -> length(DuplexSession.pending_requests(session)) == 2 end)

      assert {:error, :invalid_reply} = DuplexSession.respond(session, 1, :nope)
      assert {:error, :invalid_reply} = DuplexSession.respond(session, 1, :defer)
      assert {:error, :unknown_request} = DuplexSession.respond(session, 9, {:ok, %{}})
      assert :ok = DuplexSession.respond(session, 1, {:ok, %{"answers" => %{}}})
      assert %{"id" => 1, "result" => %{"answers" => %{}}} = next_message(controller)

      assert %{"id" => 2, "error" => %{"code" => -32_000}} = next_message(controller, 1_000)
    end
  end

  describe "steer/3 and interrupt/2" do
    test "require an active turn" do
      {session, _controller} = start_session()
      assert {:error, :no_active_turn} = DuplexSession.steer(session, "more")
      assert {:error, :no_active_turn} = DuplexSession.interrupt(session)
    end

    test "steer sends input with the expected turn id" do
      {session, controller} = start_session()
      start_async_turn(session, controller, "turn_1")

      task = Task.async(fn -> DuplexSession.steer(session, "also check docs") end)

      %{"id" => id, "method" => "turn/steer", "params" => params} = next_message(controller)

      assert params == %{
               "threadId" => @thread,
               "input" => [%{"type" => "text", "text" => "also check docs"}],
               "expectedTurnId" => "turn_1"
             }

      TestAdapter.emit(controller, %{"id" => id, "result" => %{"turnId" => "turn_1"}})
      assert {:ok, "turn_1"} = Task.await(task)
    end

    test "steer returns rpc errors" do
      {session, controller} = start_session()
      start_async_turn(session, controller, "turn_1")
      task = Task.async(fn -> DuplexSession.steer(session, "x") end)
      %{"id" => id} = next_message(controller)

      TestAdapter.emit(controller, %{"id" => id, "error" => %{"code" => 1, "message" => "stale"}})
      assert {:error, {:rpc_error, %{"message" => "stale"}}} = Task.await(task)
    end

    test "interrupt stops the running turn" do
      {session, controller} = start_session()
      send_task = Task.async(fn -> DuplexSession.send(session, "long job") end)
      %{"id" => id} = next_message(controller)
      TestAdapter.emit(controller, turn_start_response(id, "turn_1"))

      wait_until(fn -> match?(%{turn: %{id: "turn_1"}}, :sys.get_state(session)) end)

      task = Task.async(fn -> DuplexSession.interrupt(session) end)

      %{"id" => int_id, "method" => "turn/interrupt", "params" => params} =
        next_message(controller)

      assert params == %{"threadId" => @thread, "turnId" => "turn_1"}

      TestAdapter.emit(controller, [
        %{"id" => int_id, "result" => %{}},
        turn_completed("turn_1", "interrupted")
      ])

      assert :ok = Task.await(task)
      assert {:ok, %TurnResult{status: :interrupted}} = Task.await(send_task)
    end

    test "interrupt before the turn id is known is sent once it is" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.start_turn(session, "go") end)
      %{"id" => id, "method" => "turn/start"} = next_message(controller)

      assert :ok = DuplexSession.interrupt(session)

      TestAdapter.emit(controller, turn_start_response(id, "turn_1"))
      assert {:ok, "turn_1"} = Task.await(task)

      assert %{"method" => "turn/interrupt", "params" => %{"turnId" => "turn_1"}} =
               next_message(controller)
    end
  end

  describe "request/4 and notify/3" do
    test "send arbitrary requests and notifications" do
      {session, controller} = start_session()
      task = Task.async(fn -> DuplexSession.request(session, "model/list", %{"limit" => 1}) end)

      %{"id" => id, "method" => "model/list", "params" => %{"limit" => 1}} =
        next_message(controller)

      TestAdapter.emit(controller, %{"id" => id, "result" => %{"data" => []}})
      assert {:ok, %{"data" => []}} = Task.await(task)

      task = Task.async(fn -> DuplexSession.request(session, "thread/list") end)
      %{"id" => id} = next_message(controller)
      TestAdapter.emit(controller, %{"id" => id, "error" => %{"code" => -1, "message" => "x"}})
      assert {:error, {:rpc_error, %{"code" => -1}}} = Task.await(task)

      assert :ok = DuplexSession.notify(session, "custom/ping")
      message = next_message(controller)
      assert message == %{"method" => "custom/ping"}
    end
  end

  describe "exit" do
    test "pending calls fail and subscribers are told when the server exits" do
      Process.flag(:trap_exit, true)
      {session, controller} = start_session()
      :ok = DuplexSession.subscribe(session)

      send_task = Task.async(fn -> DuplexSession.send(session, "hi") end)
      %{"method" => "turn/start"} = next_message(controller)
      request_task = Task.async(fn -> DuplexSession.request(session, "model/list") end)
      %{"method" => "model/list"} = next_message(controller)

      TestAdapter.exit_status(controller, 2)

      assert {:error, {:session_exit, {:exit_status, 2}}} = Task.await(send_task)
      assert {:error, {:session_exit, {:exit_status, 2}}} = Task.await(request_task)
      assert_receive {:codex, {:exit, %{reason: {:exit_status, 2}, stderr: ""}}}
      assert_receive {:EXIT, ^session, {:shutdown, {:exit_status, 2}}}
    end

    test "an overlong line stops the session" do
      Process.flag(:trap_exit, true)
      {session, controller} = start_session(max_line_bytes: 256)
      TestAdapter.emit(controller, String.duplicate("x", 300))
      assert_receive {:EXIT, ^session, {:shutdown, {:line_too_long, 256}}}
    end

    test "the session stops when its owner exits" do
      Process.flag(:trap_exit, true)
      owner = spawn(fn -> receive(do: (:stop -> :ok)) end)
      {session, _controller} = start_session(owner: owner)

      send(owner, :stop)
      assert_receive {:EXIT, ^session, {:shutdown, :owner_down}}
    end

    test "stop/1 closes the transport" do
      {session, controller} = start_session()
      ref = Process.monitor(controller)
      assert :ok = DuplexSession.stop(session)
      assert_receive {:DOWN, ^ref, :process, ^controller, _}
    end
  end

  describe "helpers" do
    test "normalize_input/1" do
      text = %{"type" => "text", "text" => "hi"}
      image = %{"type" => "localImage", "path" => "/tmp/a.png"}

      assert DuplexSession.normalize_input("hi") == [text]
      assert DuplexSession.normalize_input(image) == [image]
      assert DuplexSession.normalize_input([text, image]) == [text, image]
    end

    test "split_lines/1" do
      assert DuplexSession.split_lines("") == {[], ""}
      assert DuplexSession.split_lines("a\nb") == {["a"], "b"}
      assert DuplexSession.split_lines("a\nb\n") == {["a", "b"], ""}
    end
  end

  defp wait_until(fun, attempts \\ 50) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition not met")
      true -> Process.sleep(10) && wait_until(fun, attempts - 1)
    end
  end
end
