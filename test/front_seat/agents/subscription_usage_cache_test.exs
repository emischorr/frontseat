defmodule FrontSeat.Agents.SubscriptionUsageCacheTest do
  use FrontSeat.DataCase, async: true

  import FrontSeat.AccountsFixtures
  import FrontSeat.AgentsFixtures

  alias FrontSeat.Accounts
  alias FrontSeat.Agents.SubscriptionUsageCache

  defp stub_response(fun), do: Req.Test.stub(FrontSeat.SubscriptionUsageStub, fun)

  defp start_cache! do
    cache = start_supervised!({SubscriptionUsageCache, name: :"cache_#{System.unique_integer()}"})
    Ecto.Adapters.SQL.Sandbox.allow(FrontSeat.Repo, self(), cache)
    cache
  end

  defp put_rate_limit_headers(conn) do
    conn
    |> Plug.Conn.put_resp_header("anthropic-ratelimit-unified-5h-utilization", "0.1")
    |> Plug.Conn.put_resp_header("anthropic-ratelimit-unified-5h-reset", "1738425600")
    |> Plug.Conn.put_resp_header("anthropic-ratelimit-unified-7d-utilization", "0.4")
    |> Plug.Conn.put_resp_header("anthropic-ratelimit-unified-7d-reset", "1738857600")
  end

  test "reports nil when no subscription provider is configured" do
    cache = start_cache!()

    SubscriptionUsageCache.refresh_now(cache)

    assert SubscriptionUsageCache.current(cache) == nil
  end

  test "reports a snapshot for a configured provider after refreshing" do
    provider_fixture(%{
      name: "Alice's Max plan",
      kind: :anthropic_subscription,
      config: %{"oauth_token" => "oat-abc"}
    })

    stub_response(fn conn ->
      conn |> put_rate_limit_headers() |> Req.Test.json(%{"content" => []})
    end)

    cache = start_cache!()
    SubscriptionUsageCache.refresh_now(cache)

    assert %{provider_name: "Alice's Max plan"} = usage = SubscriptionUsageCache.current(cache)
    assert usage.five_hour.utilization == 0.1
    assert usage.seven_day.utilization == 0.4
  end

  test "keeps no entry when the fetch fails, without crashing" do
    provider_fixture(%{
      kind: :anthropic_subscription,
      config: %{"oauth_token" => "oat-abc"}
    })

    stub_response(fn conn -> Req.Test.json(conn, %{"content" => []}) end)

    cache = start_cache!()
    SubscriptionUsageCache.refresh_now(cache)

    assert SubscriptionUsageCache.current(cache) == nil
  end

  test "never polls non-subscription providers" do
    provider_fixture(%{kind: :anthropic_api, config: %{"api_key" => "sk-x"}})

    stub_response(fn _conn -> flunk("should not have made a request") end)

    cache = start_cache!()
    SubscriptionUsageCache.refresh_now(cache)

    assert SubscriptionUsageCache.current(cache) == nil
  end

  describe "probe suppression" do
    test "nothing is probed before the configured daily start time" do
      organization_fixture()
      set_start_window(~T[23:59:59])

      provider_fixture(%{kind: :anthropic_subscription, config: %{"oauth_token" => "oat-abc"}})
      stub_response(fn _conn -> flunk("should not have made a request") end)

      cache = start_cache!()
      SubscriptionUsageCache.refresh_now(cache)

      assert SubscriptionUsageCache.current(cache) == nil
    end

    test "probing resumes once past the configured daily start time" do
      organization_fixture()
      set_start_window(~T[00:00:00])

      provider_fixture(%{
        name: "Alice's Max plan",
        kind: :anthropic_subscription,
        config: %{"oauth_token" => "oat-abc"}
      })

      stub_response(fn conn ->
        conn |> put_rate_limit_headers() |> Req.Test.json(%{"content" => []})
      end)

      cache = start_cache!()
      SubscriptionUsageCache.refresh_now(cache)

      assert %{provider_name: "Alice's Max plan"} = SubscriptionUsageCache.current(cache)
    end

    test "no start window configured never suppresses probing" do
      organization_fixture()

      provider_fixture(%{
        name: "Alice's Max plan",
        kind: :anthropic_subscription,
        config: %{"oauth_token" => "oat-abc"}
      })

      stub_response(fn conn ->
        conn |> put_rate_limit_headers() |> Req.Test.json(%{"content" => []})
      end)

      cache = start_cache!()
      SubscriptionUsageCache.refresh_now(cache)

      assert %{provider_name: "Alice's Max plan"} = SubscriptionUsageCache.current(cache)
    end
  end

  describe "probe_allowed?/2" do
    test "always allowed when no start window is configured" do
      assert SubscriptionUsageCache.probe_allowed?(~T[00:00:00], nil)
      assert SubscriptionUsageCache.probe_allowed?(~T[23:59:59], nil)
    end

    test "allowed once now reaches the start window" do
      assert SubscriptionUsageCache.probe_allowed?(~T[09:00:00], ~T[09:00:00])
      assert SubscriptionUsageCache.probe_allowed?(~T[09:00:01], ~T[09:00:00])
    end

    test "not allowed before the start window" do
      refute SubscriptionUsageCache.probe_allowed?(~T[08:59:59], ~T[09:00:00])
    end
  end

  defp set_start_window(%Time{} = time) do
    org = Accounts.get_organization!()
    settings = Map.put(org.settings, "subscription_start_window_at", Time.to_iso8601(time))
    {:ok, _} = Accounts.update_organization(%{settings: settings})
  end
end
