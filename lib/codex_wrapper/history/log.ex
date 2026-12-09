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
  def with_log(path, fun) do
    plain = String.replace_suffix(path, ".zst", "")

    case open_plain(plain) do
      {:error, {:read, :enoent}} ->
        case read_compressed(plain <> ".zst") do
          {:error, {:read, :enoent}} -> run(open_plain(plain), fun)
          other -> run(other, fun)
        end

      other ->
        run(other, fun)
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
  @spec lines(t(), non_neg_integer()) :: Enumerable.t()
  def lines({:plain, io}, offset) do
    {:ok, _} = :file.position(io, offset)

    Stream.unfold(:go, fn :go ->
      case :file.read_line(io) do
        {:ok, line} -> {line, :go}
        _ -> nil
      end
    end)
  end

  def lines({:binary, bin}, offset) do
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
