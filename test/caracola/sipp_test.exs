defmodule Caracola.SippTest do
  use ExUnit.Case, async: true

  alias Caracola.Test.Sipp

  test "call rate is the cumulative column of the last screen" do
    out = """
      Call Rate              |    1.000 cps              |    8.000 cps
      Call Rate              |    0.000 cps              |    9.970 cps
      Successful call        |        0                  |       30
    """

    assert_in_delta Sipp.call_rate(out), 9.97, 0.001
    assert Sipp.call_rate("no screen") == nil
  end
end
