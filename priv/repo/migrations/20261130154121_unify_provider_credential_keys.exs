defmodule FrontSeat.Repo.Migrations.UnifyProviderCredentialKeys.Provider do
  @moduledoc false
  use Ecto.Schema

  schema "providers" do
    field(:kind, :string)
    field(:config, FrontSeat.Encrypted.Map)
  end
end

defmodule FrontSeat.Repo.Migrations.UnifyProviderCredentialKeys do
  @moduledoc """
  `providers.config` used a different, kind-specific key for its one
  credential value (`api_key`, `oauth_token`) while an endpoint-only kind
  used `endpoint` — the split this migration resolves into two fixed keys,
  `endpoint` and `credential`, so a kind can carry either or both (needed
  by the new `litellm` kind). Ollama already uses `endpoint`, so it needs
  no rewrite; Anthropic and OpenAI get their existing secret copied to
  `credential` in place.
  """

  use Ecto.Migration

  alias FrontSeat.Repo
  alias FrontSeat.Repo.Migrations.UnifyProviderCredentialKeys.Provider

  @legacy_keys %{
    "anthropic_api" => "api_key",
    "anthropic_subscription" => "oauth_token",
    "openai" => "api_key"
  }

  def up do
    with_vault(fn ->
      Provider
      |> Repo.all()
      |> Enum.each(&rename_key(&1, @legacy_keys[&1.kind], "credential"))
    end)
  end

  def down do
    with_vault(fn ->
      Provider
      |> Repo.all()
      |> Enum.each(&rename_key(&1, "credential", @legacy_keys[&1.kind]))
    end)
  end

  # `mix ecto.migrate` boots only the repo, not the full `:front_seat`
  # supervision tree, so the Cloak vault GenServer that `config`'s custom
  # Ecto type needs for decrypt/encrypt isn't running. Start it for this
  # migration only and stop it afterwards: the `mix test` alias migrates in
  # the same VM right before booting the app, whose supervisor refuses to
  # start a vault that is already registered.
  defp with_vault(fun) do
    case FrontSeat.Vault.start_link() do
      {:ok, pid} ->
        try do
          fun.()
        after
          GenServer.stop(pid)
        end

      {:error, {:already_started, _pid}} ->
        fun.()
    end
  end

  defp rename_key(_provider, nil, _to_key), do: :ok
  defp rename_key(_provider, _from_key, nil), do: :ok

  defp rename_key(provider, from_key, to_key) do
    case provider.config do
      %{^from_key => value} when value not in [nil, ""] ->
        config = provider.config |> Map.delete(from_key) |> Map.put(to_key, value)
        provider |> Ecto.Changeset.change(config: config) |> Repo.update!()

      _absent ->
        :ok
    end
  end
end
