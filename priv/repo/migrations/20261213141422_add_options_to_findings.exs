defmodule FrontSeat.Repo.Migrations.AddOptionsToFindings do
  use Ecto.Migration

  def change do
    alter table(:findings) do
      add :options, {:array, :text}, null: false, default: []
    end
  end
end
