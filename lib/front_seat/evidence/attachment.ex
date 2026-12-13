defmodule FrontSeat.Evidence.Attachment do
  @moduledoc """
  One piece of best-effort proof-of-work for a container-executed
  task's latest run. Unlike `FrontSeat.Images.Image`, this schema owns
  `task_id` directly — an attachment only ever belongs to the one task
  that produced it, so there is no polymorphic-owner problem to solve
  with a join table (contrast `FrontSeat.Images.TaskImage`'s moduledoc).

  `criterion` is free text, not a foreign key: `Task.spec` (acceptance
  criteria) is itself an unstructured text blob, so there is no
  discrete row to point at. Immutable once stored — there is no
  `updated_at`.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "evidence" do
    field :task_id, :id
    field :storage_key, :string
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :caption, :string
    field :criterion, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
