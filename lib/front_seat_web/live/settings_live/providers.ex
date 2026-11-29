defmodule FrontSeatWeb.SettingsLive.Providers do
  @moduledoc """
  Model backends and their encrypted credentials.

  The form is params-backed rather than changeset-backed on purpose:
  `credential` is not a schema field, and `providers.config` decrypts on load,
  so the stored secret must never reach an assign. The list works from a
  reduced summary that carries only whether a credential is set.
  """

  use FrontSeatWeb, :live_view

  import FrontSeatWeb.SettingsLive.Components

  alias FrontSeat.Accounts
  alias FrontSeat.Agents
  alias FrontSeat.Agents.Provider
  alias FrontSeatWeb.FlashMessages
  alias FrontSeatWeb.FormOptions
  alias FrontSeatWeb.SubscriptionWindowForm

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Providers") |> load_providers()}
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{live_action: :new}} = socket) do
    {:noreply,
     socket
     |> assign(provider: %Provider{})
     |> assign_form(%{"name" => "", "kind" => "anthropic_api", "credential" => ""})}
  end

  def handle_params(%{"id" => id}, _uri, %{assigns: %{live_action: :edit}} = socket) do
    provider = Agents.get_provider!(id)

    {:noreply,
     socket
     |> assign(provider: provider)
     |> assign_form(%{
       "name" => provider.name,
       "kind" => to_string(provider.kind),
       "credential" => ""
     })}
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, assign(socket, form: nil, provider: nil)}
  end

  @impl true
  def handle_event("validate", %{"provider" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("save", %{"provider" => params}, socket) do
    attrs = %{
      name: Map.get(params, "name"),
      kind: Map.get(params, "kind", "anthropic_api"),
      credential: Map.get(params, "credential", "")
    }

    case Agents.save_provider(socket.assigns.provider, attrs) do
      {:ok, provider} ->
        window_result =
          maybe_update_subscription_window(socket.assigns.current_scope, attrs.kind, params)

        {:noreply,
         socket
         |> put_flash(:info, "#{provider.name} saved.")
         |> flash_subscription_window_error(window_result)
         |> push_patch(to: ~p"/settings/providers")
         |> load_providers()}

      {:error, changeset} ->
        errors = changeset.errors |> rename_error(:config, :credential)
        {:noreply, assign_form(socket, params, errors)}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case id |> Agents.get_provider!() |> Agents.delete_provider() do
      {:ok, provider} ->
        {:noreply, socket |> put_flash(:info, "#{provider.name} deleted.") |> load_providers()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, FlashMessages.delete_error(reason))}
    end
  end

  ## Template

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} nav={@nav} current_scope={@current_scope}>
      <.settings_page_header title="Providers" back={~p"/settings"}>
        <:actions>
          <.button id="new-provider" variant="primary" patch={~p"/settings/providers/new"}>
            Add provider
          </.button>
        </:actions>
      </.settings_page_header>

      <div class="min-h-0 flex-1 overflow-y-auto">
        <div class="mx-auto w-full max-w-4xl p-4 sm:p-6">
          <.section_card label="Model backends">
            <div :if={@providers == []}>
              <.empty_state icon="hero-cloud" title="No provider connected">
                Agents need a backend to talk to. Add one to get anything running.
              </.empty_state>
            </div>

            <div id="provider-list">
              <.list_row
                :for={provider <- @providers}
                id={"provider-row-#{provider.id}"}
                title={provider.name}
                subtitle={provider.endpoint}
              >
                <:badges>
                  <.badge variant={:neutral}>{FormOptions.provider_kind_label(provider.kind)}</.badge>
                </:badges>
                <:meta>
                  <.secret_value :if={provider.secret?} set?={provider.credential_set?} />
                  <.badge :if={!provider.secret? and !provider.credential_set?} variant={:warn}>
                    No endpoint
                  </.badge>
                </:meta>
                <:actions>
                  <.button patch={~p"/settings/providers/#{provider.id}/edit"}>Edit</.button>
                  <.delete_button
                    id={"delete-provider-#{provider.id}"}
                    value={provider.id}
                    reason={usage_reason(provider.used_by)}
                    confirm={"Delete #{provider.name}? Its stored credential is destroyed."}
                  />
                </:actions>
              </.list_row>
            </div>
          </.section_card>
        </div>
      </div>

      <.modal
        :if={@live_action in [:new, :edit]}
        id="provider-modal"
        title={if @live_action == :new, do: "Add provider", else: "Edit provider"}
        return_to={~p"/settings/providers"}
      >
        <.form for={@form} id="provider-form" phx-change="validate" phx-submit="save">
          <.input
            field={@form[:name]}
            label="Display name"
            autocomplete="off"
            required
            phx-mounted={JS.focus()}
          />
          <.input
            field={@form[:kind]}
            type="select"
            label="Backend"
            options={FormOptions.provider_kinds()}
          />
          <.input
            field={@form[:credential]}
            type={FormOptions.credential_type(@form[:kind].value)}
            label={FormOptions.credential_label(@form[:kind].value)}
            placeholder={credential_placeholder(@live_action, @form[:kind].value)}
            autocomplete="new-password"
            data-1p-ignore="true"
            data-lpignore="true"
            data-bwignore="true"
            spellcheck="false"
            required={@live_action == :new}
          />
          <div
            :if={FormOptions.anthropic_subscription?(@form[:kind].value)}
            id="provider-subscription-window"
            phx-hook=".SubscriptionWindowTime"
            phx-update="ignore"
            data-utc-time={subscription_window_seed(@subscription_start_window_at)}
          >
            <label
              class="mb-1 block text-[13px] font-medium text-text2"
              for="provider-subscription-window-time"
            >
              Start first 5h window at
            </label>
            <input
              type="time"
              id="provider-subscription-window-time"
              name="provider[subscription_window_local_time]"
              class="mb-1 w-full rounded-lg border border-border bg-surface px-3 py-2 text-sm text-text focus:border-accent focus:outline-none focus:ring-2 focus:ring-accent/40"
            />
            <input type="hidden" name="provider[subscription_window_utc_offset_minutes]" />
            <p class="mb-4 text-[11.5px] text-text3">
              Before this time each day, FrontSeat makes no usage-check call of its own —
              only its own probe is suppressed, not actual usage, so the 5-hour window can
              still start earlier from real activity. Shared by every Anthropic Subscription
              provider: changing it here updates the same value everywhere, including on
              other subscription providers.
            </p>
            <script :type={Phoenix.LiveView.ColocatedHook} name=".SubscriptionWindowTime">
              // Mirrors `.SchedulePicker`'s trust boundary: no server-side timezone
              // database exists, so the browser resolves the UTC offset via `Intl`;
              // the server (SubscriptionWindowForm) does the local-to-UTC arithmetic.
              function offsetMinutesFor(ms, zone) {
                const dtf = new Intl.DateTimeFormat("en-US", {
                  timeZone: zone, hourCycle: "h23",
                  year: "numeric", month: "2-digit", day: "2-digit",
                  hour: "2-digit", minute: "2-digit", second: "2-digit"
                })
                const parts = dtf.formatToParts(new Date(ms)).reduce((acc, p) => {
                  acc[p.type] = p.value
                  return acc
                }, {})
                const asUTC = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second)
                return Math.round((asUTC - ms) / 60000)
              }

              function pad(n) { return String(n).padStart(2, "0") }

              export default {
                mounted() {
                  const zone = document.documentElement.dataset.timezone || undefined
                  const offset = offsetMinutesFor(Date.now(), zone)

                  const timeInput = this.el.querySelector('input[type="time"]')
                  const offsetInput = this.el.querySelector('input[type="hidden"]')
                  offsetInput.value = offset

                  const utc = this.el.dataset.utcTime
                  if (utc) {
                    const [h, m] = utc.split(":").map(Number)
                    const total = ((h * 60 + m + offset) % 1440 + 1440) % 1440
                    timeInput.value = `${pad(Math.floor(total / 60))}:${pad(total % 60)}`
                  }
                }
              }
            </script>
          </div>
          <p :if={kind_changed?(@provider, @form[:kind].value)} class="mb-4 text-[12px] text-warn">
            A different backend stores its credential under a different key — enter a new one.
          </p>
          <p
            :if={@live_action == :edit and not kind_changed?(@provider, @form[:kind].value)}
            class="mb-4 text-[12px] text-text3"
          >
            Leave blank to keep the stored credential. It is never sent to the browser.
          </p>
          <p :if={@live_action == :new} class="mb-4 text-[12px] text-text3">
            Stored encrypted with this instance's <code class="font-mono">ENCRYPTION_KEY</code>.
          </p>

          <div class="mt-4 flex justify-end gap-2">
            <.button patch={~p"/settings/providers"}>Cancel</.button>
            <.button variant="primary" type="submit" phx-disable-with="Saving…">Save</.button>
          </div>
        </.form>
      </.modal>
    </Layouts.app>
    """
  end

  ## Loading

  # Providers are reduced to a summary before they reach an assign: `config`
  # is decrypted on load, so keeping the struct around would park live
  # secrets in the socket.
  defp load_providers(socket) do
    providers =
      Enum.map(Agents.list_providers(), fn provider ->
        key = Agents.credential_key(provider.kind)
        secret? = FormOptions.secret_credential?(provider.kind)
        credential = Map.get(provider.config || %{}, key)

        %{
          id: provider.id,
          name: provider.name,
          kind: provider.kind,
          secret?: secret?,
          credential_set?: credential not in [nil, ""],
          endpoint: if(not secret?, do: credential),
          used_by: Agents.provider_usage(provider.id)
        }
      end)

    assign(socket,
      providers: providers,
      subscription_start_window_at: Accounts.get_subscription_start_window()
    )
  end

  defp assign_form(socket, params, errors \\ []) do
    assign(socket, form: to_form(params, as: "provider", errors: errors))
  end

  ## Copy

  defp usage_reason([]), do: nil

  defp usage_reason(names),
    do: "Used by #{Enum.join(names, ", ")}. Point those agents elsewhere first."

  defp kind_changed?(%Provider{id: id, kind: kind}, selected) when not is_nil(id),
    do: to_string(kind) != to_string(selected)

  defp kind_changed?(_provider, _selected), do: false

  defp credential_placeholder(:edit, _kind), do: "Leave blank to keep the stored credential"
  defp credential_placeholder(_action, kind), do: FormOptions.credential_placeholder(kind)

  defp rename_error(errors, from, to) do
    Enum.map(errors, fn
      {^from, error} -> {to, error}
      other -> other
    end)
  end

  # Unset defaults to midnight UTC rather than blank: it's the value
  # closest to the pre-feature behavior (no probe ever suppressed, since
  # `SubscriptionUsageCache.probe_allowed?/2` never finds "now" earlier
  # than midnight), while still giving the first subscription provider a
  # concrete, editable starting point instead of a blank field.
  defp subscription_window_seed(nil), do: "00:00"
  defp subscription_window_seed(%Time{} = time), do: Calendar.strftime(time, "%H:%M")

  defp maybe_update_subscription_window(scope, "anthropic_subscription", params) do
    local_time = Map.get(params, "subscription_window_local_time", "")
    offset_minutes = Map.get(params, "subscription_window_utc_offset_minutes", "0")

    case SubscriptionWindowForm.to_utc_time(local_time, offset_minutes) do
      {:ok, start_window_at} ->
        case Accounts.update_subscription_start_window(scope, %{start_window_at: start_window_at}) do
          {:ok, _organization} -> :ok
          {:error, _reason} -> :error
        end

      :error ->
        :error
    end
  end

  defp maybe_update_subscription_window(_scope, _kind, _params), do: :ok

  defp flash_subscription_window_error(socket, :ok), do: socket

  defp flash_subscription_window_error(socket, :error) do
    put_flash(
      socket,
      :error,
      "Provider saved, but the shared \"Start first 5h window at\" time could not be updated."
    )
  end
end
