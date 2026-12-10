defmodule CodexWrapper.DuplexSession.Adapter do
  @moduledoc """
  Transport seam for `CodexWrapper.DuplexSession`.

  A session drives `codex app-server` through three operations: open the
  transport, write one JSON-RPC line to it, close it. Inbound traffic
  arrives in the session's mailbox as:

    * `{handle, {:data, chunk}}` -- raw stdout bytes
    * `{handle, {:exit_status, code}}` -- the subprocess exited
    * `{:EXIT, handle, reason}` -- the transport process or port exited

  where `handle` is the value `open/1` returned. The session traps exits.

  Two implementations ship:

    * `CodexWrapper.DuplexSession.Adapter.Port` -- the default; a real
      `codex app-server` over an Erlang port.
    * `CodexWrapper.DuplexSession.Adapter.Test` -- an in-process double for
      tests that do not need the CLI.
  """

  @typedoc "Opaque transport handle returned by `open/1`."
  @type handle :: term()

  @typedoc """
  Options passed to `open/1`. Always carries:

    * `:config` -- the `t:CodexWrapper.Config.t/0`
    * `:args` -- CLI arguments after the binary (`["app-server", ...]`)
    * `:owner` -- the session pid inbound messages go to

  Keys from the session's `:adapter_opts` are merged in.
  """
  @type open_opts :: keyword()

  @doc "Start the transport."
  @callback open(open_opts()) :: {:ok, handle()} | {:error, term()}

  @doc "Write iodata (one line, newline included) to the transport."
  @callback command(handle(), iodata()) :: :ok | {:error, term()}

  @doc "Shut the transport down. Idempotent."
  @callback close(handle()) :: :ok

  @doc "Optionally return up to `max_bytes` of the child's recent stderr."
  @callback stderr_tail(handle(), max_bytes :: non_neg_integer()) :: binary()

  @optional_callbacks stderr_tail: 2
end
