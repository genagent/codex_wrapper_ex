defmodule CodexWrapper.History.Log do
  @moduledoc false
  # A rollout opened for a positioned read: a plain file, or the
  # decompressed contents of a `.zst` one. Offsets are always counted
  # without compression.

  @type t :: {:plain, :file.io_device()} | {:binary, binary()}

  @doc """
  Run `fun` with the log at `path`, under either of its two names.

  Codex compresses a rollout by writing `<name>.zst` and then removing
  `<name>`, so a caller may hold either path. Tries the plain name, then
  the compressed one, then the plain one again (restored in between).
  """
  @spec with_log(Path.t(), (t() -> result)) ::
          result | {:error, {:read, term()} | {:unsupported, :zstd}}
        when result: term()
  def with_log(path, fun), do: path |> locate(&open_plain/1, &read_compressed/1) |> run(fun)

  # Codex writes the new file before it removes the old one, so a file
  # missing under both names may have been restored in between.
  defp locate(path, open_plain, open_compressed) do
    plain = String.replace_suffix(path, ".zst", "")

    case open_plain.(plain) do
      {:error, {:read, :enoent}} ->
        case open_compressed.(plain <> ".zst") do
          {:error, {:read, :enoent}} -> open_plain.(plain)
          other -> other
        end

      other ->
        other
    end
  end

  defp run({:ok, {:plain, io} = log}, fun) do
    fun.(log)
  after
    :file.close(io)
  end

  defp run({:ok, log}, fun), do: fun.(log)
  defp run({:error, _} = error, _fun), do: error

  defp open_plain(path) do
    case :file.open(path, [:read, :raw, :binary, {:read_ahead, 65_536}]) do
      {:ok, io} -> {:ok, {:plain, io}}
      {:error, reason} -> {:error, {:read, reason}}
    end
  end

  defp read_compressed(path) do
    with {:ok, data} <- read(path),
         {:ok, contents} <- decompress(data) do
      {:ok, {:binary, contents}}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, {:read, reason}}
    end
  end

  defp decompress(data) do
    if zstd?() do
      {:ok, context} = zstd().context(:decompress)

      try do
        output = stream(context, data)
        {:done, rest} = zstd().finish(context, "")
        {:ok, IO.iodata_to_binary([output, rest])}
      rescue
        error -> {:error, {:read, {:zstd, error}}}
      after
        zstd().close(context)
      end
    else
      {:error, {:unsupported, :zstd}}
    end
  end

  defp stream(context, data) do
    case zstd().stream(context, data) do
      {:continue, output} -> output
      {:continue, remainder, output} -> [output | stream(context, remainder)]
    end
  end

  @doc "Whether the log was compressed. Its last line then needs no newline."
  @spec compressed?(t()) :: boolean()
  def compressed?({:binary, _}), do: true
  def compressed?({:plain, _}), do: false

  @doc "Size in bytes, without compression."
  @spec size(t()) :: non_neg_integer()
  def size({:binary, bin}), do: byte_size(bin)

  def size({:plain, io}) do
    {:ok, size} = :file.position(io, :eof)
    size
  end

  @doc "Up to `len` bytes at `offset`."
  @spec pread(t(), non_neg_integer(), non_neg_integer()) :: binary()
  def pread(_log, _offset, 0), do: ""

  def pread({:binary, bin}, offset, len) do
    binary_part(bin, offset, min(len, max(byte_size(bin) - offset, 0)))
  end

  def pread({:plain, io}, offset, len) do
    case :file.pread(io, offset, len) do
      {:ok, data} -> data
      :eof -> ""
    end
  end

  @doc """
  Lines from `offset` on, each with its line end when it has one. The
  stream must be consumed before another read of a plain log.
  """
  @spec lines(t(), non_neg_integer(), Path.t()) :: Enumerable.t()
  def lines({:plain, io} = log, offset, path) do
    {:ok, _} = :file.position(io, offset)

    # :file.read_line/1 folds CRLF to LF. Use the same raw bytes as
    # History.lines/2 so a saved position still addresses the file on disk.
    Stream.unfold(%{source: log, buf: "", path: path}, fn state ->
      case take(state, :infinity) do
        {"", _, _} -> nil
        {line, _, next} -> {line, next}
      end
    end)
  end

  def lines({:binary, bin}, offset, _path) do
    Stream.unfold(offset, fn
      at when at >= byte_size(bin) ->
        nil

      at ->
        case :binary.match(bin, "\n", scope: {at, byte_size(bin) - at}) do
          {nl, 1} -> {binary_part(bin, at, nl + 1 - at), nl + 1}
          :nomatch -> {binary_part(bin, at, byte_size(bin) - at), byte_size(bin)}
        end
    end)
  end

  @doc "Whether the log at `path` is found only under its `.zst` name."
  @spec compressed_path?(Path.t()) :: {:ok, boolean()} | {:error, {:read, term()}}
  def compressed_path?(path),
    do: locate(path, &openable(&1, false), &openable(&1, true))

  defp openable(name, compressed?) do
    case :file.open(name, [:read, :raw, :binary]) do
      {:ok, io} ->
        :file.close(io)
        {:ok, compressed?}

      {:error, reason} ->
        {:error, {:read, reason}}
    end
  end

  # --- Reading line by line ---

  # The log is read from the start, in order: `{:plain, io}`, a `.zst`
  # file decompressed as it is read (`{:zstd, io, context}`, then
  # `{:zstd_done, context}` at its end), or `{:binary, rest}` in memory.

  @read_bytes 65_536
  @skip_bytes 8192

  @doc """
  A lazy stream of `CodexWrapper.History.Line` structs. See
  `CodexWrapper.History.lines/2`; `from` is `{:offset, n}` or
  `{:before_end, n}`, `max` a positive integer or `:infinity`.
  """
  @spec line_stream(
          Path.t(),
          {:offset | :before_end, non_neg_integer()},
          pos_integer() | :infinity
        ) ::
          Enumerable.t()
  def line_stream(path, from, max) do
    Stream.resource(fn -> start(path, from, max) end, &next_line/1, &close/1)
  end

  defp start(path, from, max) do
    case locate(path, &open_plain/1, &open_zstd/1) do
      {:ok, source} ->
        state = %{
          path: path,
          source: source,
          buf: "",
          offset: 0,
          inside?: false,
          max: max,
          compressed?: not match?({:plain, _}, source)
        }

        try do
          position(state, from)
        rescue
          error ->
            close(state)
            reraise error, __STACKTRACE__
        end

      {:error, {:unsupported, :zstd}} ->
        raise ArgumentError, "reading #{path} needs :zstd, which ships with OTP 28 and later"

      {:error, {:read, reason}} ->
        raise File.Error, reason: reason, action: "open", path: path
    end
  end

  # The byte before `offset` ends a line, unless the offset is inside one;
  # then reading starts at the next line.
  defp position(state, {:offset, offset}) do
    skip = max(offset - 1, 0)
    state = %{skip(state, skip) | inside?: offset > 0} |> leave_line()

    if state.offset < offset do
      raise File.Error, reason: :eof, action: "read from offset #{offset} in", path: state.path
    end

    state
  end

  defp position(%{source: {:plain, io}} = state, {:before_end, bytes}) do
    {:ok, size} = :file.position(io, :eof)
    position(state, {:offset, max(size - bytes, 0)})
  end

  # A compressed log has no size until it is read, so the part to read is
  # kept in memory on the way, with one byte more to tell whether the place
  # is inside a line.
  defp position(state, {:before_end, bytes}) do
    {kept, dropped, state} = keep_tail(state, bytes + 1, :queue.new(), 0, 0)
    close(state)

    leave_line(%{
      state
      | source: {:binary, kept},
        offset: dropped,
        inside?: byte_size(kept) > bytes
    })
  end

  # Pieces are dropped whole while the rest still holds `keep` bytes, then
  # the first one left is cut to size.
  defp keep_tail(state, keep, pieces, size, dropped) do
    case more(state) do
      {:eof, state} ->
        kept = pieces |> :queue.to_list() |> IO.iodata_to_binary()
        excess = max(size - keep, 0)
        {binary_part(kept, excess, size - excess), dropped + excess, state}

      {data, state} ->
        {pieces, size, dropped} =
          drop_pieces(:queue.in(data, pieces), size + byte_size(data), keep, dropped)

        keep_tail(state, keep, pieces, size, dropped)
    end
  end

  defp drop_pieces(pieces, size, keep, dropped) do
    {{:value, first}, rest} = :queue.out(pieces)

    if size - byte_size(first) >= keep do
      drop_pieces(rest, size - byte_size(first), keep, dropped + byte_size(first))
    else
      {pieces, size, dropped}
    end
  end

  defp skip(%{source: {:plain, io}} = state, bytes) do
    {:ok, _} = :file.position(io, bytes)
    %{state | offset: bytes}
  end

  defp skip(state, 0), do: state

  defp skip(state, bytes) do
    case more(state) do
      {:eof, state} ->
        state

      {data, state} when byte_size(data) <= bytes ->
        skip(%{state | offset: state.offset + byte_size(data)}, bytes - byte_size(data))

      {data, state} ->
        rest = binary_part(data, bytes, byte_size(data) - bytes)
        %{state | offset: state.offset + bytes, buf: rest}
    end
  end

  # Pass over the rest of a line that started before `offset`, a piece at
  # a time so that a long one is never held in memory.
  defp leave_line(%{inside?: false} = state), do: state

  defp leave_line(state) do
    case take(state, @skip_bytes) do
      {"", _ended?, state} ->
        state

      {bytes, ended?, state} ->
        leave_line(%{state | offset: state.offset + byte_size(bytes), inside?: not ended?})
    end
  end

  defp next_line(state) do
    state = leave_line(state)

    if state.inside? do
      {:halt, state}
    else
      {bytes, ended?, state} = take(state, state.max)
      cut? = not ended? and state.max != :infinity and byte_size(bytes) >= state.max
      # Nothing more is written to a compressed log, so its last line is
      # complete without a line end.
      complete? = state.compressed? and bytes != ""

      if ended? or cut? or complete? do
        line = %CodexWrapper.History.Line{offset: state.offset, bytes: bytes}
        {[line], %{state | offset: state.offset + byte_size(bytes), inside?: cut?}}
      else
        # A line codex has not finished writing is left for a later read.
        {:halt, state}
      end
    end
  end

  # Up to `limit` bytes, to the first line end. `{bytes, ended?, state}`.
  defp take(state, limit), do: take(state, limit, 0)

  defp take(%{buf: buf} = state, limit, scanned) do
    window = if limit == :infinity, do: byte_size(buf), else: min(byte_size(buf), limit)

    case :binary.match(buf, "\n", scope: {scanned, window - scanned}) do
      {at, 1} ->
        {bytes, rest} = :erlang.split_binary(buf, at + 1)
        {bytes, true, %{state | buf: rest}}

      :nomatch when window < byte_size(buf) or window == limit ->
        {bytes, rest} = :erlang.split_binary(buf, window)
        {bytes, false, %{state | buf: rest}}

      :nomatch ->
        case more(state) do
          {:eof, state} -> {buf, false, %{state | buf: ""}}
          {data, state} -> take(%{state | buf: buf <> data}, limit, window)
        end
    end
  end

  # The next piece of the log, after what is in `buf`.
  defp more(%{source: {:plain, io}} = state) do
    case :file.read(io, @read_bytes) do
      {:ok, data} -> {data, state}
      :eof -> {:eof, state}
      {:error, reason} -> raise File.Error, reason: reason, action: "read", path: state.path
    end
  end

  defp more(%{source: {:binary, ""}} = state), do: {:eof, state}
  defp more(%{source: {:binary, bin}} = state), do: {bin, %{state | source: {:binary, ""}}}
  defp more(%{source: {:zstd_done, _}} = state), do: {:eof, state}

  defp more(%{source: {:zstd, io, context}} = state) do
    case :file.read(io, @read_bytes) do
      {:ok, data} ->
        case IO.iodata_to_binary(inflate(context, data)) do
          "" -> more(state)
          output -> {output, state}
        end

      :eof ->
        {:done, output} = zstd().finish(context, "")
        :file.close(io)
        state = %{state | source: {:zstd_done, context}}

        case IO.iodata_to_binary(output) do
          "" -> {:eof, state}
          output -> {output, state}
        end

      {:error, reason} ->
        raise File.Error, reason: reason, action: "read", path: state.path
    end
  end

  defp inflate(context, data) do
    case zstd().stream(context, data) do
      {:continue, output} -> output
      {:continue, remainder, output} -> [output | inflate(context, remainder)]
    end
  end

  defp open_zstd(path) do
    case :file.open(path, [:read, :raw, :binary, {:read_ahead, @read_bytes}]) do
      {:ok, io} ->
        if zstd?() do
          {:ok, context} = zstd().context(:decompress)
          {:ok, {:zstd, io, context}}
        else
          :file.close(io)
          {:error, {:unsupported, :zstd}}
        end

      {:error, reason} ->
        {:error, {:read, reason}}
    end
  end

  defp close(%{source: {:plain, io}}), do: :file.close(io)

  defp close(%{source: {:zstd, io, context}}) do
    :file.close(io)
    zstd().close(context)
  end

  defp close(%{source: {:zstd_done, context}}), do: zstd().close(context)
  defp close(%{source: {:binary, _}}), do: :ok

  @doc false
  @spec zstd?() :: boolean()
  def zstd?, do: Code.ensure_loaded?(:zstd)

  # Resolved at run time: :zstd exists only on OTP 28 and later, and naming
  # it in a remote call makes the compiler and dialyzer report it as
  # undefined on OTP 27. Only called after zstd?/0 returned true.
  @doc false
  @spec zstd() :: module()
  def zstd, do: String.to_existing_atom("zstd")
end
