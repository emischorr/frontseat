defmodule FrontSeat.EvidenceStore.FilesystemTest do
  use ExUnit.Case, async: true

  alias FrontSeat.EvidenceStore.Filesystem

  setup do
    key = "proj/task/round-trip-#{System.unique_integer([:positive])}.png"
    on_exit(fn -> Filesystem.delete(key) end)
    %{key: key}
  end

  test "put/get round-trips bytes", %{key: key} do
    assert :ok = Filesystem.put(key, "bytes", "image/png")
    assert {:ok, "bytes"} = Filesystem.get(key)
  end

  test "put creates any missing parent directory", %{key: key} do
    assert :ok = Filesystem.put(key, "bytes", "image/png")
    assert File.regular?(Path.join(Filesystem.root(), key))
  end

  test "get on a missing key errors", %{key: key} do
    assert {:error, :enoent} = Filesystem.get(key)
  end

  test "delete is safe to call on a key that was never written", %{key: key} do
    assert :ok = Filesystem.delete(key)
  end

  test "delete removes the file", %{key: key} do
    :ok = Filesystem.put(key, "bytes", "image/png")
    assert :ok = Filesystem.delete(key)
    assert {:error, :enoent} = Filesystem.get(key)
  end

  test "url/1 is not supported" do
    assert {:error, :not_supported} = Filesystem.url("anything")
  end
end
