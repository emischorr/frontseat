defmodule FrontSeat.Repo.Migrations.CreateTaskImages do
  use Ecto.Migration

  # Join table rather than a polymorphic owner_type/owner_id pair on
  # images — Ecto can't enforce a foreign key across a polymorphic
  # association, this can.
  def change do
    create table(:task_images) do
      add :task_id, references(:tasks, on_delete: :delete_all), null: false
      add :image_id, references(:images, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:task_images, [:task_id, :image_id])
    create index(:task_images, [:image_id])
  end
end
