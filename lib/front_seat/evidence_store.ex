defmodule FrontSeat.EvidenceStore do
  @moduledoc """
  Behaviour for storing and retrieving agent-captured evidence bytes by
  an opaque, backend-agnostic key. `FrontSeat.Evidence` computes keys
  (`"<project_id>/<task_id>/<random-prefix>-<filename>"`); this seam
  only knows how to move bytes for a given key.

  Implementation: `FrontSeat.EvidenceStore.Filesystem` (default, the
  only one today), rooted at `evidence_storage_path` — a directory kept
  outside the git worktree (and outside `FrontSeat.ImageStore`'s own
  root), so evidence can never be committed and is never confused with
  human-provided task attachments.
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
  there — callers (teardown, the TTL cleanup worker) delete
  defensively.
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
  The configured evidence store implementation.
  """
  @spec impl() :: module()
  def impl do
    Application.get_env(:front_seat, :evidence_store, FrontSeat.EvidenceStore.Filesystem)
  end
end
