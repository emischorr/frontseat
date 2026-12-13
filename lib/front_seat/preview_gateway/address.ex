defmodule FrontSeat.PreviewGateway.Address do
  @moduledoc """
  Resolves the two addresses container-task previews depend on: the
  host interface the relay publishes on (`publish_ip/0`) and the
  address the in-app proxy dials (`upstream_host/0`).

  Convention over configuration: unset, both resolve to the same
  auto-detected default — loopback when the BEAM runs on the docker
  host (dev), the docker bridge gateway when the app itself runs in a
  container (the deployed compose stack, where loopback would land in
  the app container's own namespace and never reach a host-published
  port). `PREVIEW_PUBLISH_IP` / `PREVIEW_UPSTREAM_HOST` override the
  detection for exotic setups.

  The bare detection (loopback vs. the docker bridge gateway) is
  `FrontSeat.Executor.BridgeGateway`, shared with
  `FrontSeat.Evidence.CallbackAddress`, which needs the same address
  for the opposite direction. This module caches the *resolved config
  value* (after the `PREVIEW_PUBLISH_IP`/`PREVIEW_UPSTREAM_HOST`
  override check) separately from `BridgeGateway`'s own cache of the
  bare detection.
  """

  alias FrontSeat.Executor.BridgeGateway

  @doc """
  The host interface the relay publishes the preview port on.
  """
  @spec publish_ip() :: String.t()
  def publish_ip, do: resolve(:preview_publish_ip)

  @doc """
  The address the in-app preview proxy dials for container upstreams.
  """
  @spec upstream_host() :: String.t()
  def upstream_host, do: resolve(:preview_upstream_host)

  @doc """
  Clears the cached auto-detected address (tests).
  """
  @spec reset_cache() :: :ok
  def reset_cache, do: BridgeGateway.reset_cache()

  defp resolve(key) do
    case Application.get_env(:front_seat, key) do
      nil -> BridgeGateway.host()
      configured -> configured
    end
  end
end
