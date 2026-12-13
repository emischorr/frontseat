defmodule FrontSeat.Executor.BridgeGateway do
  @moduledoc """
  Detects the address that lets the BEAM and a sibling docker container
  reach each other, in whichever direction is needed: loopback when
  the BEAM runs directly on the docker host (dev), the docker bridge
  gateway (e.g. `172.17.0.1`, asked from the daemon itself so custom
  subnets resolve too) when the app itself runs in a container (the
  deployed compose stack).

  Lifted out of `FrontSeat.PreviewGateway.Address`, which uses this
  same detection for FrontSeat dialing *into* a task container's
  published preview port. `FrontSeat.Evidence.CallbackAddress` uses it
  for the opposite direction — a task's devcontainer dialing back into
  FrontSeat's own published port — standard docker bridge symmetry:
  the same interface that publishes one side's port is reachable from
  the other.
  """

  require Logger

  alias FrontSeat.Executor.DockerCli

  @cache_key {__MODULE__, :host}

  @doc """
  The auto-detected address, cached after the first resolution.
  """
  @spec host() :: String.t()
  def host do
    case :persistent_term.get(@cache_key, :unset) do
      :unset ->
        resolved = detect()
        :persistent_term.put(@cache_key, resolved)
        resolved

      resolved ->
        resolved
    end
  end

  @doc """
  Clears the cached auto-detected address (tests).
  """
  @spec reset_cache() :: :ok
  def reset_cache do
    :persistent_term.erase(@cache_key)
    :ok
  end

  defp detect do
    if containerized?(), do: bridge_gateway(), else: "127.0.0.1"
  end

  # Asked from the daemon itself so custom bridge subnets resolve too.
  # A failed detection falls back to loopback — the caller won't be
  # reachable, but the warning names the fix instead of a silent dead
  # address.
  defp bridge_gateway do
    format = "{{(index .IPAM.Config 0).Gateway}}"

    with {:ok, output} <- DockerCli.run(["network", "inspect", "bridge", "-f", format]),
         gateway = String.trim(output),
         {:ok, _parsed} <- :inet.parse_address(String.to_charlist(gateway)) do
      gateway
    else
      failure ->
        Logger.warning(
          "could not auto-detect the docker bridge gateway (#{inspect(failure)}) — " <>
            "container-task previews and callbacks will fail; set PREVIEW_PUBLISH_IP " <>
            "and PREVIEW_UPSTREAM_HOST, see docs/deployment.md"
        )

        "127.0.0.1"
    end
  end

  defp containerized? do
    case Application.get_env(:front_seat, :containerized?) do
      nil -> File.exists?("/.dockerenv")
      containerized -> containerized
    end
  end
end
