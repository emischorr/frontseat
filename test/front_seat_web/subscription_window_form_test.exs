defmodule FrontSeatWeb.SubscriptionWindowFormTest do
  use ExUnit.Case, async: true

  alias FrontSeatWeb.SubscriptionWindowForm

  describe "to_utc_time/2" do
    test "a blank local time clears the setting" do
      assert {:ok, nil} = SubscriptionWindowForm.to_utc_time("", "0")
    end

    test "offset zero keeps the local time as-is (UTC)" do
      assert {:ok, ~T[09:00:00]} = SubscriptionWindowForm.to_utc_time("09:00", "0")
    end

    test "a positive offset (zone ahead of UTC) subtracts minutes to reach UTC" do
      # 09:00 in a zone 120 minutes ahead of UTC (e.g. Europe/Berlin, CEST, UTC+2) is 07:00 UTC.
      assert {:ok, ~T[07:00:00]} = SubscriptionWindowForm.to_utc_time("09:00", "120")
    end

    test "a negative offset (zone behind UTC) adds minutes to reach UTC" do
      # 09:00 in a zone 240 minutes behind UTC (e.g. America/New_York, EDT, UTC-4) is 13:00 UTC.
      assert {:ok, ~T[13:00:00]} = SubscriptionWindowForm.to_utc_time("09:00", "-240")
    end

    test "wraps around midnight going backwards" do
      assert {:ok, ~T[23:30:00]} = SubscriptionWindowForm.to_utc_time("00:30", "60")
    end

    test "wraps around midnight going forwards" do
      assert {:ok, ~T[00:30:00]} = SubscriptionWindowForm.to_utc_time("23:30", "-60")
    end

    test "accepts an integer offset" do
      assert {:ok, ~T[07:00:00]} = SubscriptionWindowForm.to_utc_time("09:00", 120)
    end

    test "an unparsable local time is an error" do
      assert :error = SubscriptionWindowForm.to_utc_time("not-a-time", "0")
    end

    test "an unparsable offset is an error" do
      assert :error = SubscriptionWindowForm.to_utc_time("09:00", "not-a-number")
    end
  end
end
