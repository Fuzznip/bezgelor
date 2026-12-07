defmodule BezgelorPortalWeb.Admin.MatchingLive do
  @moduledoc """
  Admin LiveView for the group finder (`BezgelorWorld.Matching.Manager`):

  - totals: players queued, requests, role checks, proposals, matches;
  - the queue: who is queued (with the roles each member offers), for which
    match type and maps, solo / group / random / "don't find others", how long
    they have waited, and the average wait per match type;
  - role checks (who answered), proposals (who accepted, declined or has yet to
    answer, time left) and matches in progress (members and roles, instance,
    group, replacements wanted, vote, closing timer);
  - the client's group finder maps and whether this server can run them
    (an unavailable map is refused with UnableToQueue), filtered by match type.

  Everything goes through `BezgelorWorld.Portal`. The GM actions need
  `instances.close` and are written to the audit log as `matching.remove_player`,
  `matching.force_match`, `matching.close_match` and `matching.announce_restart`
  (before a restart: queued players are told to queue again, because the queue
  is not kept). The page needs `server.view_logs` (like the zone instances page).
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Matching.Roles
  alias BezgelorWorld.Portal

  @action_permission "instances.close"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(5_000, self(), :refresh)
    permissions = socket.assigns.current_account |> Authorization.get_account_permissions() |> Enum.map(& &1.key)
    maps = Portal.matching_maps()

    {:ok,
     socket
     |> assign(
       page_title: "Group Finder",
       permissions: permissions,
       notice: nil,
       tab: "queue",
       type_filter: "all",
       maps: maps,
       maps_by_id: Map.new(maps, &{&1.id, &1})
     )
     |> refresh(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    snapshot = Portal.matching_snapshot()
    queued = snapshot.entries |> Enum.flat_map(& &1.members) |> Enum.uniq_by(& &1.cid)
    queued_ids = MapSet.new(queued, & &1.cid)

    online =
      Portal.list_online_players()
      |> Enum.reject(&MapSet.member?(queued_ids, &1.character_id))
      |> Enum.map(&%{cid: &1.character_id, name: &1.character_name})

    assign(socket, snapshot: snapshot, candidates: Enum.map(queued, &%{cid: &1.cid, name: &1.name}) ++ online)
  end

  # -- events -------------------------------------------------------------------------------

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket) when tab in ["queue", "maps"], do: {:noreply, assign(socket, tab: tab)}

  def handle_event("filter", %{"type" => type}, socket), do: {:noreply, assign(socket, type_filter: type)}

  def handle_event("remove_player", %{"cid" => cid}, socket) do
    with :ok <- allowed(socket),
         {character_id, ""} <- Integer.parse(cid),
         :ok <- Portal.matching_remove_player(character_id) do
      Authorization.log_action(socket.assigns.current_account, "matching.remove_player", "character", character_id, %{})
      {:noreply, socket |> assign(notice: {:ok, "Character #{character_id} removed from the group finder"}) |> refresh()}
    else
      {:error, :forbidden} -> {:noreply, assign(socket, notice: {:error, "Needs #{@action_permission}"})}
      {:error, reason} -> {:noreply, assign(socket, notice: {:error, "Remove failed: #{inspect(reason)}"})}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close_match", %{"id" => id}, socket) do
    with :ok <- allowed(socket),
         {match_id, ""} <- Integer.parse(id),
         :ok <- Portal.matching_close_match(match_id) do
      Authorization.log_action(socket.assigns.current_account, "matching.close_match", "match", match_id, %{})
      {:noreply, socket |> assign(notice: {:ok, "Match #{match_id} closed"}) |> refresh()}
    else
      {:error, :forbidden} -> {:noreply, assign(socket, notice: {:error, "Needs #{@action_permission}"})}
      {:error, reason} -> {:noreply, socket |> assign(notice: {:error, "Close failed: #{inspect(reason)}"}) |> refresh()}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("announce_restart", _params, socket) do
    with :ok <- allowed(socket),
         %{queued: queued, in_matches: in_matches} = counts <- Portal.matching_announce_restart() do
      Authorization.log_action(socket.assigns.current_account, "matching.announce_restart", "group_finder", 0, counts)

      {:noreply,
       socket
       |> assign(notice: {:ok, "Restart announced: #{queued} queued player(s) and #{in_matches} player(s) in matches told"})
       |> refresh()}
    else
      {:error, :forbidden} -> {:noreply, assign(socket, notice: {:error, "Needs #{@action_permission}"})}
      {:error, reason} -> {:noreply, assign(socket, notice: {:error, "Announcement failed: #{inspect(reason)}"})}
    end
  end

  def handle_event("force_match", params, socket) do
    cids = parse_ids(List.wrap(params["cids"]) ++ String.split(params["extra_ids"] || "", [",", " "], trim: true))

    with :ok <- allowed(socket),
         {map_id, ""} <- Integer.parse(params["map_id"] || ""),
         true <- cids != [] or {:error, :no_players},
         :ok <- Portal.matching_force_match(cids, map_id) do
      Authorization.log_action(socket.assigns.current_account, "matching.force_match", "map", map_id, %{character_ids: cids})
      {:noreply, socket |> assign(notice: {:ok, "Match started for #{length(cids)} character(s)"}) |> refresh()}
    else
      {:error, :forbidden} -> {:noreply, assign(socket, notice: {:error, "Needs #{@action_permission}"})}
      {:error, :no_players} -> {:noreply, assign(socket, notice: {:error, "Force match refused: none of those characters is online"})}
      {:error, reason} -> {:noreply, assign(socket, notice: {:error, "Force match refused: #{inspect(reason)}"})}
      _ -> {:noreply, assign(socket, notice: {:error, "Pick a map and at least one character"})}
    end
  end

  defp allowed(socket), do: if(@action_permission in socket.assigns.permissions, do: :ok, else: {:error, :forbidden})

  defp parse_ids(values) do
    for v <- values, {id, ""} <- [Integer.parse(String.trim(v))], uniq: true, do: id
  end

  # -- view helpers -----------------------------------------------------------------------

  defp seconds(nil), do: "-"
  defp seconds(ms), do: "#{div(ms, 1000)} s"

  defp type_label(number), do: number |> BezgelorWorld.Matching.Rules.match_type_name() |> to_string() |> String.replace("_", " ")

  defp roles_label(mask) when is_integer(mask) do
    case Roles.names(mask) do
      [] -> "any"
      names -> Enum.join(names, "/")
    end
  end

  defp roles_label(_), do: "any"

  defp map_names(ids, maps_by_id), do: Enum.map_join(ids, ", ", fn id -> (maps_by_id[id] && maps_by_id[id].name) || "map #{id}" end)

  defp map_name(id, maps_by_id), do: (maps_by_id[id] && maps_by_id[id].name) || "map #{id}"

  # Battlegrounds: teams (0 Red, 1 Blue), the scoreboard's objectives and totals.
  defp team_label(0), do: "Red"
  defp team_label(1), do: "Blue"
  defp team_label(_), do: "-"
  defp team_class(0), do: "badge-error"
  defp team_class(1), do: "badge-info"
  defp team_class(_), do: "badge-ghost"
  defp winner_label(:draw), do: "draw"
  defp winner_label(team), do: team_label(team)
  # The scoreboard's objectives as one line each, or nil to leave one out:
  # PublicEventObjective 775 and 776 (Walatiki Temple's masks), 5170 and 5171 (Halls of the Bloodsworn's
  # victory points), 5173, 5174 and 5203 (its rounds, shown once a team has won one: owner 6 Red, 7 Blue).
  defp objective_text(%{id: 775} = o), do: "Red masks #{o.count}/#{o.required}"
  defp objective_text(%{id: 776} = o), do: "Blue masks #{o.count}/#{o.required}"
  defp objective_text(%{id: 5170} = o), do: "Red points #{o.count}/#{o.required}"
  defp objective_text(%{id: 5171} = o), do: "Blue points #{o.count}/#{o.required}"
  defp objective_text(%{id: id, owner: owner}) when id in [5173, 5174, 5203] and owner in [6, 7],
    do: "round #{Enum.find_index([5173, 5174, 5203], &(&1 == id)) + 1}: #{if owner == 6, do: "Red", else: "Blue"}"

  defp objective_text(_), do: nil
  defp total(stats, key), do: stats |> Map.values() |> Enum.map(&Map.get(&1, key, 0)) |> Enum.sum()
  defp now_ms, do: System.monotonic_time(:millisecond)

  defp response_label(nil), do: "waiting"
  defp response_label(true), do: "accepted"
  defp response_label(false), do: "declined"

  defp response_class(nil), do: "badge-ghost"
  defp response_class(true), do: "badge-success"
  defp response_class(false), do: "badge-error"

  defp answer_label(nil), do: "waiting"
  defp answer_label(mask), do: roles_label(mask)

  defp match_types(maps), do: maps |> Enum.map(& &1.match_type) |> Enum.uniq() |> Enum.sort()

  defp filtered_maps(maps, "all"), do: maps

  defp filtered_maps(maps, type) do
    case Integer.parse(type) do
      {n, ""} -> Enum.filter(maps, &(&1.match_type == n))
      _ -> maps
    end
  end

  defp queued_types(entries), do: entries |> Enum.map(& &1.match_type) |> Enum.uniq() |> Enum.sort()

  defp available_maps(maps), do: maps |> Enum.filter(& &1.available?) |> Enum.sort_by(&{&1.match_type, &1.name})

  # -- render -------------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :can_act?, @action_permission in assigns.permissions)

    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Group Finder</h1>
        <p class="text-base-content/70">
          The realm's matching queues: requests wait for a team, the team confirms in a proposal,
          then it is sent into a fresh instance as a match.
        </p>
      </div>

      <div :if={@can_act?} class="flex items-center gap-3">
        <button
          type="button"
          id="announce-restart"
          class="btn btn-sm btn-outline btn-warning"
          phx-click="announce_restart"
          data-confirm="Take every queued player out of the group finder and tell them the server is restarting?"
        >
          Announce restart to the queue
        </button>
        <span class="text-sm text-base-content/60">
          The queue is not kept across a restart; this empties it and tells the players (it also runs when the world server stops).
        </span>
      </div>

      <div :if={@notice} id="matching-notice" class={"alert #{if elem(@notice, 0) == :ok, do: "alert-success", else: "alert-error"} py-2"}>
        {elem(@notice, 1)}
      </div>

      <div id="matching-stats" class="stats shadow bg-base-100">
        <div class="stat">
          <div class="stat-title">Players queued</div>
          <div class="stat-value" id="stat-players">{@snapshot.stats.players_queued}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Requests</div>
          <div class="stat-value" id="stat-entries">{@snapshot.stats.entries}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Role checks</div>
          <div class="stat-value" id="stat-role-checks">{@snapshot.stats.role_checks}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Proposals</div>
          <div class="stat-value" id="stat-proposals">{@snapshot.stats.proposals}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Matches</div>
          <div class="stat-value" id="stat-matches">{@snapshot.stats.matches}</div>
        </div>
      </div>

      <div role="tablist" class="tabs tabs-boxed w-fit">
        <button type="button" role="tab" id="tab-queue" class={"tab #{if @tab == "queue", do: "tab-active"}"} phx-click="tab" phx-value-tab="queue">
          Queue and matches
        </button>
        <button type="button" role="tab" id="tab-maps" class={"tab #{if @tab == "maps", do: "tab-active"}"} phx-click="tab" phx-value-tab="maps">
          Map list
        </button>
      </div>

      <div :if={@tab == "queue"} class="space-y-6">
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Queue</h2>
            <p :if={@snapshot.entries == []} id="queue-empty" class="text-base-content/50">Nobody is queued</p>
            <div :if={@snapshot.entries != []} class="overflow-x-auto">
              <table id="queue" class="table table-sm">
                <thead>
                  <tr>
                    <th>Players (roles)</th>
                    <th>Match type</th>
                    <th>Maps</th>
                    <th>Kind</th>
                    <th>Status</th>
                    <th>Waited</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={e <- @snapshot.entries} id={"entry-#{e.id}"}>
                    <td>
                      <div :for={m <- e.members} class="flex items-center gap-2">
                        <a href={"/admin/characters/#{m.cid}"} class="link link-hover font-semibold">{m.name}</a>
                        <span class="text-base-content/60">lvl {m.level}</span>
                        <span :for={r <- Roles.names(m.roles)} class="badge badge-outline badge-sm">{r}</span>
                        <span :if={Roles.names(m.roles) == []} class="badge badge-ghost badge-sm">any</span>
                        <button
                          :if={@can_act?}
                          type="button"
                          class="btn btn-ghost btn-xs text-error"
                          phx-click="remove_player"
                          phx-value-cid={m.cid}
                          data-confirm={"Remove #{m.name} from the group finder?"}
                        >
                          Remove from queue
                        </button>
                      </div>
                    </td>
                    <td>{type_label(e.match_type)}</td>
                    <td class="max-w-xs">{map_names(e.map_ids, @maps_by_id)}</td>
                    <td class="space-x-1">
                      <span class="badge badge-sm">{if e.party?, do: "group", else: "solo"}</span>
                      <span :if={e.random?} class="badge badge-sm badge-info">random</span>
                      <span :if={e.solo_match?} class="badge badge-sm badge-warning">don't find others</span>
                    </td>
                    <td>{e.status}</td>
                    <td>{seconds(e.waited_ms)}</td>
                  </tr>
                </tbody>
              </table>
            </div>

            <div :if={@snapshot.entries != []} class="mt-2">
              <h3 class="font-semibold">Average wait per match type</h3>
              <ul id="average-waits" class="flex flex-wrap gap-2 mt-1">
                <li :for={t <- queued_types(@snapshot.entries)} class="badge badge-ghost">
                  {type_label(t)}: {seconds(@snapshot.average_waits[t])}
                </li>
              </ul>
            </div>
          </div>
        </div>

        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Role checks</h2>
            <p :if={@snapshot.role_checks == []} class="text-base-content/50">No role checks running</p>
            <div :for={rc <- @snapshot.role_checks} id={"role-check-#{rc.id}"} class="border-t border-base-200 pt-2">
              <span class="font-semibold">#{rc.id} {type_label(rc.match_type)}</span>
              <span class="text-base-content/60">{seconds(rc.expires_in_ms)} left</span>
              <div class="flex flex-wrap gap-2 mt-1">
                <span :for={{cid, answer} <- rc.answers} class={"badge #{if answer, do: "badge-success", else: "badge-ghost"}"}>
                  {rc.names[cid] || cid}: {answer_label(answer)}
                </span>
              </div>
            </div>
          </div>
        </div>

        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Proposals</h2>
            <p :if={@snapshot.proposals == []} class="text-base-content/50">No proposals waiting for answers</p>
            <div :for={p <- @snapshot.proposals} id={"proposal-#{p.id}"} class="border-t border-base-200 pt-2">
              <span class="font-semibold">#{p.id} {map_name(p.map_id, @maps_by_id)}</span>
              <span class="text-base-content/60">{type_label(p.match_type)}, {p.how}, {seconds(p.expires_in_ms)} left</span>
              <div class="flex flex-wrap gap-2 mt-1">
                <span :for={{cid, answer} <- p.responses} class={"badge #{response_class(answer)}"}>
                  {p.names[cid] || cid}: {response_label(answer)}
                </span>
              </div>
            </div>
          </div>
        </div>

        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Matches in progress</h2>
            <p :if={@snapshot.matches == []} class="text-base-content/50">No matches running</p>
            <div :if={@snapshot.matches != []} class="overflow-x-auto">
              <table id="matches" class="table table-sm">
                <thead>
                  <tr>
                    <th>Match</th>
                    <th>Members</th>
                    <th>Instance</th>
                    <th>Group</th>
                    <th>State</th>
                    <th></th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={m <- @snapshot.matches} id={"match-#{m.id}"}>
                    <td>
                      <div class="font-semibold">{m.map_name}</div>
                      <div class="text-base-content/60">#{m.id}, {m.status}, {seconds(m.age_ms)} old</div>
                    </td>
                    <td>
                      <div :for={{cid, member} <- m.members} class="flex items-center gap-2">
                        <a href={"/admin/characters/#{cid}"} class="link link-hover">{member.name}</a>
                        <span :if={Map.get(member, :team) == nil} class="badge badge-outline badge-sm">{roles_label(member.role)}</span>
                        <span :if={Map.get(member, :team) != nil} class={"badge badge-sm #{team_class(member.team)}"}>{team_label(member.team)}</span>
                        <span :if={member.in_instance} class="badge badge-success badge-sm">inside</span>
                      </div>
                    </td>
                    <td>{if m.instance, do: "#{elem(m.instance, 0)}/#{elem(m.instance, 1)}", else: "-"}</td>
                    <td>{m.group_id || "-"}</td>
                    <td class="space-x-1">
                      <span :if={m.looking} class="badge badge-sm badge-info">looking for {roles_label(m.looking.roles)}</span>
                      <span :if={m.vote} class="badge badge-sm badge-warning">vote: {m.vote}</span>
                      <span :if={m.closes_in_ms} class="badge badge-sm badge-ghost">closes in {seconds(m.closes_in_ms)}</span>
                      <div :if={m.pvp} id={"battleground-#{m.id}"} class="mt-1 space-y-1">
                        <span class="badge badge-sm badge-primary">{String.replace(to_string(m.pvp.state), "_", " ")}</span>
                        <span :if={m.pvp.ends_at} class="badge badge-sm badge-ghost">{seconds(max(m.pvp.ends_at - now_ms(), 0))} left in this state</span>
                        <span :if={m.pvp.winner != nil} class="badge badge-sm badge-success">
                          winner: {winner_label(m.pvp.winner)} ({m.pvp.reason})
                        </span>
                        <span :if={m.pvp[:rules] == :pool} class="badge badge-sm badge-outline">arena: {m.pvp[:pool]} respawns each</span>
                        <div :if={m.live && m.live[:pool]} id={"arena-pool-#{m.id}"} class="text-xs text-base-content/70">
                          respawns left: Red {m.live.pool[0]}, Blue {m.live.pool[1]}; {length(m.live.dead)} dead
                        </div>
                        <div :if={m.live} class="text-xs text-base-content/70">
                          <span :for={text <- Enum.reject(Enum.map(m.live.objectives, &objective_text/1), &is_nil/1)} class="mr-2">{text}</span>
                          <span class="mr-2">kills {total(m.live.stats, :kills)}</span>
                          <span>deaths {total(m.live.stats, :deaths)}</span>
                        </div>
                      </div>
                    </td>
                    <td>
                      <button
                        :if={@can_act?}
                        type="button"
                        class="btn btn-ghost btn-xs text-error"
                        phx-click="close_match"
                        phx-value-id={m.id}
                        data-confirm={"Close match #{m.id}? Its members are sent out and its instance resets."}
                      >
                        Close match
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        </div>

        <div :if={@can_act?} class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Force a match</h2>
            <p class="text-base-content/70">
              Puts online characters into a match for one map now, replacing their queued requests.
            </p>
            <form method="post" id="force-match" phx-submit="force_match" class="space-y-3">
              <label class="form-control">
                <span class="label-text">Map</span>
                <select name="map_id" class="select select-bordered select-sm max-w-md" required>
                  <option :for={m <- available_maps(@maps)} value={m.id}>
                    {m.name} ({type_label(m.match_type)})
                  </option>
                </select>
              </label>
              <div :if={@candidates != []} class="flex flex-wrap gap-x-4 gap-y-1">
                <label :for={c <- @candidates} class="label cursor-pointer gap-2">
                  <input type="checkbox" name="cids[]" value={c.cid} class="checkbox checkbox-sm" />
                  <span class="label-text">{c.name} <span class="text-base-content/50">#{c.cid}</span></span>
                </label>
              </div>
              <label class="form-control">
                <span class="label-text">More character ids (comma separated)</span>
                <input type="text" name="extra_ids" class="input input-bordered input-sm w-72" />
              </label>
              <button type="submit" class="btn btn-primary btn-sm">Force match</button>
            </form>
          </div>
        </div>
      </div>

      <div :if={@tab == "maps"} class="card bg-base-100 shadow">
        <div class="card-body">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 class="card-title">Map list</h2>
            <form method="post" id="map-filter" phx-change="filter">
              <select name="type" class="select select-bordered select-sm">
                <option value="all" selected={@type_filter == "all"}>All match types</option>
                <option :for={t <- match_types(@maps)} value={t} selected={@type_filter == to_string(t)}>
                  {type_label(t)}
                </option>
              </select>
            </form>
          </div>
          <p class="text-base-content/70">
            The client offers {length(@maps)} maps; the server can run those marked available.
          </p>
          <div class="overflow-x-auto">
            <table id="map-list" class="table table-sm">
              <thead>
                <tr>
                  <th>Map</th>
                  <th>Match type</th>
                  <th>World</th>
                  <th>Team</th>
                  <th>Levels</th>
                  <th>Server</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={m <- filtered_maps(@maps, @type_filter)} id={"map-#{m.id}"}>
                  <td class="font-semibold">{m.name}{if m.veteran?, do: " (veteran)"}</td>
                  <td>{type_label(m.match_type)}</td>
                  <td>{m.world_id}</td>
                  <td>{m.team_size}</td>
                  <td>{m.min_level}-{if m.max_level == 0, do: "max", else: m.max_level}</td>
                  <td>
                    <span :if={m.available?} class="badge badge-success badge-sm">available</span>
                    <span :if={!m.available?} class="badge badge-ghost badge-sm">not available</span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
