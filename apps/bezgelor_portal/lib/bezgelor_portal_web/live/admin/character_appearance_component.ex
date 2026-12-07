defmodule BezgelorPortalWeb.Admin.CharacterAppearanceComponent do
  @moduledoc """
  The Costumes and Pets tabs of the character page (admin: viewer `:admin`; the
  player portal's read-only view: viewer `:player`).

  **Costumes** (section `:wardrobe`): the character's saved costumes with their
  pieces and dyes, which one is worn, how many slots it has and how many items the
  account has unlocked; the account's unlocked **dyes**. An admin with
  `collections.grant_costumes` can clear all the costumes (an online player's
  look changes at once) and unlock or revoke dyes.

  **Pets** (section `:pets`): the character's vanity pets, pet flair and named
  pets. An admin with `collections.grant_mounts` can teach or forget a vanity pet
  and unlock flair (an online player learns it at once).

  Every change is written to the audit log (`character.costume_clear`,
  `account.dye_unlock`, `account.dye_revoke`, `character.pet_grant`,
  `character.pet_revoke`, `character.pet_flair_grant`).
  """
  use BezgelorPortalWeb, :live_component

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Portal

  @costume_permission "collections.grant_costumes"
  @pet_permission "collections.grant_mounts"

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:viewer, fn -> :admin end)
      |> assign_new(:notice, fn -> nil end)

    {:ok, load(socket)}
  end

  defp load(socket) do
    character = socket.assigns.character

    case socket.assigns.section do
      :wardrobe ->
        assign(socket,
          wardrobe: Portal.character_wardrobe(character, Portal.costume_cap(character)),
          dyes: Portal.account_dyes(character.account_id),
          dye_count: Portal.dye_count()
        )

      :pets ->
        assign(socket, pets: Portal.character_pets(character))
    end
  end

  defp can?(assigns, permission), do: assigns.viewer == :admin and permission in assigns.permissions

  @impl true
  def render(%{section: :wardrobe} = assigns) do
    assigns = assign(assigns, can: can?(assigns, @costume_permission))

    ~H"""
    <div id="wardrobe" class="space-y-6">
      <div :if={@notice} id="appearance-notice" class={"alert py-2 #{notice_class(@notice)}"}>{elem(@notice, 1)}</div>
      <p :if={@viewer == :admin and not @can} class="text-xs text-warning">Read only (needs collections.grant_costumes)</p>

      <div class="stats shadow">
        <div class="stat">
          <div class="stat-title">Costume slots</div>
          <div class="stat-value text-2xl" id="costume-slots">{@wardrobe.slots}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Costumes saved</div>
          <div class="stat-value text-2xl" id="costume-count">{length(@wardrobe.costumes)}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Items unlocked (account)</div>
          <div class="stat-value text-2xl" id="unlocked-items">{@wardrobe.unlocked_items}</div>
        </div>
      </div>

      <div>
        <div class="flex items-center gap-3">
          <h3 class="font-semibold">Costumes</h3>
          <button
            :if={@can and @wardrobe.costumes != []}
            id="clear-costumes"
            class="btn btn-xs btn-outline btn-error"
            phx-click="clear_costumes"
            phx-target={@myself}
            data-confirm="Delete all of this character's costumes?"
          >
            Clear all
          </button>
        </div>
        <p :if={@wardrobe.costumes == []} class="text-base-content/50" id="no-costumes">No costumes saved.</p>
        <div :for={c <- @wardrobe.costumes} id={"costume-#{c.index}"} class="mt-2 p-3 rounded bg-base-200">
          <div class="font-medium">
            Costume {c.index + 1}
            <span :if={c.worn?} class="badge badge-success badge-sm">worn</span>
          </div>
          <ul class="text-sm">
            <li :for={p <- c.pieces}>
              {p.slot}: {p.item}
              <span :if={p.dye != [0, 0, 0]} class="font-mono text-xs">dye ramps {Enum.join(p.dye, "/")}</span>
            </li>
          </ul>
        </div>
      </div>

      <div>
        <h3 class="font-semibold">Dyes (account) <span class="text-sm font-normal" id="dye-count">{length(@dyes)} of {@dye_count}</span></h3>
        <div :if={@can} class="flex gap-2 mt-1">
          <button id="unlock-all-dyes" class="btn btn-xs btn-outline" phx-click="unlock_dyes" phx-target={@myself}>Unlock all</button>
          <form method="post" id="dye-form" phx-submit="unlock_dye" phx-target={@myself} class="flex gap-1">
            <input type="number" name="entry_id" placeholder="dye entry id" class="input input-bordered input-xs w-32" />
            <button class="btn btn-xs btn-outline">Unlock</button>
          </form>
        </div>
        <div class="flex flex-wrap gap-1 mt-2" id="dye-list">
          <span :for={d <- @dyes} class="badge badge-outline gap-1" id={"dye-#{d.entry_id}"}>
            {d.name}
            <button :if={@can} class="text-error" phx-click="revoke_dye" phx-target={@myself} phx-value-id={d.entry_id} title="Revoke">x</button>
          </span>
        </div>
      </div>
    </div>
    """
  end

  def render(%{section: :pets} = assigns) do
    assigns = assign(assigns, can: can?(assigns, @pet_permission))

    ~H"""
    <div id="pets" class="space-y-6">
      <div :if={@notice} id="appearance-notice" class={"alert py-2 #{notice_class(@notice)}"}>{elem(@notice, 1)}</div>
      <p :if={@viewer == :admin and not @can} class="text-xs text-warning">Read only (needs collections.grant_mounts)</p>

      <div>
        <h3 class="font-semibold">Vanity pets <span class="text-sm font-normal" id="pet-count">{length(@pets.vanity)}</span></h3>
        <p :if={@pets.vanity == []} class="text-base-content/50" id="no-pets">No vanity pets learned.</p>
        <ul id="pet-list">
          <li :for={p <- @pets.vanity} id={"pet-#{p.spell4_id}"} class="flex items-center gap-2">
            {p.name} <span class="font-mono text-xs">(spell {p.spell4_id})</span>
            <button :if={@can} class="btn btn-xs btn-outline btn-error" phx-click="revoke_pet" phx-target={@myself}
              phx-value-id={p.spell4_id} data-confirm="Make the character forget this pet?">Forget</button>
          </li>
        </ul>
        <form method="post" :if={@can} id="pet-form" phx-submit="grant_pet" phx-target={@myself} class="flex gap-1 mt-2">
          <input type="number" name="spell4_id" placeholder="pet spell (Spell4 id)" class="input input-bordered input-xs w-48" />
          <button class="btn btn-xs btn-outline">Teach</button>
        </form>
      </div>

      <div>
        <h3 class="font-semibold">Pet flair <span class="text-sm font-normal" id="flair-count">{length(@pets.flair)} of 336</span></h3>
        <p class="font-mono text-xs" id="flair-list">{Enum.join(@pets.flair, ", ")}</p>
        <form method="post" :if={@can} id="flair-form" phx-submit="grant_flair" phx-target={@myself} class="flex gap-1 mt-2">
          <input type="number" name="flair_id" placeholder="PetFlair id" class="input input-bordered input-xs w-40" />
          <button class="btn btn-xs btn-outline">Unlock</button>
        </form>
      </div>

      <div>
        <h3 class="font-semibold">Named and decorated pets</h3>
        <p :if={@pets.customisations == []} class="text-base-content/50">None.</p>
        <ul id="customisations">
          <li :for={c <- @pets.customisations}>
            {pet_type(c.type)} {c.object_id}: "{c.name}" flair {Enum.join(c.flairs, "/")}
          </li>
        </ul>
      </div>
    </div>
    """
  end

  defp pet_type(0), do: "Scanbot"
  defp pet_type(1), do: "Ground mount"
  defp pet_type(2), do: "Hoverboard"
  defp pet_type(_), do: "Pet"

  defp notice_class({:info, _}), do: "alert-success"
  defp notice_class({:error, _}), do: "alert-error"

  # -- events -----------------------------------------------------------------------

  @impl true
  def handle_event("clear_costumes", _params, socket) do
    if can?(socket.assigns, @costume_permission) do
      character = socket.assigns.character
      count = Portal.clear_costumes(character.id)
      audit(socket, "character.costume_clear", "character", character.id, %{deleted: count})
      {:noreply, notify(socket, {:info, "Deleted #{count} costumes"})}
    else
      {:noreply, notify(socket, {:error, "You may not change costumes"})}
    end
  end

  def handle_event("unlock_dyes", _params, socket) do
    if can?(socket.assigns, @costume_permission) do
      account_id = socket.assigns.character.account_id
      count = Portal.unlock_dye(account_id, :all)
      audit(socket, "account.dye_unlock", "account", account_id, %{all: true, unlocked: count})
      {:noreply, notify(socket, {:info, "Unlocked #{count} dyes"})}
    else
      {:noreply, notify(socket, {:error, "You may not change dyes"})}
    end
  end

  def handle_event("unlock_dye", %{"entry_id" => id}, socket) do
    with true <- can?(socket.assigns, @costume_permission),
         {entry, ""} <- Integer.parse(id) do
      account_id = socket.assigns.character.account_id
      case Portal.unlock_dye(account_id, entry) do
        1 ->
          audit(socket, "account.dye_unlock", "account", account_id, %{entry_id: entry})
          {:noreply, notify(socket, {:info, "Dye #{entry} unlocked"})}

        _ ->
          {:noreply, notify(socket, {:error, "Dye #{entry} was already unlocked or is not a dye"})}
      end
    else
      false -> {:noreply, notify(socket, {:error, "You may not change dyes"})}
      _ -> {:noreply, notify(socket, {:error, "Enter a dye entry id"})}
    end
  end

  def handle_event("revoke_dye", %{"id" => id}, socket) do
    with true <- can?(socket.assigns, @costume_permission),
         {entry, ""} <- Integer.parse(id),
         true <- Portal.revoke_dye(socket.assigns.character.account_id, entry) do
      audit(socket, "account.dye_revoke", "account", socket.assigns.character.account_id, %{entry_id: entry})
      {:noreply, notify(socket, {:info, "Dye #{entry} revoked (the client forgets it at the next login)"})}
    else
      _ -> {:noreply, notify(socket, {:error, "Could not revoke that dye"})}
    end
  end

  def handle_event("grant_pet", %{"spell4_id" => id}, socket) do
    with true <- can?(socket.assigns, @pet_permission),
         {spell, ""} <- Integer.parse(id),
         :ok <- Portal.grant_pet(socket.assigns.character, spell) do
      audit(socket, "character.pet_grant", "character", socket.assigns.character.id, %{spell4_id: spell})
      # An online player learns it through the zone: give it a moment.
      {:noreply, notify(socket, {:info, "Pet spell #{spell} taught"})}
    else
      false -> {:noreply, notify(socket, {:error, "You may not change pets"})}
      {:error, reason} -> {:noreply, notify(socket, {:error, "Refused: #{reason}"})}
      _ -> {:noreply, notify(socket, {:error, "Enter a Spell4 id"})}
    end
  end

  def handle_event("revoke_pet", %{"id" => id}, socket) do
    with true <- can?(socket.assigns, @pet_permission),
         {spell, ""} <- Integer.parse(id),
         true <- Portal.revoke_pet(socket.assigns.character.id, spell) do
      audit(socket, "character.pet_revoke", "character", socket.assigns.character.id, %{spell4_id: spell})
      {:noreply, notify(socket, {:info, "Pet forgotten (the client forgets it at the next login)"})}
    else
      _ -> {:noreply, notify(socket, {:error, "Could not make the character forget that pet"})}
    end
  end

  def handle_event("grant_flair", %{"flair_id" => id}, socket) do
    with true <- can?(socket.assigns, @pet_permission),
         {flair, ""} <- Integer.parse(id),
         :ok <- Portal.grant_flair(socket.assigns.character, flair) do
      audit(socket, "character.pet_flair_grant", "character", socket.assigns.character.id, %{flair_id: flair})
      {:noreply, notify(socket, {:info, "Flair #{flair} unlocked"})}
    else
      false -> {:noreply, notify(socket, {:error, "You may not change pets"})}
      {:error, reason} -> {:noreply, notify(socket, {:error, "Refused: #{reason}"})}
      _ -> {:noreply, notify(socket, {:error, "Enter a PetFlair id"})}
    end
  end

  defp audit(socket, action, target_type, target_id, details),
    do: Authorization.log_action(socket.assigns.admin, action, target_type, target_id, details)

  defp notify(socket, notice), do: socket |> load() |> assign(notice: notice)
end
