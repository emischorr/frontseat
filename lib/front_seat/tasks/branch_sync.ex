defmodule FrontSeat.Tasks.BranchSync do
  @moduledoc """
  Embedded result of the last branch-sync check: whether the task's
  branch has fallen behind the remote, against which ref, and whether a
  rebase would apply cleanly. A field on the task so the Review tab can
  render it after a reload; the *running* check lives in the live-run
  registry instead (`FrontSeat.BranchSync`).
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @statuses [:up_to_date, :behind, :conflicts, :check_failed]

  # `:task_branch` is the branch's own remote copy — being behind it is
  # what makes a push fail. `:base_branch` is the repository's default
  # branch.
  @againsts [:task_branch, :base_branch]

  @primary_key false
  embedded_schema do
    field :status, Ecto.Enum, values: @statuses
    field :against, Ecto.Enum, values: @againsts
    field :ref, :string
    field :behind, :integer, default: 0
    field :detail, :string
    field :checked_at, :utc_datetime
  end

  @doc """
  Changeset for recording a check result.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(branch_sync, attrs) do
    branch_sync
    |> cast(attrs, [:status, :against, :ref, :behind, :detail, :checked_at])
    |> validate_required([:status, :checked_at])
  end

  @doc """
  Whether the result is something the human has to act on — the rule
  for showing the Review tab's sync row at rest.
  """
  @spec actionable?(t() | nil) :: boolean()
  def actionable?(%__MODULE__{status: status}), do: status != :up_to_date
  def actionable?(nil), do: false
end
