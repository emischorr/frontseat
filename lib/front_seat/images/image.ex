defmodule FrontSeat.Images.Image do
  @moduledoc """
  An uploaded image file. Ownership lives entirely in `task_images` —
  this schema carries no `task_id`/`project_id` of its own, so adding
  a second kind of owner later needs no polymorphic column here.

  `status` tracks `FrontSeat.Images.ThumbnailWorker`: `pending` until
  the job runs, `ready` once `width`/`height`/`thumbnail_key` are set,
  `failed` once its retries are exhausted. The original file is
  readable (via `storage_key`) from the moment of upload regardless of
  `status` — staging into a task's workspace does not wait on the
  thumbnail job.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}
  @type status :: :pending | :ready | :failed

  @statuses [:pending, :ready, :failed]

  schema "images" do
    field :storage_key, :string
    field :thumbnail_key, :string
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :width, :integer
    field :height, :integer
    field :status, Ecto.Enum, values: @statuses, default: :pending

    timestamps(type: :utc_datetime)
  end
end
