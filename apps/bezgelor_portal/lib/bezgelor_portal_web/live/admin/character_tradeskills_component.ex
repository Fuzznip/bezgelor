defmodule BezgelorPortalWeb.Admin.CharacterTradeskillsComponent do
  @moduledoc """
  The Tradeskills tab of a character's page (`BezgelorWorld.Tradeskills.Admin`):
  tradeskills with tier and XP, taught and discovered schematics, the supply
  satchel, the relearn cooldown and a craft in progress. Admins with
  `characters.manage_tradeskills` can set XP, teach or forget a schematic,
  set a satchel slot, clear the cooldown or the craft; each action is in the
  audit log (`character.tradeskill_*`). Players (`viewer: :player`) see their
  own, read only.
  """
  use BezgelorPortalWeb, :live_component

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Tradeskills.Admin

  @permission "characters.manage_tradeskills"

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:viewer, fn -> :admin end)
      |> assign_new(:permissions, fn -> [] end)
      |> assign_new(:notice, fn -> nil end)

    {:ok, load(socket)}
  end

  defp load(socket), do: assign(socket, data: Admin.character(socket.assigns.character.id))

  defp can_modify?(assigns), do: assigns.viewer == :admin and @permission in assigns.permissions

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :can_modify, can_modify?(assigns))

    ~H"""
    <div id="character-tradeskills" class="space-y-4">
      <div :if={@notice} class={"alert #{if elem(@notice, 0) == :error, do: "alert-error", else: "alert-info"}"}>
        {elem(@notice, 1)}
      </div>

      <table class="table table-sm" id="tradeskill-list">
        <thead>
          <tr><th>Tradeskill</th><th>Kind</th><th>Tier</th><th>XP</th><th>Talents</th><th>State</th></tr>
        </thead>
        <tbody>
          <tr :for={t <- @data.tradeskills} id={"tradeskill-#{t.id}"}>
            <td>{t.name}</td>
            <td>{t.kind}</td>
            <td>{t.tier}</td>
            <td>{t.xp}{if t.next_tier_xp, do: " / #{t.next_tier_xp}"}</td>
            <td>{t.talent_points} points{if t.talents != [], do: ", picks #{Enum.join(t.talents, ", ")}"}</td>
            <td>{if t.active, do: "active", else: "dropped (progress kept)"}</td>
          </tr>
        </tbody>
      </table>
      <p :if={@data.tradeskills == []} class="text-base-content/50">No tradeskills yet.</p>

      <div :if={@data.bonuses != []}>
        <h3 class="font-semibold">Active bonuses</h3>
        <ul class="text-sm" id="tradeskill-bonuses">
          <li :for={b <- @data.bonuses} id={"bonus-#{b.id}"}>{b.id}: {b.text}</li>
        </ul>
      </div>

      <p class="text-sm" id="tradeskill-cooldown">
        Relearn cooldown: {if @data.cooldown_s > 0, do: "#{div(@data.cooldown_s, 3600)}h #{rem(div(@data.cooldown_s, 60), 60)}m", else: "none"}
        · swaps made: {@data.swaps}
        <span :if={@data.current_craft} id="tradeskill-current-craft">
          · crafting schematic {@data.current_craft["schematic_id"]} ({@data.current_craft["kind"]})
        </span>
      </p>

      <div>
        <h3 class="font-semibold">Taught and discovered schematics</h3>
        <p class="text-xs text-base-content/60">Auto-learned schematics follow from the tier and are not listed.</p>
        <ul class="text-sm" id="tradeskill-schematics">
          <li :for={s <- @data.schematics} id={"schematic-#{s.id}"}>
            {s.id} {s.name} ({s.tradeskill})
            <span :if={s.discovered} class="badge badge-sm">grid {inspect(s.coordinates)}</span>
            <span :if={!s.learned} class="badge badge-sm badge-ghost">not found yet</span>
            <button
              :if={@can_modify}
              class="btn btn-xs btn-ghost"
              phx-click="forget"
              phx-value-id={s.id}
              phx-target={@myself}
            >
              forget
            </button>
          </li>
        </ul>
      </div>

      <div>
        <h3 class="font-semibold">Supply satchel</h3>
        <ul class="text-sm" id="tradeskill-satchel">
          <li :for={m <- @data.satchel} id={"satchel-#{m.material_id}"}>{m.name}: {m.amount}</li>
        </ul>
        <p :if={@data.satchel == []} class="text-base-content/50 text-sm">Empty.</p>
      </div>

      <div :if={@can_modify} class="flex flex-wrap gap-4" id="tradeskill-actions">
        <form method="post" phx-submit="set_xp" phx-target={@myself} id="tradeskill-set-xp" class="flex gap-1">
          <input name="tradeskill_id" placeholder="tradeskill id" class="input input-xs w-24" />
          <input name="xp" placeholder="xp" class="input input-xs w-24" />
          <button class="btn btn-xs">Set XP</button>
        </form>
        <form method="post" phx-submit="teach" phx-target={@myself} id="tradeskill-teach" class="flex gap-1">
          <input name="schematic_id" placeholder="schematic id" class="input input-xs w-28" />
          <button class="btn btn-xs">Teach</button>
        </form>
        <form method="post" phx-submit="satchel" phx-target={@myself} id="tradeskill-satchel-set" class="flex gap-1">
          <input name="item_id" placeholder="material item id" class="input input-xs w-32" />
          <input name="amount" placeholder="amount" class="input input-xs w-20" />
          <button class="btn btn-xs">Set satchel</button>
        </form>
        <button class="btn btn-xs" phx-click="clear_cooldown" phx-target={@myself} id="tradeskill-clear-cooldown">
          Clear cooldown
        </button>
        <button :if={@data.current_craft} class="btn btn-xs" phx-click="clear_craft" phx-target={@myself}>
          Clear craft
        </button>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("set_xp", %{"tradeskill_id" => ts, "xp" => xp}, socket),
    do: act(socket, "tradeskill_xp", %{tradeskill_id: ts, xp: xp}, "XP set", &Admin.set_xp(&1, int(ts), int(xp)))

  def handle_event("teach", %{"schematic_id" => id}, socket),
    do: act(socket, "tradeskill_teach", %{schematic_id: id}, "Schematic taught", &Admin.teach(&1, int(id)))

  def handle_event("forget", %{"id" => id}, socket),
    do: act(socket, "tradeskill_forget", %{schematic_id: id}, "Schematic forgotten", &Admin.forget(&1, int(id)))

  def handle_event("satchel", %{"item_id" => item, "amount" => amount}, socket),
    do: act(socket, "tradeskill_satchel", %{item_id: item, amount: amount}, "Satchel set", &Admin.set_satchel(&1, int(item), int(amount)))

  def handle_event("clear_cooldown", _params, socket),
    do: act(socket, "tradeskill_cooldown", %{}, "Cooldown cleared", &Admin.clear_cooldown/1)

  def handle_event("clear_craft", _params, socket),
    do: act(socket, "tradeskill_craft_clear", %{}, "Craft cleared", &Admin.clear_craft/1)

  defp act(socket, action, details, done, fun) do
    if can_modify?(socket.assigns) do
      character = socket.assigns.character

      case fun.(character.id) do
        :ok ->
          Authorization.log_action(socket.assigns.admin, "character." <> action, "character", character.id, details)
          {:noreply, socket |> load() |> assign(notice: {:info, done})}

        {:error, reason} ->
          {:noreply, assign(socket, notice: {:error, "Refused: #{reason}"})}
      end
    else
      {:noreply, assign(socket, notice: {:error, "You may not change this"})}
    end
  end

  defp int(s) do
    case Integer.parse(to_string(s)) do
      {n, _} -> n
      :error -> 0
    end
  end
end
