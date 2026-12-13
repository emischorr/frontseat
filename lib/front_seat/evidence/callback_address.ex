defmodule FrontSeat.Evidence.CallbackAddress do
  @moduledoc """
  The base URL a task's devcontainer uses to reach back into this
  FrontSeat instance (`FRONTSEAT_URL`, injected by
  `FrontSeat.Runtime.TaskRunner` — ADR-0020). Reuses
  `FrontSeat.Executor.BridgeGateway` — the same auto-detected host
  `FrontSeat.PreviewGateway.Address` uses for the opposite direction —
  paired with the app's own listen port (`app_port`, sourced from
  `PORT`), not `URL_PORT`, which only matters to an externally
  advertised reverse proxy and is meaningless inside the docker
  network.
  """

  alias FrontSeat.Executor.BridgeGateway

  @doc "The base URL a container-executed task's agent should call back to."
  @spec base_url() :: String.t()
  def base_url do
    "http://#{BridgeGateway.host()}:#{Application.fetch_env!(:front_seat, :app_port)}"
  end
end
