defmodule FrontSeat.Evidence.RunTokenTest do
  use ExUnit.Case, async: true

  alias FrontSeat.Evidence.RunToken

  test "a signed token verifies back to the same task id and run id" do
    token = RunToken.sign(42, "run-1")

    assert {:ok, 42, "run-1"} = RunToken.verify(token)
  end

  test "the token is prefixed for grep/secret-scanner friendliness" do
    assert "fs_run_" <> _rest = RunToken.sign(1, "run-1")
  end

  test "a token without the run prefix is rejected" do
    assert {:error, :invalid_token} = RunToken.verify("fs_pat_anything")
    assert {:error, :invalid_token} = RunToken.verify("garbage")
  end

  test "a tampered token is rejected" do
    "fs_run_" <> rest = RunToken.sign(42, "run-1")
    tampered = "fs_run_" <> String.reverse(rest)

    assert {:error, :invalid} = RunToken.verify(tampered)
  end

  test "a token signed for one run does not verify as a different run" do
    token = RunToken.sign(42, "run-1")

    assert {:ok, 42, run_id} = RunToken.verify(token)
    refute run_id == "run-2"
  end
end
