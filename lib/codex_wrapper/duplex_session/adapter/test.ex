defmodule CodexWrapper.DuplexSession.Adapter.Test do
  @moduledoc """
  In-process test double for `CodexWrapper.DuplexSession.Adapter`.

  The transport is a controller process the test drives directly; no
  `codex` binary is involved. Create one controller per session and pass it
  as `:controller` in `:adapter_opts`, so `async: true` tests cannot collide.

      controller = CodexWrapper.DuplexSession.Adapter.Test.start_controller(test_pid: self())

      {:ok, session} =
        CodexWrapper.DuplexSession.start_link(
          adapter: CodexWrapper.DuplexSession.Adapter.Test,
          adapter_opts: [controller: controller]
        )

  By default the controller answers the handshake itself: `initialize`,
  `initialized`, `thread/start` (thread id `"thr_test"`, or `:thread_id`)
  and `thread/resume` (echoing the requested id). Every line the session
  writes, handshake included, is decoded and sent to `:test_pid` as
  `{:codex_test, controller, message}`, where `message` is the JSON map with
  string keys. The test answers with `emit/2`.

  Options for `start_controller/1`:

    * `:test_pid` -- where written messages go (default: the caller)
    * `:thread_id` -- id returned by `thread/start` (default `"thr_test"`)
    * `:auto_handshake` -- answer the handshake methods (default `true`)
    * `:replies` -- map of method name to `{:result, map}` or
      `{:error, map}`, overriding the handshake answers
  """

  @behaviour CodexWrapper.DuplexSession.Adapter

  @handshake ["initialize", "initialized", "thread/start", "thread/resume"]

  @impl true
  def open(opts) do
    owner = Keyword.fetch!(opts, :owner)
    controller = Keyword.fetch!(opts, :controller)

    send(controller, {:bind_owner, owner})
    Process.link(controller)
    {:ok, controller}
  end

  @impl true
  def command(controller, iodata) do
    send(controller, {:command, IO.iodata_to_binary(iodata)})
    :ok
  end

  @impl true
  def close(controller) do
    if Process.alive?(controller), do: send(controller, :close)
    :ok
  end

  @impl true
  def stderr_tail(_controller, _max_bytes), do: ""

  @doc "Start a controller. See the module doc for options."
  @spec start_controller(keyword()) :: pid()
  def start_controller(opts \\ []) do
    state = %{
      owner: nil,
      test_pid: Keyword.get(opts, :test_pid, self()),
      thread_id: Keyword.get(opts, :thread_id, "thr_test"),
      auto: Keyword.get(opts, :auto_handshake, true),
      replies: Keyword.get(opts, :replies, %{})
    }

    spawn(fn -> loop(state) end)
  end

  @doc """
  Send messages to the session as server output. A map is JSON-encoded as
  one line; a binary is sent as raw bytes.
  """
  @spec emit(pid(), map() | binary() | [map() | binary()]) :: :ok
  def emit(controller, messages) do
    send(controller, {:emit, List.wrap(messages)})
    :ok
  end

  @doc "Simulate the server exiting with `code`."
  @spec exit_status(pid(), integer()) :: :ok
  def exit_status(controller, code) do
    send(controller, {:exit_status, code})
    :ok
  end

  defp loop(state) do
    receive do
      {:bind_owner, owner} ->
        loop(%{state | owner: owner})

      {:command, data} ->
        data |> String.split("\n", trim: true) |> Enum.each(&handle_line(&1, state))
        loop(state)

      {:emit, messages} ->
        Enum.each(messages, &deliver(state.owner, &1))
        loop(state)

      {:exit_status, code} ->
        if state.owner, do: send(state.owner, {self(), {:exit_status, code}})
        loop(state)

      :close ->
        :ok
    end
  end

  defp handle_line(line, state) do
    message = Jason.decode!(line)

    send(state.test_pid, {:codex_test, self(), message})

    if state.auto and message["method"] in @handshake do
      answer_handshake(message, state)
    end
  end

  defp answer_handshake(%{"id" => id, "method" => method} = message, state) do
    reply =
      case Map.get(state.replies, method) do
        {:error, error} -> %{"id" => id, "error" => error}
        {:result, result} -> %{"id" => id, "result" => result}
        nil -> %{"id" => id, "result" => default_result(message, state)}
      end

    deliver(state.owner, reply)
  end

  # `initialized` is a notification: nothing to answer.
  defp answer_handshake(_notification, _state), do: :ok

  defp default_result(%{"method" => "initialize"}, _state) do
    %{
      "userAgent" => "codex_wrapper_test/0.0.0",
      "codexHome" => "/tmp/codex-test",
      "platformFamily" => "unix",
      "platformOs" => "linux"
    }
  end

  defp default_result(%{"method" => "thread/start"}, state), do: thread_result(state.thread_id)

  defp default_result(%{"method" => "thread/resume", "params" => params}, _state),
    do: thread_result(params["threadId"])

  defp thread_result(id), do: %{"thread" => %{"id" => id}, "model" => "test-model"}

  defp deliver(nil, _message), do: :ok

  defp deliver(owner, message) when is_map(message),
    do: send(owner, {self(), {:data, Jason.encode!(message) <> "\n"}})

  defp deliver(owner, bytes) when is_binary(bytes), do: send(owner, {self(), {:data, bytes}})
end
