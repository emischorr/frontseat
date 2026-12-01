defmodule FrontSeat.ImagesFixtures do
  @moduledoc """
  Test fixtures for the Images context.
  """

  alias FrontSeat.Images

  @doc """
  A tiny, real PNG — generated in memory via `:image` rather than a
  hand-rolled binary, so anything that opens it with libvips works.
  """
  def png_bytes(width \\ 4, height \\ 4) do
    {:ok, image} = Image.new(width, height, color: :red)
    {:ok, data} = Image.write(image, :memory, suffix: ".png")
    data
  end

  @doc """
  Attaches a freshly generated image to `task`, authorized as an admin
  scope by default — tests exercising the authorization/state guards
  themselves pass their own `:scope`.
  """
  def image_fixture(task, attrs \\ %{}) do
    filename = Map.get(attrs, :filename, "image-#{System.unique_integer([:positive])}.png")
    data = Map.get(attrs, :data, png_bytes())
    scope = Map.get(attrs, :scope, FrontSeat.TasksFixtures.admin_scope())

    {:ok, image} = Images.attach_upload(scope, task, data, filename)
    image
  end
end
