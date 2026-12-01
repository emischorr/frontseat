defmodule FrontSeat.Repo.Migrations.CreateImages do
  use Ecto.Migration

  # One row per uploaded file, keyed by a backend-agnostic storage key
  # (FrontSeat.ImageStore). width/height/thumbnail_key stay nil until
  # the async thumbnail job (FrontSeat.Images.ThumbnailWorker) runs.
  def change do
    create table(:images) do
      add :storage_key, :string, null: false
      add :thumbnail_key, :string
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :width, :integer
      add :height, :integer
      add :status, :string, null: false, default: "pending"

      timestamps(type: :utc_datetime)
    end
  end
end
