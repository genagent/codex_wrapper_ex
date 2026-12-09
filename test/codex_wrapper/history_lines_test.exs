defmodule CodexWrapper.HistoryLinesTest do
  # Ported from the Rust crate's history.rs `Lines` tests.
  use ExUnit.Case, async: true

  alias CodexWrapper.History
  alias CodexWrapper.History.{Entry, Line, Position}

  doctest Line

  @moduletag :tmp_dir

  @modern [
    ~s({"timestamp":"2026-08-06T10:11:24Z","type":"session_meta","payload":{"session_id":"019fd80e-eb27-70e3-ad2e-ed939930901a","id":"019fd80e-eb27-70e3-ad2e-ed939930901a","timestamp":"2026-08-06T10:11:24Z","cwd":"/repo","originator":"codex_cli_rs","cli_version":"0.145.0","source":"cli","git":{"commit_hash":"abc123","branch":"main","repository_url":"git@example.com:o/r.git"}}}),
    ~s({"timestamp":"2026-08-06T10:11:25Z","type":"turn_context","payload":{"model":"gpt-5.6-sol","cwd":"/repo"}}),
    ~s({"timestamp":"2026-08-06T10:11:30Z","type":"event_msg","payload":{"type":"agent_message","message":"hello"}}),
    ~s({"timestamp":"2026-08-06T10:11:31Z","type":"response_item","payload":{"type":"message","role":"assistant"}})
  ]

  setup %{tmp_dir: dir}, do: %{path: Path.join(dir, "log.jsonl")}

  defp write(path, lines), do: File.write!(path, Enum.map(lines, &[&1, "\n"]))

  defp lines(path, opts \\ []), do: path |> History.lines(opts) |> Enum.to_list()

  # Each line of `contents` with its offset, as written.
  defp split(contents) do
    {lines, _} =
      contents
      |> String.split(~r/(?<=\n)/)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map_reduce(0, fn bytes, offset ->
        {%Line{offset: offset, bytes: bytes}, offset + byte_size(bytes)}
      end)

    lines
  end

  # Every offset, from the start and from the end.
  defp check_every_place(path, all, size) do
    for offset <- 0..size do
      expected = Enum.filter(all, &(&1.offset >= offset))
      assert lines(path, from: offset) == expected, "from #{offset}"
      assert lines(path, from: {:before_end, size - offset}) == expected, "before end #{offset}"
    end

    assert lines(path, from: {:before_end, size + 1}) == all

    error = assert_raise File.Error, fn -> lines(path, from: size + 1) end
    assert error.reason == :eof
  end

  defp check_cut(path, size) do
    assert path |> lines(max_line_bytes: 5) |> Enum.map(&{&1.offset, &1.bytes}) ==
             [{0, "ab\n"}, {3, "xxxxx"}, {size - 6, "cdefg"}]

    # From inside the long line, the next one is found.
    cut = path |> History.lines(max_line_bytes: 5) |> Enum.at(1)
    assert Line.next_offset(cut) == 8
    assert [%Line{offset: offset} | _] = lines(path, from: 8)
    assert offset == size - 6
  end

  describe "lines/2" do
    test "gives lines as written from any place", %{path: path} do
      write(path, [Enum.at(@modern, 0), "not json\r", "", Enum.at(@modern, 1)])
      contents = File.read!(path)
      all = split(contents)
      assert length(all) == 4

      assert History.compressed?(path) == {:ok, false}
      check_every_place(path, all, byte_size(contents))
    end

    test "an incomplete line is given once its end is written", %{path: path} do
      write(path, Enum.take(@modern, 1))
      start = File.stat!(path).size
      {first, rest} = String.split_at(Enum.at(@modern, 1), 20)
      File.write!(path, first, [:append])

      assert [%Line{offset: 0} = meta] = lines(path)
      assert Line.next_offset(meta) == start
      assert lines(path, from: start) == []
      assert lines(path, from: {:before_end, 5}) == []

      File.write!(path, [rest, "\n", Enum.at(@modern, 2), "\n"], [:append])

      assert [line, next] = lines(path, from: start)
      assert line == %Line{offset: start, bytes: Enum.at(@modern, 1) <> "\n"}
      # From inside it, the line after it.
      assert lines(path, from: start + 20) == [next]
    end

    test "a long line is cut and passed over", %{path: path} do
      write(path, ["ab", String.duplicate("x", 100_000), "cdefg"])
      check_cut(path, File.stat!(path).size)
    end

    test "a line exactly the limit is not cut", %{path: path} do
      write(path, ["abcd", "abcde"])

      assert path |> lines(max_line_bytes: 5) |> Enum.map(& &1.bytes) ==
               ["abcd\n", "abcde"]
    end

    test "an invalid byte does not lose the entry", %{path: path} do
      prompt = ~s({"type":"event_msg","payload":{"type":"user_message","message":"a?b"}})
      contents = Enum.join([hd(@modern), prompt, prompt], "\n") <> "\n"
      contents = String.replace(contents, "a?b", <<"a", 0xFF, "b">>)
      File.write!(path, contents)

      read = lines(path)

      texts =
        for line <- read,
            {:ok, entry} = Line.entry(line),
            {:prompt, %{text: text}} <- [Entry.record(entry)],
            do: text

      assert texts == ["a�b", "a�b"]

      # Offsets count the bytes in the file.
      assert {:ok, {:appended, records, position}} = History.read_chunk(path, %Position{})
      assert Enum.map(records, & &1.offset) == Enum.map(read, & &1.offset)
      assert Position.offset(position) == byte_size(contents)
    end

    test "a line that is not JSON does not parse", %{path: path} do
      write(path, ["not json", ""])
      assert [not_json, blank] = lines(path)
      assert Line.entry(not_json) == :error
      assert Line.entry(blank) == :error
    end

    test "is lazy and raises when the log cannot be read", %{path: path} do
      stream = History.lines(path)
      assert_raise File.Error, ~r/no such file/, fn -> Enum.to_list(stream) end

      write(path, @modern)
      assert length(Enum.to_list(stream)) == 4
      assert [_] = Enum.take(stream, 1)
    end

    test "rejects invalid options", %{path: path} do
      for opts <- [
            [from: -1],
            [from: :end],
            [from: {:before_end, -1}],
            [max_line_bytes: 0],
            [max_line_bytes: "5"]
          ] do
        assert_raise ArgumentError, fn -> History.lines(path, opts) end
      end
    end
  end

  describe "compressed?/1" do
    test "tells which of the two files exists", %{path: path} do
      assert History.compressed?(path) == {:error, {:read, :enoent}}

      File.write!(path <> ".zst", "contents are not read")
      assert History.compressed?(path) == {:ok, true}
      assert History.compressed?(path <> ".zst") == {:ok, true}

      File.write!(path, "")
      assert History.compressed?(path <> ".zst") == {:ok, false}
    end
  end

  if Code.ensure_loaded?(:zstd) do
    # :zstd exists on OTP 28 and later; resolved at run time for OTP 27 builds.
    defp zstd, do: String.to_existing_atom("zstd")

    defp compress(path) do
      File.write!(path <> ".zst", zstd().compress(File.read!(path)))
      File.rm!(path)
    end

    describe "lines/2 on a compressed log" do
      test "gives the same lines at the same places", %{path: path} do
        write(path, [Enum.at(@modern, 0), "not json\r", "", Enum.at(@modern, 1)])
        contents = File.read!(path)
        compress(path)

        assert History.compressed?(path) == {:ok, true}
        check_every_place(path, split(contents), byte_size(contents))
        assert lines(path <> ".zst") == split(contents)
      end

      test "can have several frames", %{path: path} do
        write(path, @modern)
        contents = File.read!(path)
        {:ok, {:appended, entries, _}} = History.read_from(path)
        {first, second} = String.split_at(contents, div(byte_size(contents), 2))
        # The third frame holds data for other programs, with its size first.
        skipped = <<0x50, 0x2A, 0x4D, 0x18, 3::little-32, "abc">>

        File.write!(path <> ".zst", [
          zstd().compress(first),
          zstd().compress(""),
          skipped,
          zstd().compress(second)
        ])

        File.rm!(path)

        assert lines(path) == split(contents)
        assert {:ok, {:appended, ^entries, _}} = History.read_from(path)
        assert lines(path, from: {:before_end, 10}) == []
      end

      test "a long line is cut and passed over", %{path: path} do
        write(path, ["ab", String.duplicate("x", 100_000), "cdefg"])
        size = File.stat!(path).size
        compress(path)
        check_cut(path, size)
      end

      test "the last line needs no end", %{path: path} do
        File.write!(path, Enum.join(@modern, "\n"))
        assert length(lines(path)) == 3

        compress(path)
        assert %Line{bytes: last} = List.last(lines(path))
        assert last == List.last(@modern)
      end

      test "a corrupt log raises the :zstd error", %{path: path} do
        File.write!(path <> ".zst", "not really zstd")
        assert catch_error(lines(path))
      end
    end
  else
    test "a compressed log needs :zstd", %{path: path} do
      File.write!(path <> ".zst", "not really zstd")
      assert History.compressed?(path) == {:ok, true}
      assert_raise ArgumentError, ~r/needs :zstd/, fn -> lines(path) end
    end
  end
end
