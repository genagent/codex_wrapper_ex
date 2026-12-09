defmodule CodexWrapper.History.Position do
  @moduledoc """
  A place in a rollout to continue reading from.

  Besides the byte offset it holds a fingerprint (64-bit FNV-1a) of up to
  4 KiB at the start of the log and up to 4 KiB before the offset, which
  is how `CodexWrapper.History.read_from/2` notices a log that was
  replaced. `%Position{}` is the start of the log.

  Offsets are counted without compression, so a position stays valid when
  codex compresses the rollout. It encodes to JSON, so a tool can save it
  and continue after a restart; `from_map/1` restores it. Treat the fields
  as opaque. Same scheme and saved form as the Rust crate's `Position`.
  """

  import Bitwise

  alias CodexWrapper.History.Log

  @derive Jason.Encoder
  defstruct offset: 0, fingerprint: 0

  @type t :: %__MODULE__{offset: non_neg_integer(), fingerprint: non_neg_integer()}

  @type error :: {:read, term()} | {:unsupported, :zstd}

  @window 4096
  @fnv_offset 0xCBF29CE484222325
  @fnv_prime 0x100000001B3
  @mask 0xFFFFFFFFFFFFFFFF

  @doc """
  The position at a byte offset, such as a record offset from
  `CodexWrapper.History.read_chunk/3`. From an offset inside an entry,
  reading starts at the next one.

  This takes the log as it is now, so only a later change is noticed. An
  offset past the end is not an error here; the next read reports it as
  `:truncated`, or `:replaced` once the log has grown past it. A
  compressed log is decompressed to find the position.
  """
  @spec at_offset(Path.t(), non_neg_integer()) :: {:ok, t()} | {:error, error()}
  def at_offset(path, offset) when is_integer(offset) and offset >= 0 do
    Log.with_log(path, fn log -> {:ok, at(log, offset)} end)
  end

  @doc """
  The position `bytes` before the end of the log, or the start of a
  shorter one. From a place inside an entry, reading starts at the next
  one, so a last entry longer than `bytes` is not read.
  """
  @spec before_end(Path.t(), non_neg_integer()) :: {:ok, t()} | {:error, error()}
  def before_end(path, bytes) when is_integer(bytes) and bytes >= 0 do
    Log.with_log(path, fn log -> {:ok, at(log, max(Log.size(log) - bytes, 0))} end)
  end

  @doc "The byte offset reading continues from, counted without compression."
  @spec offset(t()) :: non_neg_integer()
  def offset(%__MODULE__{offset: offset}), do: offset

  @doc "Restore a position from its decoded JSON form."
  @spec from_map(map()) :: {:ok, t()} | :error
  def from_map(%{"offset" => o, "fingerprint" => f})
      when is_integer(o) and o >= 0 and is_integer(f) and f >= 0,
      do: {:ok, %__MODULE__{offset: o, fingerprint: f}}

  def from_map(%{offset: o, fingerprint: f}),
    do: from_map(%{"offset" => o, "fingerprint" => f})

  def from_map(_), do: :error

  @doc false
  @spec at(Log.t(), non_neg_integer()) :: t()
  def at(log, offset), do: %__MODULE__{offset: offset, fingerprint: fingerprint(log, offset)}

  @doc false
  # Positions are saved, so this has to give the same value in every
  # release.
  @spec fingerprint(Log.t(), non_neg_integer()) :: non_neg_integer()
  def fingerprint(_log, 0), do: 0

  def fingerprint(log, offset) do
    window = min(offset, @window)
    bytes = [Log.pread(log, 0, window), Log.pread(log, offset - window, window)]
    fnv1a(IO.iodata_to_binary(bytes), @fnv_offset)
  end

  defp fnv1a(<<byte, rest::binary>>, hash),
    do: fnv1a(rest, bxor(hash, byte) * @fnv_prime &&& @mask)

  defp fnv1a(<<>>, hash), do: hash
end
