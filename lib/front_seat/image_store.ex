defmodule FrontSeat.ImageStore do
  @moduledoc """
  Behaviour for storing and retrieving uploaded image bytes by an
  opaque, backend-agnostic key. `FrontSeat.Images` computes keys
  (`"<project_id>/<task_id>/<filename>"`); this seam only knows how to
  move bytes for a given key.

  Implementation: `FrontSeat.ImageStore.Filesystem` (default, the only
  one today). A future S3 implementation is the reason `url/1` exists
  as its own callback rather than folding into `get/1`: S3 would want
  to hand back a presigned URL for the browser to fetch directly
  instead of proxying bytes through the app.
  """

  @doc """
  Writes `data` under `key`, creating any parent directory the backend
  needs. Overwrites whatever was already at `key`.
  """
  @callback put(key :: String.t(), data :: binary(), content_type :: String.t()) ::
              :ok | {:error, term()}

  @doc """
  Reads the bytes stored at `key`.
  """
  @callback get(key :: String.t()) :: {:ok, binary()} | {:error, term()}

  @doc """
  Removes whatever is stored at `key`. Succeeds even if nothing is
  there — callers delete defensively (an image row whose thumbnail
  never finished processing has no `thumbnail_key` to delete, but a
  caller that tries anyway must not fail the whole removal on that).
  """
  @callback delete(key :: String.t()) :: :ok | {:error, term()}

  @doc """
  A URL the browser can fetch `key` from directly, bypassing the app.
  `{:error, :not_supported}` means there is no such URL — the backend
  can only be reached by reading bytes through `get/1`, which is where
  every caller must fall back to today (the filesystem backend never
  returns anything else).
  """
  @callback url(key :: String.t()) :: {:ok, String.t()} | {:error, :not_supported}

  @doc """
  The configured image store implementation.
  """
  @spec impl() :: module()
  def impl do
    Application.get_env(:front_seat, :image_store, FrontSeat.ImageStore.Filesystem)
  end
end
