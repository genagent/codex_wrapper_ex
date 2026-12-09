defmodule Codexw.Common do
  @moduledoc false

  alias CodexWrapper.History

  @spec config_opts(map()) :: keyword()
  def config_opts(args) do
    []
    |> put_present(:binary, args[:codex_bin])
    |> put_present(:working_dir, args[:cwd] && Path.expand(args[:cwd]))
  end

  @spec history(map()) :: {:ok, History.t()} | {:error, term()}
  def history(args) do
    case args[:codex_home] do
      nil -> History.home()
      "" -> History.home()
      home -> {:ok, History.at(home)}
    end
  end

  @spec cwd(map()) :: String.t()
  def cwd(args), do: Path.expand(args[:cwd] || File.cwd!())

  @spec fail(term()) :: {:error, term()}
  def fail(reason) do
    IO.puts(:stderr, "error: " <> describe(reason))
    {:error, reason}
  end

  @spec describe(term()) :: String.t()
  def describe({:ambiguous, ref, ids}), do: "'#{ref}' matches #{Enum.join(ids, ", ")}"
  def describe({:not_found, ref}), do: "no session matches '#{ref}'"
  def describe({:no_session, where}), do: "no sessions found for #{where}"
  def describe({:unsupported, :zstd}), do: "compressed rollout needs OTP 28 (:zstd)"
  def describe({:read, reason}), do: "cannot read rollout: #{:file.format_error(reason)}"
  def describe(:no_answer), do: "session has no agent answer"
  def describe(%{__exception__: true} = e), do: Exception.message(e)
  def describe(binary) when is_binary(binary), do: binary
  def describe(other), do: inspect(other)

  @spec print_json(term()) :: :ok
  def print_json(term), do: IO.puts(Jason.encode_to_iodata!(term, pretty: true))

  defp put_present(opts, _key, nil), do: opts
  defp put_present(opts, key, value), do: Keyword.put(opts, key, value)
end
