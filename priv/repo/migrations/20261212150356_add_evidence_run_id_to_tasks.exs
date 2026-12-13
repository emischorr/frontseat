defmodule FrontSeat.Repo.Migrations.AddEvidenceRunIdToTasks do
  use Ecto.Migration

  def change do
    alter table(:tasks) do
      add :evidence_run_id, :string
    end
  end
end
