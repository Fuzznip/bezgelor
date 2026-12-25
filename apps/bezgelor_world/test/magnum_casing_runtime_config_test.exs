defmodule BezgelorWorld.MagnumCasingRuntimeConfigTest do
  @moduledoc """
  MAGNUM_CASING, the switch of Magnum's void casing (`BezgelorWorld.Spell.DesignedLinks.casing/1`), is a setting of
  the running server: config/runtime.exs reads it.
  """
  use ExUnit.Case, async: false

  @runtime Path.expand("../../../config/runtime.exs", __DIR__)
  @name "MAGNUM_CASING"

  setup do
    saved = System.get_env(@name)

    on_exit(fn ->
      if saved, do: System.put_env(@name, saved), else: System.delete_env(@name)
    end)

    System.delete_env(@name)
  end

  defp casing_config(env \\ :dev) do
    @runtime
    |> Config.Reader.read!(env: env, target: :host)
    |> get_in([:bezgelor_world, :magnum_casing])
  end

  test "unset or empty, the runtime config leaves the switch alone" do
    assert casing_config() == nil
    System.put_env(@name, "")
    assert casing_config() == nil
  end

  test "on and off set the switch when the server starts" do
    for {value, switch} <- [{"on", true}, {" ON ", true}, {"off", false}] do
      System.put_env(@name, value)
      assert casing_config() == switch, "MAGNUM_CASING=#{inspect(value)}"
    end
  end

  test "a value that is not understood stops the start" do
    System.put_env(@name, "true")
    assert_raise RuntimeError, ~r/MAGNUM_CASING is not on or off/, &casing_config/0
  end

  test "a test build does not read it" do
    System.put_env(@name, "on")
    assert casing_config(:test) == nil
  end
end
