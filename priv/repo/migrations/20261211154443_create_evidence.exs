defmodule FrontSeat.Repo.Migrations.CreateEvidence do
  use Ecto.Migration

  def change do
    create table(:evidence) do
      add :task_id, references(:tasks, on_delete: :delete_all), null: false
      add :storage_key, :string, null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :caption, :string
      add :criterion, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:evidence, [:task_id])
  end
end
