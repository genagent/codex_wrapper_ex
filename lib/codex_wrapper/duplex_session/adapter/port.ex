defmodule CodexWrapper.DuplexSession.Adapter.Port do
  @moduledoc """
  Default `CodexWrapper.DuplexSession.Adapter`: `codex app-server` over an
  Erlang port with a writable stdin.

  The port is opened by the session process, so its messages go straight to
  the session. `codex` is started as `/bin/sh -c 'exec "$@" 2>>FILE'`: `exec`
  keeps its pid, and stderr goes to a private 0600 file whose tail the
  session reads when the server exits (`:stderr_capture_bytes` in
  `:adapter_opts`, default 16 KiB; `0` discards stderr). The file is removed
  on `close/1`.

  Closing the port closes the server's stdin, and `codex app-server` exits
  on stdin EOF. A second lifeline port covers a server that does not: when
  the session closes the transport or the BEAM dies, the lifeline waits one
  second, then sends INT, TERM after two more seconds and KILL after one
  more, each only while the pid is still alive. Only the `codex` process is
  signalled; descendants it does not stop itself can outlive it.
  """

  @behaviour CodexWrapper.DuplexSession.Adapter

  alias CodexWrapper.Config

  @default_stderr_capture_bytes 16 * 1024

  @impl true
  def open(opts) do
    config = Keyword.fetch!(opts, :config)
    args = Keyword.fetch!(opts, :args)

    with {:ok, binary} <- resolve_executable(config.binary) do
      start(config, binary, args, opts)
    end
  end

  defp resolve_executable(nil), do: resolve_executable(Config.find_binary())

  defp resolve_executable(binary) when is_binary(binary) do
    cond do
      String.contains?(binary, "/") and File.regular?(binary) -> {:ok, binary}
      path = System.find_executable(binary) -> {:ok, path}
      true -> {:error, {:executable_not_found, binary}}
    end
  end

  defp start(config, binary, args, opts) do
    capture = Keyword.get(opts, :stderr_capture_bytes, @default_stderr_capture_bytes)
    stderr_file = stderr_file(capture)
    cmd_opts = Config.cmd_opts(config)

    port_opts =
      [:binary, :exit_status, :use_stdio, {:args, shell_args(stderr_file, binary, args)}]
      |> add_cd(cmd_opts[:cd])
      |> add_env(cmd_opts[:env] || [])

    port = Port.open({:spawn_executable, "/bin/sh"}, port_opts)
    Process.put({__MODULE__, :stderr, port}, stderr_file)
    open_lifeline(port)
    {:ok, port}
  end

  @impl true
  def command(port, iodata) do
    Port.command(port, iodata)
    :ok
  rescue
    ArgumentError -> {:error, :closed}
  end

  @impl true
  def close(port) do
    close_port(port)

    case Process.delete({__MODULE__, :lifeline, port}) do
      lifeline when is_port(lifeline) -> close_port(lifeline)
      nil -> :ok
    end

    case Process.delete({__MODULE__, :stderr, port}) do
      path when is_binary(path) -> File.rm(path)
      nil -> :ok
    end

    :ok
  end

  @impl true
  def stderr_tail(port, max_bytes) do
    case Process.get({__MODULE__, :stderr, port}) do
      path when is_binary(path) and max_bytes > 0 -> read_tail(path, max_bytes)
      _ -> ""
    end
  end

  defp close_port(port) do
    if Port.info(port) != nil, do: Port.close(port)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp read_tail(path, max_bytes) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      offset = max(size - max_bytes, 0)

      try do
        case :file.pread(file, offset, size - offset) do
          {:ok, data} -> data
          _ -> ""
        end
      after
        File.close(file)
      end
    else
      _ -> ""
    end
  end

  defp stderr_file(0), do: nil

  defp stderr_file(_bytes) do
    path =
      Path.join(
        System.tmp_dir!(),
        "codex-wrapper-stderr-#{System.unique_integer([:positive])}-#{:erlang.phash2(make_ref())}"
      )

    File.write!(path, "", [:exclusive])
    File.chmod!(path, 0o600)
    path
  end

  defp shell_args(nil, binary, args),
    do: ["-c", ~S(exec "$@" 2>/dev/null), "codex-wrapper", binary | args]

  defp shell_args(path, binary, args),
    do: ["-c", ~S(f=$1; shift; exec "$@" 2>>"$f"), "codex-wrapper", path, binary | args]

  defp add_cd(opts, nil), do: opts
  defp add_cd(opts, dir), do: [{:cd, String.to_charlist(dir)} | opts]

  defp add_env(opts, []), do: opts

  defp add_env(opts, env) do
    [{:env, Enum.map(env, fn {key, value} -> {env_part(key), env_part(value)} end)} | opts]
  end

  defp env_part(value) when is_binary(value), do: String.to_charlist(value)
  defp env_part(value) when is_list(value), do: value
  defp env_part(value) when value in [nil, false], do: false

  # A second port whose stdin the BEAM holds. EOF there (the session closed
  # the transport, or the BEAM died) gives the server a second to exit on
  # its own stdin EOF, then escalates. The script never writes to stdout:
  # when a port's output closes the VM closes the port, which would read as
  # EOF.
  defp open_lifeline(port) do
    with {:os_pid, os_pid} <- Port.info(port, :os_pid) do
      lifeline =
        Port.open({:spawn_executable, "/bin/sh"}, [:binary, {:args, lifeline_args(os_pid)}])

      Process.put({__MODULE__, :lifeline, port}, lifeline)
    end
  rescue
    ErlangError -> :ok
  end

  @doc false
  @spec lifeline_args(non_neg_integer()) :: [String.t()]
  def lifeline_args(os_pid) when is_integer(os_pid) do
    script = """
    t=$1
    exec 2>/dev/null
    while read -r _line; do :; done
    [ -x /bin/sleep ] || exit 0
    kill -0 "$t" || exit 0
    /bin/sleep 1
    kill -0 "$t" || exit 0
    kill -s INT "$t"
    /bin/sleep 2
    kill -0 "$t" || exit 0
    kill -s TERM "$t"
    /bin/sleep 1
    kill -0 "$t" || exit 0
    kill -s KILL "$t"
    """

    ["-c", script, "codex-wrapper-lifeline", Integer.to_string(os_pid)]
  end
end
