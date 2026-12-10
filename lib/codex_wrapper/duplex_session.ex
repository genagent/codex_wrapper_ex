defmodule CodexWrapper.DuplexSession do
  @moduledoc """
  Long-lived Codex session over `codex app-server` (JSON-RPC on stdio).

  Holds one `codex app-server` process open across many turns on one
  thread. Complementary to `CodexWrapper.Session` and
  `CodexWrapper.SessionServer`, which run one `codex exec` (or
  `exec resume`) per turn: those are the default. Use this module when a
  host needs what a one-shot process cannot give it:

    * decide approvals at run time instead of fixing a policy per process
    * add input to a running turn (`steer/3`)
    * stop a turn and keep the session (`interrupt/2`)
    * stream items and deltas to subscribers while a turn runs

  The API mirrors `ClaudeWrapper.DuplexSession` where the protocols allow.
  `codex app-server` is marked experimental by the Codex CLI; method names
  here follow its v2 protocol.

  ## Usage

      on_approval = fn
        :command_execution, %{"command" => "mix test"} -> :accept
        _kind, _params -> :decline
      end

      {:ok, pid} =
        CodexWrapper.DuplexSession.start_link(
          config: CodexWrapper.Config.new(working_dir: "/path/to/project"),
          thread_params: %{"approvalPolicy" => "on-request"},
          on_approval: on_approval
        )

      :ok = CodexWrapper.DuplexSession.subscribe(pid)

      {:ok, result} = CodexWrapper.DuplexSession.send(pid, "Run the tests.")
      result.status         #=> :completed
      result.final_response #=> "All 42 tests pass."

      CodexWrapper.DuplexSession.stop(pid)

  `start_link/1` returns once the handshake (`initialize`, `initialized`)
  and `thread/start` have completed, so `thread_id/1` is set from the start.
  Pass `:thread_id` to `thread/resume` an existing thread instead.

  ## Turns

  One turn runs at a time.

    * `send/3` starts a turn and blocks until `turn/completed`, returning a
      `CodexWrapper.DuplexSession.TurnResult`. On its `:timeout` (default
      10 minutes) the caller gets `{:error, :timeout}` and the session
      interrupts the turn.
    * `start_turn/3` starts a turn and returns its id once the server has
      accepted it. Completion arrives as a `{:turn_completed, result}` event.
    * `steer/3` adds input to the running turn (`turn/steer`).
    * `interrupt/2` stops the running turn (`turn/interrupt`). The turn then
      completes with status `:interrupted`. Before the server has assigned
      the turn an id, the interrupt is sent as soon as it does.

  ## Approvals and other server requests

  `item/commandExecution/requestApproval` and
  `item/fileChange/requestApproval` go to `:on_approval`, called in the
  session process as `(kind, params)` or `(kind, params, request_id)`, where
  `kind` is `:command_execution` or `:file_change` and `params` is the
  request's params map (string keys). It returns a `t:approval_decision/0`:

    * `:accept`, `:accept_for_session`, `:decline`, `:cancel`
    * `{:decision, value}` -- any other protocol decision, sent as given
      (for example `%{"acceptWithExecpolicyAmendment" => ...}`)
    * `:defer` -- answer later with `respond_to_approval/3`

  The default, `decline_all/2`, declines everything. With an approval
  policy of `never` the server sends no approval requests.

  Every other server request (`item/permissions/requestApproval`,
  `item/tool/requestUserInput`, `mcpServer/elicitation/request`,
  `item/tool/call`, ...) goes to `:on_server_request` as
  `(method, params, request_id)` and returns a `t:request_reply/0`. The
  default, `unsupported_request/3`, answers with a JSON-RPC error so the
  server is never left waiting.

  A deferred request is announced to subscribers as
  `{:server_request, request_id, method, params}` and listed by
  `pending_requests/1`. With `:server_request_timeout` set, a request still
  open at the deadline is declined (approvals) or answered with an error.
  When the server reports `serverRequest/resolved` (for example after an
  interrupt), the deferral is dropped. Callbacks run in the session process:
  keep them fast and defer slow decisions. An exception in a callback is
  logged and answered as a decline or an error.

  ## Subscriber events

  Subscribers receive `{:codex, event}`:

    * `{:notification, method, params}` -- every server notification, for
      example `turn/started`, `item/started`, `item/agentMessage/delta`,
      `item/completed`, `turn/completed`, `thread/tokenUsage/updated`, `error`
    * `{:turn_completed, %TurnResult{}}` -- the session's own turn finished
    * `{:server_request, request_id, method, params}` -- a deferred request
    * `{:server_request_resolved, request_id}` -- a deferred request was
      resolved by the server or answered at its deadline
    * `{:invalid_line, line}` -- a stdout line that is not a JSON object
    * `{:exit, %{reason: reason, stderr: tail}}` -- the session is ending

  Subscribers are monitored and removed when they exit. Delivery is a plain
  `send/2` into each mailbox, with no bound: drain promptly.

  ## Lifecycle and supervision

  The child spec is `restart: :temporary`: a restarted session would start
  a new thread, so a supervisor should not do it silently. Run sessions
  under a `DynamicSupervisor` and resume with `:thread_id` when needed:

      DynamicSupervisor.start_child(MySessions, {CodexWrapper.DuplexSession, opts})

  When the server exits, every pending call gets `{:error, {:session_exit,
  reason}}`, subscribers get `{:exit, ...}` with the stderr tail, and the
  session stops with `{:shutdown, reason}`. With `:owner`, the session stops
  when that process exits. `stop/3` closes the server's stdin; see
  `CodexWrapper.DuplexSession.Adapter.Port` for the cleanup schedule.
  """

  use GenServer, restart: :temporary
  require Logger
  import Kernel, except: [send: 2]

  alias CodexWrapper.Config
  alias CodexWrapper.DuplexSession.{Adapter, TurnResult}

  @default_start_timeout 30_000
  @default_turn_timeout 600_000
  @default_request_timeout 30_000
  @default_max_line_bytes 16 * 1024 * 1024
  @default_stderr_capture_bytes 16 * 1024

  @approval_methods %{
    "item/commandExecution/requestApproval" => :command_execution,
    "item/fileChange/requestApproval" => :file_change
  }

  @decisions %{
    accept: "accept",
    accept_for_session: "acceptForSession",
    decline: "decline",
    cancel: "cancel"
  }

  @typedoc "Kind of approval request."
  @type approval_kind :: :command_execution | :file_change

  @type approval_decision ::
          :accept | :accept_for_session | :decline | :cancel | {:decision, term()} | :defer

  @typedoc "JSON-RPC request id from the server: an integer or a string."
  @type request_id :: integer() | String.t()

  @type approval_handler ::
          (approval_kind(), map() -> approval_decision())
          | (approval_kind(), map(), request_id() -> approval_decision())

  @typedoc """
  Reply to a server request:

    * `{:ok, result}` -- a JSON-RPC result
    * `{:error, code, message}` / `{:error, code, message, data}` -- a
      JSON-RPC error
    * `:defer` -- answer later with `respond/3`
  """
  @type request_reply ::
          {:ok, term()}
          | {:error, integer(), String.t()}
          | {:error, integer(), String.t(), term()}
          | :defer

  @type request_handler :: (String.t(), map(), request_id() -> request_reply())

  @typedoc "User input: a prompt string, one input map, or a list of input maps."
  @type input :: String.t() | map() | [map()]

  @type option ::
          {:config, Config.t()}
          | {:thread_id, String.t()}
          | {:thread_params, map() | keyword()}
          | {:client_info, map()}
          | {:experimental_api, boolean()}
          | {:opt_out_notification_methods, [String.t()]}
          | {:extra_args, [String.t()]}
          | {:on_approval, approval_handler()}
          | {:on_server_request, request_handler()}
          | {:server_request_timeout, timeout()}
          | {:start_timeout, timeout()}
          | {:max_line_bytes, pos_integer()}
          | {:stderr_capture_bytes, non_neg_integer()}
          | {:adapter, module()}
          | {:adapter_opts, keyword()}
          | {:owner, pid()}
          | {:name, GenServer.name()}

  # --- Client API ---

  @doc """
  Start a session: open `codex app-server`, run the handshake and start or
  resume a thread.

  ## Options

    * `:config` - `%CodexWrapper.Config{}` (default `Config.new()`). Binary,
      working directory and environment are used; runners are not.
    * `:thread_id` - resume this thread with `thread/resume` instead of
      starting one
    * `:thread_params` - extra params for `thread/start` or `thread/resume`
      (map or keyword list), protocol (camelCase) keys: `"model"`, `"cwd"`, `"approvalPolicy"`,
      `"sandbox"`, `"ephemeral"`, `"baseInstructions"`, ...
    * `:client_info` - `clientInfo` for `initialize` (default
      `%{"name" => "codex_wrapper", "version" => <this library's version>}`)
    * `:experimental_api` - set `capabilities.experimentalApi` (default `false`)
    * `:opt_out_notification_methods` - notification methods the server
      should not send
    * `:extra_args` - CLI arguments after `app-server` (for example
      `["-c", "model=\\"o3\\""]`)
    * `:on_approval` - see the module doc (default `decline_all/2`)
    * `:on_server_request` - see the module doc (default `unsupported_request/3`)
    * `:server_request_timeout` - deadline for deferred server requests
      (default `:infinity`)
    * `:start_timeout` - bound on handshake plus thread start (default 30 s)
    * `:max_line_bytes` - longest accepted stdout line; a longer one stops
      the session with `{:line_too_long, max}` (default 16 MiB, since
      `thread/resume` returns history)
    * `:stderr_capture_bytes` - stderr tail kept for exit reports (default 16 KiB)
    * `:adapter`, `:adapter_opts` - transport; see
      `CodexWrapper.DuplexSession.Adapter`
    * `:owner` - stop the session when this process exits
    * `:name` - register the session
  """
  @spec start_link([option()]) :: GenServer.on_start()
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name)
    start_timeout = Keyword.get(opts, :start_timeout, @default_start_timeout)
    gen_opts = if name, do: [name: name], else: []
    gen_opts = [{:timeout, gen_timeout(start_timeout)} | gen_opts]
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  defp gen_timeout(:infinity), do: :infinity
  defp gen_timeout(ms) when is_integer(ms), do: ms + 5_000

  @doc "The thread id this session runs on."
  @spec thread_id(GenServer.server()) :: String.t()
  def thread_id(server), do: GenServer.call(server, :thread_id)

  @doc "The `thread/start` or `thread/resume` result."
  @spec thread(GenServer.server()) :: map()
  def thread(server), do: GenServer.call(server, :thread)

  @doc "The server's `initialize` result (`userAgent`, `codexHome`, ...)."
  @spec initialize_response(GenServer.server()) :: map()
  def initialize_response(server), do: GenServer.call(server, :initialize_response)

  @doc """
  Run a turn and wait for it to complete.

  ## Options

    * `:params` - extra `turn/start` params, map or keyword list (`"model"`, `"effort"`,
      `"approvalPolicy"`, `"outputSchema"`, `"cwd"`, ...)
    * `:timeout` - how long to wait for `turn/completed` (default 10
      minutes, or `:infinity`). On timeout the call returns
      `{:error, :timeout}` and the turn is interrupted.

  Returns `{:error, :turn_in_progress}` if a turn is running.
  """
  @spec send(GenServer.server(), input(), keyword()) :: {:ok, TurnResult.t()} | {:error, term()}
  def send(server, input, opts \\ []) do
    GenServer.call(server, {:turn, :sync, normalize_input(input), opts}, :infinity)
  end

  @doc """
  Start a turn without waiting for it. Returns the turn id once the server
  accepted the turn; completion arrives as `{:codex, {:turn_completed, result}}`.

  Takes `:params` like `send/3`, and `:request_timeout` (default 30 s).
  """
  @spec start_turn(GenServer.server(), input(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def start_turn(server, input, opts \\ []) do
    timeout = Keyword.get(opts, :request_timeout, @default_request_timeout)
    GenServer.call(server, {:turn, :async, normalize_input(input), opts}, timeout)
  end

  @doc """
  Add input to the running turn (`turn/steer`). Returns the turn id, or
  `{:error, :no_active_turn}`.
  """
  @spec steer(GenServer.server(), input(), timeout()) :: {:ok, String.t()} | {:error, term()}
  def steer(server, input, timeout \\ @default_request_timeout) do
    GenServer.call(server, {:steer, normalize_input(input)}, timeout)
  end

  @doc """
  Interrupt the running turn (`turn/interrupt`). The turn completes with
  status `:interrupted`. Returns `{:error, :no_active_turn}` when idle.
  """
  @spec interrupt(GenServer.server(), timeout()) :: :ok | {:error, term()}
  def interrupt(server, timeout \\ @default_request_timeout) do
    GenServer.call(server, :interrupt, timeout)
  end

  @doc "Subscribe the calling process to `{:codex, event}` messages."
  @spec subscribe(GenServer.server()) :: :ok
  def subscribe(server), do: GenServer.call(server, {:subscribe, self()})

  @doc "Unsubscribe the calling process."
  @spec unsubscribe(GenServer.server()) :: :ok
  def unsubscribe(server), do: GenServer.call(server, {:unsubscribe, self()})

  @doc "Answer a deferred approval request."
  @spec respond_to_approval(GenServer.server(), request_id(), approval_decision()) ::
          :ok | {:error, :unknown_request | :invalid_decision}
  def respond_to_approval(_server, _request_id, :defer), do: {:error, :invalid_decision}

  def respond_to_approval(server, request_id, decision) do
    GenServer.call(server, {:respond_to_approval, request_id, decision})
  end

  @doc """
  Answer any deferred server request with `{:ok, result}` or
  `{:error, code, message}` / `{:error, code, message, data}`.
  """
  @spec respond(GenServer.server(), request_id(), request_reply()) ::
          :ok | {:error, :unknown_request | :invalid_reply}
  def respond(_server, _request_id, :defer), do: {:error, :invalid_reply}

  def respond(server, request_id, reply),
    do: GenServer.call(server, {:respond, request_id, reply})

  @doc "Deferred server requests not yet answered."
  @spec pending_requests(GenServer.server()) :: [
          %{id: request_id(), method: String.t(), params: map()}
        ]
  def pending_requests(server), do: GenServer.call(server, :pending_requests)

  @doc """
  Send any client request and wait for its response. Returns
  `{:ok, result}` or `{:error, {:rpc_error, error}}` with the server's
  error map.

      DuplexSession.request(pid, "thread/read", %{"threadId" => id})
  """
  @spec request(GenServer.server(), String.t(), map(), timeout()) ::
          {:ok, term()} | {:error, term()}
  def request(server, method, params \\ %{}, timeout \\ @default_request_timeout)
      when is_binary(method) and is_map(params) do
    GenServer.call(server, {:request, method, params}, timeout)
  end

  @doc "Send a client notification."
  @spec notify(GenServer.server(), String.t(), map() | nil) :: :ok | {:error, term()}
  def notify(server, method, params \\ nil) when is_binary(method) do
    GenServer.call(server, {:notify, method, params})
  end

  @doc "Stop the session, closing the server's stdin."
  @spec stop(GenServer.server(), term(), timeout()) :: :ok
  def stop(server, reason \\ :normal, timeout \\ 5_000),
    do: GenServer.stop(server, reason, timeout)

  @doc "Default `:on_approval`: decline every request."
  @spec decline_all(approval_kind(), map()) :: approval_decision()
  def decline_all(_kind, _params), do: :decline

  @doc "Default `:on_server_request`: answer with a JSON-RPC error."
  @spec unsupported_request(String.t(), map(), request_id()) :: request_reply()
  def unsupported_request(method, _params, _request_id),
    do: {:error, -32_601, "codex_wrapper: no handler for #{method}"}

  @doc false
  @spec normalize_input(input()) :: [map()]
  def normalize_input(text) when is_binary(text), do: [%{"type" => "text", "text" => text}]
  def normalize_input(input) when is_map(input), do: [input]
  def normalize_input(input) when is_list(input), do: input

  # --- Server ---

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    config = Keyword.get_lazy(opts, :config, &Config.new/0)
    adapter = Keyword.get(opts, :adapter, Adapter.Port)
    args = Config.base_args(config) ++ ["app-server" | Keyword.get(opts, :extra_args, [])]

    open_opts =
      [config: config, args: args, owner: self()] ++
        stderr_opt(opts) ++ Keyword.get(opts, :adapter_opts, [])

    case adapter.open(open_opts) do
      {:ok, handle} -> start_session(new_state(opts, adapter, handle), opts)
      {:error, reason} -> {:stop, reason}
    end
  end

  defp stderr_opt(opts) do
    case Keyword.fetch(opts, :stderr_capture_bytes) do
      {:ok, bytes} -> [stderr_capture_bytes: bytes]
      :error -> []
    end
  end

  defp new_state(opts, adapter, handle) do
    %{
      adapter: adapter,
      handle: handle,
      buffer: "",
      max_line_bytes: Keyword.get(opts, :max_line_bytes, @default_max_line_bytes),
      stderr_bytes: Keyword.get(opts, :stderr_capture_bytes, @default_stderr_capture_bytes),
      next_id: 1,
      pending: %{},
      awaited: %{},
      subscribers: %{},
      deferred: %{},
      turn: nil,
      thread_id: nil,
      thread: nil,
      initialize_response: nil,
      on_approval: Keyword.get(opts, :on_approval, &__MODULE__.decline_all/2),
      on_server_request: Keyword.get(opts, :on_server_request, &__MODULE__.unsupported_request/3),
      server_request_timeout: Keyword.get(opts, :server_request_timeout, :infinity),
      owner_ref: nil,
      exited: false
    }
  end

  defp start_session(state, opts) do
    deadline = deadline(Keyword.get(opts, :start_timeout, @default_start_timeout))

    case handshake(state, opts, deadline) do
      {:ok, state} ->
        {:ok, monitor_owner(state, Keyword.get(opts, :owner))}

      {:error, reason, state} ->
        close_transport(state)
        {:stop, reason}
    end
  end

  defp handshake(state, opts, deadline) do
    {thread_method, thread_params} = thread_request(opts)

    with {:ok, init, state} <- await_request(state, "initialize", init_params(opts), deadline),
         :ok <- write_or_error(state, %{"method" => "initialized"}),
         {:ok, result, state} <- await_request(state, thread_method, thread_params, deadline) do
      thread_ready(%{state | initialize_response: init}, result)
    else
      {:error, reason, state} -> {:error, reason, state}
      {:error, reason} -> {:error, reason, state}
    end
  end

  defp write_or_error(state, message) do
    case write(state, message) do
      :ok -> :ok
      {:error, reason} -> {:error, {:write_failed, reason}}
    end
  end

  defp thread_ready(state, %{"thread" => %{"id" => id}} = result) when is_binary(id),
    do: {:ok, %{state | thread: result, thread_id: id}}

  defp thread_ready(state, result), do: {:error, {:unexpected_thread_response, result}, state}

  defp init_params(opts) do
    capabilities =
      %{"experimentalApi" => Keyword.get(opts, :experimental_api, false)}
      |> put_present(
        "optOutNotificationMethods",
        Keyword.get(opts, :opt_out_notification_methods)
      )

    %{
      "clientInfo" => Keyword.get_lazy(opts, :client_info, &default_client_info/0),
      "capabilities" => capabilities
    }
  end

  defp default_client_info do
    version =
      case Application.spec(:codex_wrapper, :vsn) do
        nil -> "0.0.0"
        vsn -> to_string(vsn)
      end

    %{"name" => "codex_wrapper", "version" => version}
  end

  defp thread_request(opts) do
    params = opts |> Keyword.get(:thread_params, %{}) |> stringify_keys()

    case Keyword.get(opts, :thread_id) do
      nil -> {"thread/start", params}
      id -> {"thread/resume", Map.put(params, "threadId", id)}
    end
  end

  defp monitor_owner(state, nil), do: state
  defp monitor_owner(state, pid) when is_pid(pid), do: %{state | owner_ref: Process.monitor(pid)}

  # Synchronous request used during init, before the GenServer loop runs.
  defp await_request(state, method, params, deadline) do
    {id, state} = next_id(state)

    case write(state, request_message(id, method, params)) do
      :ok -> await_response(%{state | pending: Map.put(state.pending, id, :await)}, id, deadline)
      {:error, reason} -> {:error, {:write_failed, reason}, state}
    end
  end

  defp await_response(state, id, deadline) do
    case Map.pop(state.awaited, id) do
      {nil, _awaited} -> receive_transport(state, id, deadline)
      {{:ok, result}, awaited} -> {:ok, result, %{state | awaited: awaited}}
      {{:error, error}, awaited} -> {:error, {:rpc_error, error}, %{state | awaited: awaited}}
    end
  end

  defp receive_transport(%{handle: handle} = state, id, deadline) do
    receive do
      {^handle, _event} = msg ->
        continue_await(handle_transport(msg, state), id, deadline)

      {:EXIT, ^handle, _reason} = msg ->
        continue_await(handle_transport(msg, state), id, deadline)
    after
      remaining(deadline) -> {:error, :start_timeout, state}
    end
  end

  defp continue_await({:ok, state}, id, deadline), do: await_response(state, id, deadline)
  defp continue_await({:stop, reason, state}, _id, _deadline), do: {:error, reason, state}

  # --- Calls ---

  @impl true
  def handle_call(:thread_id, _from, state), do: {:reply, state.thread_id, state}
  def handle_call(:thread, _from, state), do: {:reply, state.thread, state}

  def handle_call(:initialize_response, _from, state),
    do: {:reply, state.initialize_response, state}

  def handle_call({:turn, _mode, _input, _opts}, _from, %{turn: %{}} = state),
    do: {:reply, {:error, :turn_in_progress}, state}

  def handle_call({:turn, mode, input, opts}, from, state) do
    params =
      opts
      |> Keyword.get(:params, %{})
      |> stringify_keys()
      |> Map.merge(%{"threadId" => state.thread_id, "input" => input})

    case send_request(state, "turn/start", params, {:turn_start, mode, from}) do
      {:ok, state} -> {:noreply, %{state | turn: new_turn(mode, from, opts)}}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:steer, _input}, _from, %{turn: nil} = state),
    do: {:reply, {:error, :no_active_turn}, state}

  def handle_call({:steer, _input}, _from, %{turn: %{id: nil}} = state),
    do: {:reply, {:error, :no_active_turn}, state}

  def handle_call({:steer, input}, from, state) do
    params = %{"threadId" => state.thread_id, "input" => input, "expectedTurnId" => state.turn.id}
    reply_pending(send_request(state, "turn/steer", params, {:steer, from}))
  end

  def handle_call(:interrupt, _from, %{turn: nil} = state),
    do: {:reply, {:error, :no_active_turn}, state}

  def handle_call(:interrupt, _from, %{turn: %{id: nil} = turn} = state),
    do: {:reply, :ok, %{state | turn: %{turn | interrupt: true}}}

  def handle_call(:interrupt, from, state) do
    params = %{"threadId" => state.thread_id, "turnId" => state.turn.id}
    reply_pending(send_request(state, "turn/interrupt", params, {:interrupt, from}))
  end

  def handle_call({:request, method, params}, from, state),
    do: reply_pending(send_request(state, method, params, {:reply, from}))

  def handle_call({:notify, method, params}, _from, state) do
    message = put_present(%{"method" => method}, "params", params)
    {:reply, write(state, message), state}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    if Map.has_key?(state.subscribers, pid) do
      {:reply, :ok, state}
    else
      ref = Process.monitor(pid)
      {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, pid, ref)}}
    end
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    {ref, subscribers} = Map.pop(state.subscribers, pid)
    if ref, do: Process.demonitor(ref, [:flush])
    {:reply, :ok, %{state | subscribers: subscribers}}
  end

  def handle_call({:respond_to_approval, id, decision}, _from, state) do
    case Map.get(state.deferred, id) do
      %{kind: {:approval, _}} -> answer_deferred(state, id, approval_reply(decision))
      _ -> {:reply, {:error, :unknown_request}, state}
    end
  end

  def handle_call({:respond, id, reply}, _from, state) do
    with %{} <- Map.get(state.deferred, id),
         {:ok, reply} <- handler_reply(reply) do
      answer_deferred(state, id, reply)
    else
      nil -> {:reply, {:error, :unknown_request}, state}
      :error -> {:reply, {:error, :invalid_reply}, state}
    end
  end

  def handle_call(:pending_requests, _from, state) do
    pending =
      Enum.map(state.deferred, fn {id, request} ->
        %{id: id, method: request.method, params: request.params}
      end)

    {:reply, pending, state}
  end

  defp reply_pending({:ok, state}), do: {:noreply, state}
  defp reply_pending({:error, reason, state}), do: {:reply, {:error, reason}, state}

  defp answer_deferred(state, id, reply) do
    {request, deferred} = Map.pop(state.deferred, id)
    cancel_timer(request.timer)
    write_reply(state, id, reply)
    {:reply, :ok, %{state | deferred: deferred}}
  end

  defp new_turn(mode, from, opts) do
    ref = make_ref()
    timeout = Keyword.get(opts, :timeout, @default_turn_timeout)

    timer =
      if mode == :sync and is_integer(timeout),
        do: Process.send_after(self(), {:turn_timeout, ref}, timeout)

    %{
      id: nil,
      ref: ref,
      waiter: if(mode == :sync, do: from),
      items: [],
      interrupt: false,
      timer: timer
    }
  end

  # --- Info ---

  @impl true
  def handle_info({handle, _event} = msg, %{handle: handle} = state), do: transport(msg, state)

  def handle_info({:EXIT, handle, _reason} = msg, %{handle: handle} = state),
    do: transport(msg, state)

  def handle_info({:turn_timeout, ref}, %{turn: %{ref: ref, waiter: from} = turn} = state)
      when from != nil do
    GenServer.reply(from, {:error, :timeout})
    {:noreply, request_interrupt(%{state | turn: %{turn | waiter: nil, timer: nil}})}
  end

  def handle_info({:turn_timeout, _ref}, state), do: {:noreply, state}

  def handle_info({:server_request_timeout, id}, state) do
    case Map.pop(state.deferred, id) do
      {nil, _} ->
        {:noreply, state}

      {request, deferred} ->
        write_reply(state, id, deadline_reply(request.kind))
        broadcast(state, {:server_request_resolved, id})
        {:noreply, %{state | deferred: deferred}}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{owner_ref: ref} = state),
    do: stop_session(:owner_down, state)

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state),
    do: {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}

  def handle_info(_other, state), do: {:noreply, state}

  defp transport(msg, state) do
    case handle_transport(msg, state) do
      {:ok, state} -> {:noreply, state}
      {:stop, reason, state} -> stop_session(reason, state)
    end
  end

  defp stop_session(reason, state),
    do: {:stop, {:shutdown, reason}, fail_all(state, reason)}

  @impl true
  def terminate(reason, state) do
    state = fail_all(state, terminate_reason(reason))
    close_transport(state)
    :ok
  end

  defp terminate_reason({:shutdown, reason}), do: reason
  defp terminate_reason(reason), do: reason

  # --- Transport ---

  defp handle_transport({_handle, {:data, chunk}}, state), do: handle_data(chunk, state)

  defp handle_transport({_handle, {:exit_status, code}}, state),
    do: {:stop, {:exit_status, code}, state}

  defp handle_transport({:EXIT, _handle, reason}, state),
    do: {:stop, {:transport_exit, reason}, state}

  defp handle_transport(_other, state), do: {:ok, state}

  defp handle_data(chunk, state) do
    {lines, rest} = split_lines(state.buffer <> chunk)
    max = state.max_line_bytes

    if byte_size(rest) > max or Enum.any?(lines, &(byte_size(&1) > max)) do
      {:stop, {:line_too_long, max}, state}
    else
      {:ok, Enum.reduce(lines, %{state | buffer: rest}, &handle_line/2)}
    end
  end

  @doc false
  @spec split_lines(binary()) :: {[binary()], binary()}
  def split_lines(data) when is_binary(data) do
    parts = String.split(data, "\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  defp handle_line(line, state) do
    case String.trim_trailing(line, "\r") do
      "" -> state
      line -> decode_line(line, state)
    end
  end

  defp decode_line(line, state) do
    case Jason.decode(line) do
      {:ok, %{} = message} ->
        dispatch(message, state)

      _ ->
        broadcast(state, {:invalid_line, line})
        state
    end
  end

  defp dispatch(%{"id" => id, "method" => method} = msg, state),
    do: handle_server_request(id, method, params(msg), state)

  defp dispatch(%{"method" => method} = msg, state),
    do: handle_notification(method, params(msg), state)

  defp dispatch(%{"id" => id, "error" => error}, state),
    do: handle_response(id, {:error, error}, state)

  defp dispatch(%{"id" => id} = msg, state),
    do: handle_response(id, {:ok, Map.get(msg, "result")}, state)

  defp dispatch(other, state) do
    broadcast(state, {:invalid_line, Jason.encode!(other)})
    state
  end

  defp params(%{"params" => %{} = params}), do: params
  defp params(_msg), do: %{}

  # --- Responses ---

  defp handle_response(id, outcome, state) do
    case Map.pop(state.pending, id) do
      {nil, _pending} -> state
      {kind, pending} -> on_response(kind, id, outcome, %{state | pending: pending})
    end
  end

  defp on_response(:await, id, outcome, state),
    do: %{state | awaited: Map.put(state.awaited, id, outcome)}

  defp on_response({:reply, from}, _id, outcome, state) do
    GenServer.reply(from, rpc_result(outcome))
    state
  end

  defp on_response(:ignore, _id, {:error, error}, state) do
    Logger.warning("codex app-server request failed: #{inspect(error)}")
    state
  end

  defp on_response(:ignore, _id, _outcome, state), do: state

  defp on_response({:steer, from}, _id, {:ok, result}, state) do
    GenServer.reply(from, {:ok, result["turnId"]})
    state
  end

  defp on_response({:interrupt, from}, _id, {:ok, _result}, state) do
    GenServer.reply(from, :ok)
    state
  end

  defp on_response({kind, from}, _id, {:error, error}, state) when kind in [:steer, :interrupt] do
    GenServer.reply(from, {:error, {:rpc_error, error}})
    state
  end

  defp on_response({:turn_start, mode, from}, _id, {:ok, result}, state) do
    turn_id = get_in(result, ["turn", "id"])
    if mode == :async, do: GenServer.reply(from, {:ok, turn_id})
    assign_turn_id(state, turn_id)
  end

  defp on_response({:turn_start, _mode, from}, _id, {:error, error}, state) do
    GenServer.reply(from, {:error, {:rpc_error, error}})
    if state.turn, do: cancel_timer(state.turn.timer)
    %{state | turn: nil}
  end

  defp rpc_result({:ok, result}), do: {:ok, result}
  defp rpc_result({:error, error}), do: {:error, {:rpc_error, error}}

  # The turn id comes from the turn/start response or turn/started,
  # whichever arrives first.
  defp assign_turn_id(%{turn: %{id: nil} = turn} = state, id) when is_binary(id) do
    state = %{state | turn: %{turn | id: id}}
    if turn.interrupt, do: request_interrupt(state), else: state
  end

  defp assign_turn_id(state, _id), do: state

  defp request_interrupt(%{turn: %{id: nil} = turn} = state),
    do: %{state | turn: %{turn | interrupt: true}}

  defp request_interrupt(%{turn: %{id: id}} = state) do
    params = %{"threadId" => state.thread_id, "turnId" => id}

    case send_request(state, "turn/interrupt", params, :ignore) do
      {:ok, state} -> state
      {:error, _reason, state} -> state
    end
  end

  # --- Notifications ---

  defp handle_notification(method, params, state) do
    broadcast(state, {:notification, method, params})
    track(method, params, state)
  end

  defp track("turn/started", %{"turn" => %{"id" => id}} = params, %{turn: %{}} = state) do
    if params["threadId"] == state.thread_id, do: assign_turn_id(state, id), else: state
  end

  defp track("item/completed", %{"item" => item} = params, %{turn: %{} = turn} = state) do
    if own_turn?(state, params["threadId"], params["turnId"]),
      do: %{state | turn: %{turn | items: [item | turn.items]}},
      else: state
  end

  defp track("turn/completed", %{"turn" => %{} = turn_map} = params, %{turn: %{}} = state) do
    if own_turn?(state, params["threadId"], turn_map["id"]),
      do: complete_turn(state, turn_map),
      else: state
  end

  defp track("serverRequest/resolved", %{"requestId" => id}, state) do
    case Map.pop(state.deferred, id) do
      {nil, _} ->
        state

      {request, deferred} ->
        cancel_timer(request.timer)
        broadcast(state, {:server_request_resolved, id})
        %{state | deferred: deferred}
    end
  end

  defp track(_method, _params, state), do: state

  defp own_turn?(state, thread_id, turn_id) do
    thread_id == state.thread_id and (state.turn.id == nil or state.turn.id == turn_id)
  end

  defp complete_turn(%{turn: turn} = state, turn_map) do
    result = TurnResult.build(state.thread_id, turn_map, Enum.reverse(turn.items))
    cancel_timer(turn.timer)
    if turn.waiter, do: GenServer.reply(turn.waiter, {:ok, result})
    broadcast(state, {:turn_completed, result})
    %{state | turn: nil}
  end

  # --- Server requests ---

  defp handle_server_request(id, method, params, state) do
    case Map.fetch(@approval_methods, method) do
      {:ok, kind} ->
        reply = call_approval(state.on_approval, kind, params, id)
        answer(state, id, method, params, {:approval, kind}, reply)

      :error ->
        reply = call_handler(state.on_server_request, method, params, id)
        answer(state, id, method, params, :request, reply)
    end
  end

  defp call_approval(fun, kind, params, id) do
    decision = if is_function(fun, 3), do: fun.(kind, params, id), else: fun.(kind, params)
    approval_reply(decision)
  rescue
    exception ->
      Logger.error("codex approval handler raised: " <> Exception.message(exception))
      approval_reply(:decline)
  end

  defp call_handler(fun, method, params, id) do
    case handler_reply(fun.(method, params, id)) do
      {:ok, reply} ->
        reply

      :error ->
        Logger.warning("codex server request handler returned an invalid reply for #{method}")
        {:error_reply, %{"code" => -32_603, "message" => "codex_wrapper: invalid handler reply"}}
    end
  rescue
    exception ->
      Logger.error("codex server request handler raised: " <> Exception.message(exception))
      {:error_reply, %{"code" => -32_603, "message" => "codex_wrapper: handler raised"}}
  end

  defp approval_reply(:defer), do: :defer
  defp approval_reply({:decision, value}), do: {:result, %{"decision" => value}}

  defp approval_reply(decision) do
    case Map.fetch(@decisions, decision) do
      {:ok, value} ->
        {:result, %{"decision" => value}}

      :error ->
        Logger.warning("codex approval handler returned #{inspect(decision)}; declining")
        {:result, %{"decision" => "decline"}}
    end
  end

  defp handler_reply(:defer), do: {:ok, :defer}
  defp handler_reply({:ok, result}), do: {:ok, {:result, result}}

  defp handler_reply({:error, code, message}) when is_integer(code) and is_binary(message),
    do: {:ok, {:error_reply, %{"code" => code, "message" => message}}}

  defp handler_reply({:error, code, message, data}) when is_integer(code) and is_binary(message),
    do: {:ok, {:error_reply, %{"code" => code, "message" => message, "data" => data}}}

  defp handler_reply(_other), do: :error

  defp answer(state, id, method, params, kind, :defer) do
    timer =
      case state.server_request_timeout do
        ms when is_integer(ms) -> Process.send_after(self(), {:server_request_timeout, id}, ms)
        _ -> nil
      end

    request = %{method: method, params: params, kind: kind, timer: timer}
    broadcast(state, {:server_request, id, method, params})
    %{state | deferred: Map.put(state.deferred, id, request)}
  end

  defp answer(state, id, _method, _params, _kind, reply) do
    write_reply(state, id, reply)
    state
  end

  defp deadline_reply({:approval, _kind}), do: approval_reply(:decline)

  defp deadline_reply(:request),
    do:
      {:error_reply, %{"code" => -32_000, "message" => "codex_wrapper: no reply before deadline"}}

  defp write_reply(state, id, {:result, result}),
    do: write(state, %{"id" => id, "result" => result})

  defp write_reply(state, id, {:error_reply, error}),
    do: write(state, %{"id" => id, "error" => error})

  # --- Exit ---

  defp fail_all(%{exited: true} = state, _reason), do: state

  defp fail_all(state, reason) do
    error = {:error, {:session_exit, reason}}

    state.pending
    |> Map.values()
    |> Enum.flat_map(&pending_from/1)
    |> Enum.concat(turn_waiter(state.turn))
    |> Enum.uniq()
    |> Enum.each(&GenServer.reply(&1, error))

    if state.turn, do: cancel_timer(state.turn.timer)
    Enum.each(state.deferred, fn {_id, request} -> cancel_timer(request.timer) end)
    broadcast(state, {:exit, %{reason: reason, stderr: stderr_tail(state)}})
    %{state | pending: %{}, deferred: %{}, turn: nil, exited: true}
  end

  defp pending_from({:reply, from}), do: [from]
  defp pending_from({:steer, from}), do: [from]
  defp pending_from({:interrupt, from}), do: [from]
  defp pending_from({:turn_start, _mode, from}), do: [from]
  defp pending_from(_kind), do: []

  defp turn_waiter(%{waiter: from}) when from != nil, do: [from]
  defp turn_waiter(_turn), do: []

  defp stderr_tail(%{adapter: adapter, handle: handle, stderr_bytes: bytes}) do
    if function_exported?(adapter, :stderr_tail, 2),
      do: adapter.stderr_tail(handle, bytes),
      else: ""
  end

  defp close_transport(%{adapter: adapter, handle: handle}), do: adapter.close(handle)

  # --- Helpers ---

  defp send_request(state, method, params, kind) do
    {id, state} = next_id(state)

    case write(state, request_message(id, method, params)) do
      :ok -> {:ok, %{state | pending: Map.put(state.pending, id, kind)}}
      {:error, reason} -> {:error, {:write_failed, reason}, state}
    end
  end

  defp request_message(id, method, params),
    do: %{"id" => id, "method" => method, "params" => params}

  defp next_id(state), do: {state.next_id, %{state | next_id: state.next_id + 1}}

  defp write(state, message),
    do: state.adapter.command(state.handle, [Jason.encode_to_iodata!(message), ?\n])

  defp broadcast(state, event) do
    Enum.each(state.subscribers, fn {pid, _ref} -> Kernel.send(pid, {:codex, event}) end)
  end

  defp stringify_keys(params) when is_map(params) or is_list(params),
    do: Map.new(params, fn {k, v} -> {to_string(k), v} end)

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp cancel_timer(nil), do: :ok

  defp cancel_timer(ref) do
    Process.cancel_timer(ref)
    :ok
  end

  defp deadline(:infinity), do: :infinity
  defp deadline(ms) when is_integer(ms), do: System.monotonic_time(:millisecond) + ms

  defp remaining(:infinity), do: :infinity
  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)
end
