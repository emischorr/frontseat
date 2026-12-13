defmodule FrontSeat.Evidence.WebmDurationTest do
  use ExUnit.Case, async: true

  import Bitwise, only: [|||: 2]

  alias FrontSeat.Evidence.WebmDuration

  # Minimal hand-built EBML elements — real encoders write far more
  # (SeekHead, Tracks, Cues, Cluster...), but this module only needs
  # to walk past whatever it doesn't care about to reach \\Segment\\Info.
  defp ebml_header, do: element(<<0x1A, 0x45, 0xDF, 0xA3>>, <<1, 2, 3, 4>>)

  defp timecode_scale_element(scale) do
    element(<<0x2A, 0xD7, 0xB1>>, <<scale::24>>)
  end

  defp duration_element(seconds_in_scale_units) do
    element(<<0x44, 0x89>>, <<seconds_in_scale_units::float-64>>)
  end

  defp info_element(children),
    do: element(<<0x15, 0x49, 0xA9, 0x66>>, IO.iodata_to_binary(children))

  defp segment_known(children),
    do: element(<<0x18, 0x53, 0x80, 0x67>>, IO.iodata_to_binary(children))

  # 1-byte size vint, all value bits set — the spec's "unknown size" sentinel.
  defp segment_unknown(children) do
    <<0x18, 0x53, 0x80, 0x67, 0xFF>> <> IO.iodata_to_binary(children)
  end

  # A throwaway, known-size sibling (real SeekHead id) to prove the
  # walker skips past elements it doesn't care about.
  defp seek_head, do: element(<<0x11, 0x4D, 0x9B, 0x74>>, <<0, 0, 0>>)

  defp element(id, body) do
    id <> size_vint(byte_size(body)) <> body
  end

  defp size_vint(value) when value < 0x80, do: <<0x80 ||| value>>

  test "reads duration out of a minimal webm with a known-size Segment" do
    info = info_element([timecode_scale_element(1_000_000), duration_element(5000.0)])
    data = ebml_header() <> segment_known([info])

    assert {:ok, 5.0} = WebmDuration.seconds(data)
  end

  test "reads duration when Segment's size is unknown (streamed encoders)" do
    info = info_element([timecode_scale_element(1_000_000), duration_element(5000.0)])
    data = ebml_header() <> segment_unknown([info])

    assert {:ok, 5.0} = WebmDuration.seconds(data)
  end

  test "skips a sibling element before finding Info" do
    info = info_element([timecode_scale_element(1_000_000), duration_element(5000.0)])
    data = ebml_header() <> segment_known([seek_head(), info])

    assert {:ok, 5.0} = WebmDuration.seconds(data)
  end

  test "falls back to the default TimecodeScale (1ms) when absent" do
    info = info_element([duration_element(1000.0)])
    data = ebml_header() <> segment_known([info])

    assert {:ok, 1.0} = WebmDuration.seconds(data)
  end

  test "errors when Info has no Duration" do
    info = info_element([timecode_scale_element(1_000_000)])
    data = ebml_header() <> segment_known([info])

    assert {:error, :duration_unknown} = WebmDuration.seconds(data)
  end

  test "errors on data that isn't EBML-shaped" do
    assert {:error, :duration_unknown} = WebmDuration.seconds("not a webm file")
  end

  test "errors on an empty binary" do
    assert {:error, :duration_unknown} = WebmDuration.seconds(<<>>)
  end
end
