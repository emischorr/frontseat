defmodule FrontSeat.Evidence.WebmDuration do
  @moduledoc """
  Minimal, read-only EBML duration extraction for WebM evidence
  (ADR-0020) — enough to enforce the ~60s cap without a new system
  dependency (`ffprobe`) or a full Matroska parser. Walks the
  `Segment`'s direct children in declaration order, skipping each by
  its own declared size, until the `Info` element is found, then
  reads `Duration`/`TimecodeScale` out of it.

  `Segment` itself is very commonly written with an *unknown* size by
  streaming encoders (browser `MediaRecorder` output included, which
  is what iteration 2's capture tooling will produce) — this module
  handles that by treating "everything after the header" as the
  search space, since a WebM file holds exactly one top-level
  `Segment`. `Info`'s own size is expected to be known (every real
  encoder writes it that way, since it holds only a handful of small
  fields); deliberately conservative otherwise — any element this
  can't safely skip past, or any input not EBML-shaped the way a WebM
  must be, answers `{:error, :duration_unknown}` rather than guessing.
  """

  import Bitwise, only: [<<<: 2]

  @ebml_id <<0x1A, 0x45, 0xDF, 0xA3>>
  @segment_id <<0x18, 0x53, 0x80, 0x67>>
  @info_id <<0x15, 0x49, 0xA9, 0x66>>
  @timecode_scale_id <<0x2A, 0xD7, 0xB1>>
  @duration_id <<0x44, 0x89>>
  @default_timecode_scale 1_000_000

  @doc "The video's duration in seconds, read from its Segment\\Info element."
  @spec seconds(binary()) :: {:ok, float()} | {:error, :duration_unknown}
  def seconds(data) when is_binary(data) do
    with {:ok, after_header} <- consume_ebml_header(data),
         {:ok, segment_body} <- enter_segment(after_header),
         {:ok, info_body} <- find_sibling(segment_body, @info_id) do
      read_duration(info_body)
    end
  end

  ## EBML element plumbing

  defp consume_ebml_header(data) do
    case read_element(data) do
      {:ok, @ebml_id, {:known, _body}, rest} -> {:ok, rest}
      _ -> {:error, :duration_unknown}
    end
  end

  defp enter_segment(data) do
    case read_element(data) do
      {:ok, @segment_id, {:known, body}, _rest} -> {:ok, body}
      {:ok, @segment_id, :unknown, rest} -> {:ok, rest}
      _ -> {:error, :duration_unknown}
    end
  end

  defp find_sibling(binary, target_id) do
    case read_element(binary) do
      {:ok, ^target_id, {:known, body}, _rest} -> {:ok, body}
      {:ok, ^target_id, :unknown, _rest} -> {:error, :duration_unknown}
      {:ok, _other_id, {:known, _body}, rest} -> find_sibling(rest, target_id)
      {:ok, _other_id, :unknown, _rest} -> {:error, :duration_unknown}
      :error -> {:error, :duration_unknown}
    end
  end

  defp read_duration(info_body) do
    case scan_info(info_body, @default_timecode_scale, nil) do
      {_timecode_scale, nil} -> {:error, :duration_unknown}
      {timecode_scale, duration} -> {:ok, duration * timecode_scale / 1_000_000_000}
    end
  end

  defp scan_info(<<>>, timecode_scale, duration), do: {timecode_scale, duration}

  defp scan_info(binary, timecode_scale, duration) do
    case read_element(binary) do
      {:ok, @timecode_scale_id, {:known, body}, rest} ->
        scan_info(rest, :binary.decode_unsigned(body, :big), duration)

      {:ok, @duration_id, {:known, body}, rest} ->
        scan_info(rest, timecode_scale, decode_float(body))

      {:ok, _other, {:known, _body}, rest} ->
        scan_info(rest, timecode_scale, duration)

      _ ->
        {timecode_scale, duration}
    end
  end

  defp decode_float(<<value::float-32>>), do: value
  defp decode_float(<<value::float-64>>), do: value
  defp decode_float(_other), do: nil

  # One element header (id + size) plus its body when the size is
  # known, or a marker plus the remaining buffer when it is not.
  defp read_element(binary) do
    with {:ok, id, after_id} <- read_id(binary),
         {:ok, size, unknown?, after_size} <- read_size(after_id) do
      cond do
        unknown? -> {:ok, id, :unknown, after_size}
        byte_size(after_size) >= size -> body_and_rest(id, size, after_size)
        true -> :error
      end
    else
      _ -> :error
    end
  end

  defp body_and_rest(id, size, binary) do
    <<body::binary-size(^size), rest::binary>> = binary
    {:ok, id, {:known, body}, rest}
  end

  # IDs keep their length-marker bits as part of the canonical value
  # (unlike sizes, below) — only the byte length needs determining
  # here, so the match is against the known 4/3/2-byte ids above.
  defp read_id(<<byte, _rest::binary>> = binary) do
    case id_length(byte) do
      nil ->
        :error

      length when byte_size(binary) >= length ->
        <<id::binary-size(^length), rest::binary>> = binary
        {:ok, id, rest}

      _too_short ->
        :error
    end
  end

  defp read_id(<<>>), do: :error

  defp id_length(byte) do
    cond do
      byte >= 0x80 -> 1
      byte >= 0x40 -> 2
      byte >= 0x20 -> 3
      byte >= 0x10 -> 4
      true -> nil
    end
  end

  # Sizes strip the length-marker bits from the value; all-ones for
  # the value's own bit width is the spec's "size unknown" sentinel.
  defp read_size(<<0b1::1, value::7, rest::binary>>), do: {:ok, value, all_ones?(value, 7), rest}

  defp read_size(<<0b01::2, value::14, rest::binary>>),
    do: {:ok, value, all_ones?(value, 14), rest}

  defp read_size(<<0b001::3, value::21, rest::binary>>),
    do: {:ok, value, all_ones?(value, 21), rest}

  defp read_size(<<0b0001::4, value::28, rest::binary>>),
    do: {:ok, value, all_ones?(value, 28), rest}

  defp read_size(<<0b00001::5, value::35, rest::binary>>),
    do: {:ok, value, all_ones?(value, 35), rest}

  defp read_size(<<0b000001::6, value::42, rest::binary>>),
    do: {:ok, value, all_ones?(value, 42), rest}

  defp read_size(<<0b0000001::7, value::49, rest::binary>>),
    do: {:ok, value, all_ones?(value, 49), rest}

  defp read_size(<<0b00000001::8, value::56, rest::binary>>),
    do: {:ok, value, all_ones?(value, 56), rest}

  defp read_size(_other), do: :error

  defp all_ones?(value, bits), do: value == (1 <<< bits) - 1
end
