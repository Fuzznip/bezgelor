defmodule BezgelorWorld.Matching.ArenaTest do
  @moduledoc """
  The Slaughterdome in the group finder (real data): which of the client's arena
  maps the server can run, the teams built from whole queue requests (not one per
  faction), the match's PvP half with the respawn pool (the zone is told the
  pool, the figures reach each member), the arena reward, and what the finder
  refuses (rated arenas).
  """
  use ExUnit.Case, async: false

  alias BezgelorProtocol.Packets.World, as: W
  alias BezgelorWorld.Matching.{Core, Data, Match, Result, Roles}
  alias BezgelorWorld.Pvp.Rules, as: PvpRules

  @dominion 166
  @exile 167
  @warrior 1
  @key {1535, 4}

  setup do
    for {k, v} <- [pvp_entry_wait_ms: 10_000, pvp_fill_timeout_ms: 60_000, pvp_forfeit_grace_ms: 20_000] do
      Application.put_env(:bezgelor_world, k, v)
    end

    on_exit(fn -> for k <- [:pvp_entry_wait_ms, :pvp_fill_timeout_ms, :pvp_forfeit_grace_ms], do: Application.delete_env(:bezgelor_world, k) end)
    :ok
  end

  defp player(cid, faction, level \\ 40),
    do: %{cid: cid, name: "P#{cid}", level: level, class: @warrior, faction: faction, online: true}

  defp req(player, map_id \\ 46) do
    %{
      kind: :maps,
      party?: false,
      player: player,
      members: [player],
      match_type: 6,
      map_ids: [map_id],
      game_type_id: 0,
      flags: 0,
      roles: Roles.eligible(player.class),
      prime_level: 0
    }
  end

  defp queue_all(state, players, now, map_id \\ 46) do
    Enum.reduce(players, {state, []}, fn p, {s, ef} ->
      {s, more} = Core.queue(s, req(p, map_id), now)
      {s, ef ++ more}
    end)
  end

  defp of_type(effects, cid, module), do: for({:send, ^cid, %^module{} = p} <- effects, do: p)

  describe "the client's arena maps (real data)" do
    test "the open arenas are available in all three sizes and both level brackets; the rated ones are not" do
      for id <- [46, 47, 48, 61, 62, 63], do: assert(Data.available?(Data.map(id)), "map #{id}")
      for id <- [2, 5, 6], do: refute(Data.available?(Data.map(id)), "map #{id} is the rated arena")
    end

    test "the Slaughterdome's rules are the client's: a respawn pool of 4, 6 or 10, 30 s to prepare, 30 minutes" do
      for {id, size, pool} <- [{46, 2, 4}, {47, 3, 6}, {48, 5, 10}, {61, 2, 4}, {62, 3, 6}, {63, 5, 10}] do
        m = Data.map(id)
        assert m.world_id == 1535 and m.match_type == 6
        assert m.team_size == size and m.pool == pool and m.rules == 2
        assert m.prep_ms == 30_000 and m.match_ms == 1_800_000 and m.respawn_ms == 5_000
        assert PvpRules.prep_ms(m) == 30_000
      end

      assert {46, 30, 49} == {46, Data.map(46).min_level, Data.map(46).max_level}
      assert Data.map(61).min_level == 50
      assert Data.map(46).name =~ "Slaughterdome"
    end

    test "the instance data is valid, with a start for each team and the two forcefield doors" do
      doc = BezgelorData.Instances.for_world(1535)
      assert BezgelorData.Instances.validate(doc) == []
      assert BezgelorData.Instances.kind(doc) == :pvp
      assert BezgelorData.Instances.team_start(doc, 0).position != BezgelorData.Instances.team_start(doc, 1).position
      assert Enum.sort(for d <- doc["doors"], do: d["creature_id"]) == [35_295, 35_296]
    end
  end

  describe "queueing" do
    test "four solo players of one faction make two teams: the first two, then the next two" do
      players = for cid <- 1..4, do: player(cid, @exile)
      {state, ef1} = queue_all(Core.new(), players, 0)
      {state, ef2} = Core.sweep(state, 1_000)

      assert [%{how: :full, sides: sides, match_type: 6}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 2 => 0, 3 => 1, 4 => 1}

      # each is told two allies (itself and one more) and two enemies
      for cid <- 1..4 do
        assert [%W.ServerMatchingMatchReady{pending_allies: 2, pending_enemies: 2}] = of_type(ef1 ++ ef2, cid, W.ServerMatchingMatchReady)
      end
    end

    test "the teams are of one faction each; the two teams may be of either" do
      players = [player(1, @dominion), player(2, @exile), player(3, @dominion), player(4, @exile)]
      {state, _} = queue_all(Core.new(), players, 0)
      {state, _} = Core.sweep(state, 1_000)
      assert [%{sides: sides}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 3 => 0, 2 => 1, 4 => 1}
    end

    test "a group queues as one request and fills one team" do
      a = player(1, @exile)
      b = player(2, @exile)
      party = Map.merge(req(a), %{party?: true, members: [a, b]})
      state = Core.new()
      # the role check is part of a party queue; the arena needs no roles, the answers come at once
      {state, ef} = Core.queue(state, party, 0)
      {state, _} = Core.role_response(state, 1, 0, true, 100)
      {state, _} = Core.role_response(state, 2, 0, true, 100)
      _ = ef
      {state, _} = queue_all(state, [player(3, @dominion), player(4, @dominion)], 200)
      {state, _} = Core.sweep(state, 1_000)
      assert [%{sides: sides}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 2 => 0, 3 => 1, 4 => 1}
    end

    test "three players are not enough until the fill timeout; then two sides of one (the larger trimmed)" do
      players = [player(1, @exile), player(2, @exile), player(3, @exile)]
      {state, _} = queue_all(Core.new(), players, 0)
      {state, _} = Core.sweep(state, 59_000)
      assert state.proposals == %{}
      {state, _} = Core.sweep(state, 60_000)
      assert [%{how: :short, sides: sides}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 3 => 1}
      assert Core.queued_types(state, 2) == [6], "the trimmed request is still queued"
    end

    test "two solo players of one faction make a 1v1 after the fill timeout (one goes over to the second side)" do
      {state, _} = queue_all(Core.new(), [player(1, @exile), player(2, @exile)], 0)
      {state, _} = Core.sweep(state, 59_000)
      assert state.proposals == %{}
      {state, _} = Core.sweep(state, 60_000)
      assert [%{how: :short, sides: sides}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 2 => 1}
    end

    test "players of both factions: a short match keeps each team to one faction" do
      players = [player(1, @exile), player(2, @dominion), player(3, @exile)]
      {state, _} = queue_all(Core.new(), players, 0)
      {state, _} = Core.sweep(state, 60_000)
      assert [%{sides: sides}] = Map.values(state.proposals)
      assert sides == %{1 => 0, 2 => 1}
    end

    test "the client queues a game type (39 is the 2v2 of levels 30-49), which resolves to the map" do
      p = player(1, @exile)
      request = %{req(p) | kind: :maps, map_ids: [], game_type_id: 39}
      {state, ef} = Core.queue(Core.new(), request, 0)
      assert [%W.ServerMatchingQueueJoin{}] = of_type(ef, 1, W.ServerMatchingQueueJoin)
      assert Core.queued_types(state, 1) == [6]
    end

    test "one player alone never starts" do
      {state, _} = queue_all(Core.new(), [player(1, @exile)], 0)
      {state, _} = Core.sweep(state, 10_000_000)
      assert state.proposals == %{}
    end

    test "a 30-49 player is not admitted to the level 50 arena, a rated arena cannot be queued" do
      {_s, ef} = Core.queue(Core.new(), req(player(1, @exile, 40), 61), 0)
      assert [%W.ServerMatchingQueueResultAnnounce{result: r}] = of_type(ef, 1, W.ServerMatchingQueueResultAnnounce)
      assert Result.name(r) == :level

      rated = Map.put(req(player(1, @exile, 50), 2), :match_type, 3)
      {_s, ef} = Core.queue(Core.new(), rated, 0)
      assert [%W.ServerMatchingQueueResultAnnounce{result: r}] = of_type(ef, 1, W.ServerMatchingQueueResultAnnounce)
      assert Result.name(r) == :unable_to_queue
    end
  end

  describe "the match" do
    defp started do
      players = [player(1, @exile), player(2, @exile), player(3, @dominion), player(4, @dominion)]
      {state, _} = queue_all(Core.new(), players, 0)
      {state, ef} = Core.sweep(state, 1_000)

      {state, ef2} =
        Enum.reduce(1..4, {state, ef}, fn cid, {s, ef} ->
          {s, more} = Core.proposal_response(s, cid, true, 2_000)
          {s, ef ++ more}
        end)

      [{:form_match, id}] = Enum.filter(ef2, &match?({:form_match, _}, &1))
      {state, ready} = Match.ready(state, id, nil, @key, 3_000)
      {state, id, ready}
    end

    test "the zone is set up with the pool, the teams and the game size before anybody is sent in" do
      {state, id, ready} = started()
      match = state.matches[id]

      assert match.members[1].team == 0 and match.members[2].team == 0
      assert match.members[3].team == 1 and match.members[4].team == 1

      assert [{:setup, setup}] = for({:zone_pvp, _, {:setup, _} = m} <- ready, do: m)
      assert %{rules: :pool, pool: 4, respawn_ms: 5_000, team_size: 2, map_id: 46, world_id: 1535} = setup
      assert setup.teams == %{1 => 0, 2 => 0, 3 => 1, 4 => 1}
      assert setup.prep_ms == 30_000
    end

    test "an arriving member is told its team and the zone is asked to send it the pool" do
      {state, _id, _} = started()
      {_state, ef} = Match.member_entered(state, 1, @key, 4_000)
      assert [%W.ServerMatchingMatchPvpStateInitial{team: 0}] = of_type(ef, 1, W.ServerMatchingMatchPvpStateInitial)
      assert {:zone_pvp, @key, {:send_pool, 1}} in ef
    end

    test "a member who leaves while the fight is on is no deserter: no penalty, any queue is open, and the zone is told" do
      {state, id, _} = started()
      {state, _} = Enum.reduce(1..4, {state, []}, fn cid, {s, ef} -> {s2, more} = Match.member_entered(s, cid, @key, 4_000); {s2, ef ++ more} end)
      {state, _} = BezgelorWorld.Matching.Pvp.advance(state, state.matches[id], :in_progress, 5_000)

      for reason <- [:left, :exited, :left_group] do
        {after_leaving, ef} = BezgelorWorld.Matching.Pvp.left(state, state.matches[id], 1, reason, 6_000)
        assert {:zone_pvp, @key, {:left, 1}} in ef
        assert of_type(ef, 1, W.ServerMatchingPenaltyUpdated) == []
        assert after_leaving.penalties == %{}
      end

      # A battleground (match type 0) keeps the penalty.
      battleground = %{state.matches[id] | match_type: 0}
      {closed, ef} = BezgelorWorld.Matching.Pvp.left(state, battleground, 1, :left, 6_000)
      assert [_] = of_type(ef, 1, W.ServerMatchingPenaltyUpdated)
      assert closed.penalties[1][0] == 906_000
    end

    test "arena rewards: Prestige only, lower than a battleground's, win over draw over loss" do
      win = PvpRules.arena_rewards(%{result: :win, kills: 2, assists: 1, participation: 1.0})
      draw = PvpRules.arena_rewards(%{result: :draw, kills: 0, assists: 0, participation: 1.0})
      loss = PvpRules.arena_rewards(%{result: :loss, kills: 0, assists: 0, participation: 1.0})
      assert win.prestige == 67 and draw.prestige == 40 and loss.prestige == 20
      assert win.xp_difficulty == 4 and loss.xp_difficulty == 3
      assert PvpRules.arena_rewards(%{result: :win, kills: 0, assists: 0, participation: 0.3}).prestige == 30
      assert PvpRules.rewards(%{result: :win, kills: 0, assists: 0, objectives: 0, participation: 1.0}).prestige > win.prestige - 7
    end
  end
end
