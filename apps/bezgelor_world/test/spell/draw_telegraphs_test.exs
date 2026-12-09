defmodule BezgelorWorld.Spell.DrawTelegraphsTest do
  @moduledoc """
  A cast with `draw_telegraphs: false` names no TelegraphPositions in its ServerSpellStart or ServerSpellGo, so the
  client draws none of the rows it places only there (telegraphDamageFlags 0x4000); its telegraphs still select
  whom it hits. A Bomb-O-Tron's Explosion (Spell4 76342, TelegraphDamage 14112: a 200 m circle, flags 0x105000) is
  the case: players go to the bomb to kill it, so the circle must not tell them to run.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.Caster
  alias BezgelorWorld.Test.SpellPacketDecode

  @explosion 76_342

  @pos {100.0, 0.0, 100.0}
  @bomb %{
    guid: 0x4000_0001,
    type: :creature,
    entity_type: 0,
    position: @pos,
    rotation: {0.0, 0.0, 0.0},
    hit_radius: 1.0,
    faction: 233,
    level: 10,
    health: 5_000,
    max_health: 5_000,
    alive?: true,
    properties: %{}
  }
  @player %{
    @bomb
    | guid: 0x2000_0001,
      type: :player,
      entity_type: 20,
      position: {110.0, 0.0, 100.0},
      faction: 166,
      health: 300,
      max_health: 300,
      properties: %{35 => 1_000.0}
  }

  defp world do
    %{
      units_near: fn _position, _radius -> [@player] end,
      unit: fn
        guid when guid == @player.guid -> @player
        _ -> nil
      end,
      random: fn
        95, 103 -> 100
        1, 10_000 -> 9_999
      end,
      effect_id: fn -> 1 end
    }
  end

  # The cast's ServerSpellStart and the first ServerSpellGo of its execution.
  defp cast(request) do
    {caster, actions} =
      Caster.cast(Caster.new(), Map.put(request, :spell4_id, @explosion), @bomb, 0)

    [start] = for {_, :server_spell_start, bin} <- actions, do: SpellPacketDecode.start(bin)
    {:schedule, delay, id} = Enum.find(actions, &match?({:schedule, _, _}, &1))
    {_caster, actions} = Caster.execute(caster, id, @bomb, delay, world())
    [go | _] = for {_, :server_spell_go, bin} <- actions, do: SpellPacketDecode.go(bin)
    {start, go}
  end

  test "the Explosion's circle is placed only where the server says (0x4000), so a creature's cast names it" do
    {start, go} = cast(%{})
    assert [%{telegraph_id: 14_112}] = start.telegraphs
    assert [%{telegraph_id: 14_112}] = go.telegraphs
  end

  test "with draw_telegraphs: false neither its Start nor its Go names a telegraph, and it still hits the player" do
    {start, go} = cast(%{draw_telegraphs: false})
    assert start.telegraphs == []
    assert go.telegraphs == []
    assert @player.guid in go.target_ids, "the circle no longer selects its targets"
  end
end
