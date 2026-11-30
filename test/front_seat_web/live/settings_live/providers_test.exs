defmodule FrontSeatWeb.SettingsLive.ProvidersTest do
  use FrontSeatWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import FrontSeat.AgentsFixtures

  alias FrontSeat.Accounts
  alias FrontSeat.Agents

  @moduletag role: :admin

  setup :register_and_log_in_user

  describe "list" do
    # The credential decrypts on load, so the page must reduce it to a
    # "set / not set" flag before it can reach the rendered output.
    test "never renders a stored credential", %{conn: conn} do
      provider_fixture(%{config: %{"credential" => "sk-super-secret"}})

      {:ok, view, _html} = live(conn, ~p"/settings/providers")

      refute render(view) =~ "sk-super-secret"
      assert render(view) =~ "••••••••"
    end

    test "an ollama endpoint is shown in the clear", %{conn: conn} do
      provider_fixture(%{kind: :ollama, config: %{"endpoint" => "http://localhost:11434"}})

      {:ok, view, _html} = live(conn, ~p"/settings/providers")

      assert render(view) =~ "http://localhost:11434"
    end
  end

  describe "create" do
    test "stores the credential", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form",
        provider: %{name: "Anthropic", kind: "anthropic_api", credential: "sk-new"}
      )
      |> render_submit()

      assert_patch(view, ~p"/settings/providers")
      assert Agents.get_provider_by_name("Anthropic").config == %{"credential" => "sk-new"}
    end

    test "a litellm provider shows and stores both fields", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form", provider: %{kind: "litellm"})
      |> render_change()

      assert has_element?(view, "#provider_endpoint")
      assert has_element?(view, "#provider_credential")

      view
      |> form("#provider-form",
        provider: %{
          name: "LiteLLM",
          kind: "litellm",
          endpoint: "https://litellm.example.com",
          credential: "sk-lite"
        }
      )
      |> render_submit()

      assert_patch(view, ~p"/settings/providers")

      assert Agents.get_provider_by_name("LiteLLM").config == %{
               "endpoint" => "https://litellm.example.com",
               "credential" => "sk-lite"
             }
    end

    # Browsers ignore `autocomplete="off"` on password fields and fill them from
    # saved credentials, using the preceding text input as the username. Only
    # `new-password` suppresses that. The symptom is client-side, so this pins
    # the rendered attributes rather than reproducing the autofill itself.
    test "the new form opens blank and opts out of autofill", %{conn: conn} do
      provider_fixture(%{name: "Anthropic", config: %{"credential" => "sk-super-secret"}})

      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      assert has_element?(view, "#provider_name[value='']")
      assert has_element?(view, "#provider_name[autocomplete=off]")
      assert has_element?(view, "#provider_credential[value='']")
      assert has_element?(view, "#provider_credential[autocomplete='new-password']")
    end

    test "a blank credential keeps the form open", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form",
        provider: %{name: "Anthropic", kind: "anthropic_api", credential: ""}
      )
      |> render_submit()

      assert has_element?(view, "#provider-form")
      assert render(view) =~ "can&#39;t be blank"
    end
  end

  describe "edit" do
    test "a blank credential keeps the stored one", %{conn: conn} do
      provider = provider_fixture(%{config: %{"credential" => "sk-super-secret"}})

      {:ok, view, _html} = live(conn, ~p"/settings/providers/#{provider.id}/edit")

      view
      |> form("#provider-form",
        provider: %{name: "Renamed", kind: "anthropic_api", credential: ""}
      )
      |> render_submit()

      assert_patch(view, ~p"/settings/providers")

      reloaded = Agents.get_provider!(provider.id)
      assert reloaded.name == "Renamed"
      assert reloaded.config == %{"credential" => "sk-super-secret"}
    end
  end

  describe "subscription start window" do
    test "is shown only for the anthropic_subscription kind", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      refute has_element?(view, "#provider-subscription-window")

      view
      |> form("#provider-form", provider: %{kind: "anthropic_subscription"})
      |> render_change()

      assert has_element?(view, "#provider-subscription-window")

      view
      |> form("#provider-form", provider: %{kind: "ollama"})
      |> render_change()

      refute has_element?(view, "#provider-subscription-window")
    end

    test "saving a subscription provider persists the shared org-wide time", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form", provider: %{kind: "anthropic_subscription"})
      |> render_change()

      view
      |> form("#provider-form",
        provider: %{
          name: "Alice's Max plan",
          kind: "anthropic_subscription",
          credential: "oat-abc",
          subscription_window_local_time: "09:00"
        }
      )
      |> render_submit(%{"provider" => %{"subscription_window_utc_offset_minutes" => "0"}})

      assert_patch(view, ~p"/settings/providers")
      assert Accounts.get_subscription_start_window() == ~T[09:00:00]
    end

    test "editing one subscription provider updates the value seen on another", %{conn: conn} do
      alice =
        provider_fixture(%{
          name: "Alice's Max plan",
          kind: :anthropic_subscription,
          config: %{"credential" => "oat-alice"}
        })

      bob =
        provider_fixture(%{
          name: "Bob's Max plan",
          kind: :anthropic_subscription,
          config: %{"credential" => "oat-bob"}
        })

      {:ok, alice_view, _html} = live(conn, ~p"/settings/providers/#{alice.id}/edit")

      alice_view
      |> form("#provider-form",
        provider: %{kind: "anthropic_subscription", subscription_window_local_time: "09:00"}
      )
      |> render_submit(%{"provider" => %{"subscription_window_utc_offset_minutes" => "0"}})

      {:ok, bob_view, _html} = live(conn, ~p"/settings/providers/#{bob.id}/edit")

      assert bob_view
             |> element("#provider-subscription-window")
             |> render()
             |> String.contains?(~s(data-utc-time="09:00"))
    end

    test "defaults to midnight UTC when no org-wide value has ever been set", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form", provider: %{kind: "anthropic_subscription"})
      |> render_change()

      assert view
             |> element("#provider-subscription-window")
             |> render()
             |> String.contains?(~s(data-utc-time="00:00"))
    end

    test "flashes an error when the submitted window time cannot be parsed, without failing the save",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/providers/new")

      view
      |> form("#provider-form", provider: %{kind: "anthropic_subscription"})
      |> render_change()

      html =
        view
        |> form("#provider-form",
          provider: %{
            name: "Alice's Max plan",
            kind: "anthropic_subscription",
            credential: "oat-abc",
            subscription_window_local_time: "not-a-time"
          }
        )
        |> render_submit(%{"provider" => %{"subscription_window_utc_offset_minutes" => "0"}})

      assert_patch(view, ~p"/settings/providers")
      assert html =~ "could not be updated"
      assert Agents.get_provider_by_name("Alice's Max plan")
      assert Accounts.get_subscription_start_window() == nil
    end
  end

  describe "delete" do
    test "is blocked while an agent uses the provider", %{conn: conn} do
      provider = provider_fixture()
      agent_fixture(%{provider_id: provider.id})

      {:ok, view, _html} = live(conn, ~p"/settings/providers")

      assert has_element?(view, "#delete-provider-#{provider.id}[disabled]")
    end

    test "removes an unused provider", %{conn: conn} do
      provider = provider_fixture()

      {:ok, view, _html} = live(conn, ~p"/settings/providers")

      view |> element("#delete-provider-#{provider.id}") |> render_click()

      refute has_element?(view, "#provider-row-#{provider.id}")
    end
  end
end
