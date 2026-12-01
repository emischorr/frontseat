defmodule FrontSeat.Images.TaskImage do
  @moduledoc """
  One image attached to one task. The join row that stands in for a
  polymorphic owner on `images` (see its moduledoc) — styled after
  `FrontSeat.Tasks.TaskReviewer`, the existing task join table.
  """

  use Ecto.Schema

  alias FrontSeat.Images.Image

  @type t :: %__MODULE__{}

  schema "task_images" do
    field :task_id, :id

    belongs_to :image, Image

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
