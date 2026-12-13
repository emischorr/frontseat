defmodule FrontSeat.Repo.Migrations.AddProofStatusToTasks do
  use Ecto.Migration

  def change do
    alter table(:tasks) do
      add :proof_status, :string, null: false, default: "not_applicable"
      add :proof_reason, :string
    end
  end
end
