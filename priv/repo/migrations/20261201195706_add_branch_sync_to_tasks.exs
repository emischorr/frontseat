defmodule FrontSeat.Repo.Migrations.AddBranchSyncToTasks do
  use Ecto.Migration

  def change do
    alter table(:tasks) do
      add :branch_sync, :map
    end
  end
end
