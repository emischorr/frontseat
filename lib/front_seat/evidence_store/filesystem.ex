defmodule FrontSeat.EvidenceStore.Filesystem do
  @moduledoc """
  Default `FrontSeat.EvidenceStore` implementation: keys map directly
  to paths under `evidence_storage_path` (see `config/runtime.exs`),
  the same "one configured root, every path joins onto it" shape as
  `FrontSeat.ImageStore.Filesystem`.
  """

  @behaviour FrontSeat.EvidenceStore

  @impl FrontSeat.EvidenceStore
  def put(key, data, _content_type) do
    path = path_for(key)
    File.mkdir_p!(Path.dirname(path))
    File.write(path, data)
  end

  @impl FrontSeat.EvidenceStore
  def get(key) do
    File.read(path_for(key))
  end

  @impl FrontSeat.EvidenceStore
  def delete(key) do
    case File.rm(path_for(key)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      error -> error
    end
  end

  @impl FrontSeat.EvidenceStore
  def url(_key), do: {:error, :not_supported}

  @spec root() :: String.t()
  def root do
    Application.fetch_env!(:front_seat, :evidence_storage_path)
  end

  defp path_for(key), do: Path.join(root(), key)
end
