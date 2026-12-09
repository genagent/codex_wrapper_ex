defmodule CodexWrapper.History.Follow do
  @moduledoc false
  # Reading a rollout from a saved position. Public entry points are
  # `CodexWrapper.History.read_from/2`, `read_chunk/3` and `follow/2`.

  alias CodexWrapper.History
  alias CodexWrapper.History.{Log, Position}

  @type chunk ::
          {:appended, [%{offset: non_neg_integer(), entry: History.entry()}], Position.t()}
          | :truncated
          | :replaced

  @spec read_chunk(Path.t(), Position.t(), keyword()) ::
          {:ok, chunk()} | {:error, Position.error()}
  def read_chunk(path, %Position{} = from, opts) do
    Log.with_log(path, fn log ->
      # A compressed log is decompressed whole on every call, so reading
      # it in parts would repeat that for each part.
      max_bytes = if Log.compressed?(log), do: nil, else: Keyword.get(opts, :max_bytes)

      cond do
        Log.size(log) < from.offset -> {:ok, :truncated}
        Position.fingerprint(log, from.offset) != from.fingerprint -> {:ok, :replaced}
        true -> {:ok, continue(log, from, max_bytes, path)}
      end
    end)
  rescue
    error in File.Error -> {:error, {:read, error.reason}}
  end

  defp continue(log, from, max_bytes, path) do
    # The byte before the offset is the newline ending an entry, or else
    # the position is inside one and the rest of it is skipped.
    inside? = from.offset > 0 and Log.pread(log, from.offset - 1, 1) != "\n"

    state = %{
      offset: from.offset,
      acc: [],
      inside?: inside?,
      limit: if(max_bytes, do: from.offset + max_bytes, else: :infinity),
      compressed?: Log.compressed?(log)
    }

    %{offset: offset, acc: acc} =
      log |> Log.lines(from.offset, path) |> Enum.reduce_while(state, &step/2)

    {:appended, Enum.reverse(acc), Position.at(log, offset)}
  end

  defp step(line, state) do
    next = state.offset + byte_size(line)
    ended? = String.ends_with?(line, "\n")
    parsed = History.parse_line(line)

    cond do
      state.acc != [] and not within?(next, state.limit) -> {:halt, state}
      # Codex is still writing this line.
      not ended? and not state.compressed? -> {:halt, state}
      # Nothing more is written to a compressed log, so its last line
      # needs no newline, but it still has to parse.
      not ended? and parsed == :error -> {:halt, state}
      true -> {:cont, %{state | offset: next, inside?: false, acc: push(state, parsed)}}
    end
  end

  defp push(%{inside?: false, offset: offset, acc: acc}, {:ok, entry}),
    do: [%{offset: offset, entry: entry} | acc]

  defp push(%{acc: acc}, _parsed), do: acc

  defp within?(_end, :infinity), do: true
  defp within?(end_offset, limit), do: end_offset <= limit

  # --- follow ---

  @spec follow(Path.t(), keyword()) :: Enumerable.t()
  def follow(path, opts) do
    Stream.resource(fn -> start(path, opts) end, &next/1, fn _ -> :ok end)
  end

  defp start(path, opts) do
    position =
      case Keyword.get(opts, :from, :end) do
        %Position{} = position -> {:ok, position}
        :start -> {:ok, %Position{}}
        :end -> Position.before_end(path, 0)
        {:before_end, bytes} -> Position.before_end(path, bytes)
      end

    case position do
      {:ok, position} ->
        %{
          path: path,
          position: position,
          idle_ms: 0,
          done?: false,
          interval: Keyword.get(opts, :interval, 500),
          idle_timeout: Keyword.get(opts, :idle_timeout, :infinity),
          on_reset: Keyword.get(opts, :on_reset, :restart),
          until: Keyword.get(opts, :until)
        }

      {:error, reason} ->
        fail(path, reason)
    end
  end

  defp next(%{done?: true} = state), do: {:halt, state}

  defp next(state) do
    case read_chunk(state.path, state.position, []) do
      {:ok, {:appended, [], position}} ->
        wait(%{state | position: position})

      {:ok, {:appended, records, position}} ->
        {entries, done?} = until(Enum.map(records, & &1.entry), state.until)
        {entries, %{state | position: position, idle_ms: 0, done?: done?}}

      {:ok, reset} when reset in [:truncated, :replaced] ->
        reset(state, reset)

      {:error, reason} ->
        fail(state.path, reason)
    end
  end

  defp fail(path, {:unsupported, :zstd}),
    do: raise(ArgumentError, "reading #{path} needs :zstd, which ships with OTP 28 and later")

  defp fail(path, {:read, reason}),
    do: raise(File.Error, reason: reason, action: "read", path: path)

  defp wait(%{idle_timeout: timeout, idle_ms: idle} = state)
       when is_integer(timeout) and idle >= timeout,
       do: {:halt, state}

  defp wait(state) do
    Process.sleep(state.interval)
    {[], %{state | idle_ms: state.idle_ms + state.interval}}
  end

  defp reset(%{on_reset: :halt} = state, _why), do: {:halt, state}

  defp reset(%{on_reset: :emit} = state, why),
    do: {[{:reset, why}], %{state | position: %Position{}}}

  defp reset(state, _why), do: {[], %{state | position: %Position{}}}

  defp until(entries, nil), do: {entries, false}

  defp until(entries, fun) do
    case Enum.find_index(entries, fun) do
      nil -> {entries, false}
      index -> {Enum.take(entries, index + 1), true}
    end
  end
end
