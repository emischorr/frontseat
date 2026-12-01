defmodule FrontSeat.ImageStore.Filesystem do
  @moduledoc """
  Default `FrontSeat.ImageStore` implementation: keys map directly to
  paths under `image_storage_path` (see `config/runtime.exs`), the
  same "one configured root, every path joins onto it" shape as
  `FrontSeat.Workspace.root/0`.
  """

  @behaviour FrontSeat.ImageStore

  @impl FrontSeat.ImageStore
  def put(key, data, _content_type) do
    path = path_for(key)
    File.mkdir_p!(Path.dirname(path))
    File.write(path, data)
  end

  @impl FrontSeat.ImageStore
  def get(key) do
    File.read(path_for(key))
  end

  @impl FrontSeat.ImageStore
  def delete(key) do
    case File.rm(path_for(key)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      error -> error
    end
  end

  @impl FrontSeat.ImageStore
  def url(_key), do: {:error, :not_supported}

  @spec root() :: String.t()
  def root do
    Application.fetch_env!(:front_seat, :image_storage_path)
  end

  defp path_for(key), do: Path.join(root(), key)
end
