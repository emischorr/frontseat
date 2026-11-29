defmodule FrontSeatWeb.SubscriptionWindowForm do
  @moduledoc """
  Converts the "Start first 5h window at" field's local wall-clock time and
  browser-reported UTC offset into a UTC `Time`. Mirrors `ScheduleForm`'s
  trust boundary: there's no server-side timezone database in this project,
  so the browser resolves the offset (via `Intl`) and this module does the
  arithmetic.

  A blank local time clears the setting.
  """

  @doc """
  `local_time` is an `"HH:MM"` string (an `<input type="time">` value),
  `offset_minutes` the zone's offset from UTC in minutes. Wraps around
  midnight. `:error` on anything unparsable.
  """
  @spec to_utc_time(String.t(), String.t() | integer()) :: {:ok, Time.t() | nil} | :error
  def to_utc_time("", _offset_minutes), do: {:ok, nil}

  def to_utc_time(local_time, offset_minutes) do
    with {:ok, %Time{} = local} <- Time.from_iso8601(local_time <> ":00"),
         {:ok, offset} <- parse_offset(offset_minutes) do
      total_minutes = Integer.mod(local.hour * 60 + local.minute - offset, 1440)
      {:ok, Time.new!(div(total_minutes, 60), rem(total_minutes, 60), 0)}
    else
      _ -> :error
    end
  end

  defp parse_offset(offset) when is_integer(offset), do: {:ok, offset}

  defp parse_offset(offset) when is_binary(offset) do
    case Integer.parse(offset) do
      {value, ""} -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_offset(_offset), do: :error
end
