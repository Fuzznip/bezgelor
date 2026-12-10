defmodule BezgelorWorld.Spell.KeepAuraOpenTest do
  @moduledoc """
  `keep_aura_open` (a script's cast option): an Aura-method cast with a duration holds its ServerSpellFinish for that
  duration even when no unit holds its aura, so the client keeps drawing its telegraphs. Passed on to the casts its
  Proxy rows start. Icebox Mk. 2's Frost Machine: Frost Blast 79253 (a 10 s cast) proxies the Frost Blast Aura 76576
  (Aura, 10 s) at its end; the cast spares every player, and without the option the aura finished at once and its
  telegraph vanished whenever nobody stood in it (a tester on the client, 2026-12-09).
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.Caster

  @frost_blast 79_253
  @frost_aura 76_576

  defp machine do
    %{
      guid: 0x4000_0001,
      type: :creature,
      entity_type: 0,
      position: {0.0, 0.0, 0.0},
      rotation: {0.0, 0.0, 0.0},
      hit_radius: 1.0,
      faction: 233,
      level: 10,
      health: 5_000,
      max_health: 5_000,
      shield: 0,
      max_shield: 0,
      properties: %{35 => 100.0},
      alive?: true,
      vitals: %{}
    }
  end

  # (nobody near: the aura takes nobody)
  defp world do
    %{
      units_near: fn _position, _radius -> [] end,
      unit: fn _guid -> nil end,
      random: fn _a, b -> b end
    }
  end

  # Cast and run the first execution; the actions of the execution.
  defp run(caster, request) do
    {caster, actions} = Caster.cast(caster, request, machine(), 0)
    [{delay, id}] = for {:schedule, delay, id} <- actions, do: {delay, id}
    Caster.execute(caster, id, machine(), delay, world())
  end

  defp finish_hold(actions), do: for({:schedule_finish, hold, _} <- actions, do: hold)

  test "the Frost Blast Aura cast on its own: open for its 10 s with the option, finished at once without it" do
    {_, actions} = run(Caster.new(), %{spell4_id: @frost_aura, target_id: machine().guid})
    assert finish_hold(actions) == [0]

    {_, actions} =
      run(Caster.new(), %{spell4_id: @frost_aura, target_id: machine().guid, keep_aura_open: true})

    assert finish_hold(actions) == [10_000]
  end

  test "Frost Blast passes the option on to the aura it proxies as its cast ends" do
    for {opts, aura_hold} <- [{%{}, 0}, {%{keep_aura_open: true}, 10_000}] do
      {caster, actions} =
        run(Caster.new(), Map.merge(%{spell4_id: @frost_blast, target_id: machine().guid}, opts))

      # (the aura's cast, started by the proxy at the execution)
      [{delay, aura_id}] = for {:schedule, delay, id} <- actions, do: {delay, id}
      {_, aura_actions} = Caster.execute(caster, aura_id, machine(), delay, world())
      assert finish_hold(aura_actions) == [aura_hold], "#{inspect(opts)}"
    end
  end
end
