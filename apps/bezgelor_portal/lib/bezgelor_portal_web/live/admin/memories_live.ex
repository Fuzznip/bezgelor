defmodule BezgelorPortalWeb.Admin.MemoriesLive do
  @moduledoc """
  What players remember of the original game, recorded with `/c remember`, for staff
  (`memories.view`; marking one reviewed, used or dismissed needs `memories.review`). A memory is
  a lead for the ground-truth workflow, not a fact (docs/design/player-commands.md): the list
  groups what is waiting by creature, quest and zone, and the detail page shows the text, where the
  player stood and the labelled guesses in `docs/community/wildstar-delta.md` the memory touches
  (the same matching as `mix bezgelor.memories`).

  The memory holds player data, so **opening one is audited** (`memories.view_memory`, with the
  id) and so is every review (`memories.review`). The list shows no context.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Authorization, PlayerMemories}
  alias BezgelorDb.Schema.PlayerMemory
  alias BezgelorWorld.Memory.Triage

  @per_page 50
  @statuses PlayerMemory.statuses()

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Player memories",
       statuses: @statuses,
       params: %{},
       memories: [],
       counts: %{},
       groups: [],
       memory: nil,
       guesses: [],
       notice: nil,
       can_review: Authorization.has_permission?(socket.assigns.current_account, "memories.review")
     ), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    with {int, ""} <- Integer.parse(id),
         %PlayerMemory{} = memory <- PlayerMemories.get(int) do
      Authorization.log_action(socket.assigns.current_account, "memories.view_memory", "player_memory", memory.id, %{status: memory.status})
      {:noreply, assign(socket, memory: memory, guesses: guesses(memory), page_title: "Memory #{memory.id}")}
    else
      _ -> {:noreply, socket |> assign(memory: nil) |> put_flash(:error, "No such memory") |> push_patch(to: ~p"/admin/memories")}
    end
  end

  def handle_params(params, _uri, socket) do
    params = Map.take(params, ~w(status))
    {:noreply, socket |> assign(params: params, memory: nil, page_title: "Player memories") |> load()}
  end

  @impl true
  def handle_event("filter", form, socket) do
    params = form |> Map.take(~w(status)) |> Enum.reject(fn {_k, v} -> v == "" end) |> Map.new()
    {:noreply, push_patch(socket, to: ~p"/admin/memories?#{params}")}
  end

  def handle_event("review", %{"status" => status, "note" => note}, socket) do
    memory = socket.assigns.memory

    cond do
      not socket.assigns.can_review ->
        {:noreply, assign(socket, notice: {:error, "You may not review memories (memories.review)"})}

      is_nil(memory) or status not in @statuses ->
        {:noreply, socket}

      true ->
        case PlayerMemories.review(memory, %{status: status, review_note: String.trim(note), reviewed_by: socket.assigns.current_account.id}) do
          {:ok, memory} ->
            Authorization.log_action(socket.assigns.current_account, "memories.review", "player_memory", memory.id, %{status: status})
            {:noreply, assign(socket, memory: memory, notice: {:info, "Marked #{status}"})}

          {:error, _} ->
            {:noreply, assign(socket, notice: {:error, "Could not save the review"})}
        end
    end
  end

  defp load(socket) do
    filters = for {"status", v} <- socket.assigns.params, do: {:status, v}
    memories = PlayerMemories.list([limit: @per_page] ++ filters)
    groups = PlayerMemories.unreviewed() |> Triage.group() |> Enum.filter(&(length(&1.memories) > 1)) |> Enum.take(12)
    assign(socket, memories: memories, counts: PlayerMemories.status_counts(), groups: groups)
  end

  # The guess bullets of the delta document this memory touches (empty when the document is absent).
  defp guesses(memory), do: Triage.guesses_for(memory, Triage.guess_index(delta_path()))

  defp delta_path do
    candidates = [
      Path.join(File.cwd!(), "docs/community/wildstar-delta.md"),
      Path.expand("../../docs/community/wildstar-delta.md", File.cwd!())
    ]

    Enum.find(candidates, hd(candidates), &File.exists?/1)
  end

  @impl true
  def render(%{memory: %PlayerMemory{}} = assigns) do
    ~H"""
    <div class="space-y-4">
      <.link patch={~p"/admin/memories"} class="link link-hover text-sm">&larr; All memories</.link>
      <div class="flex items-center gap-3">
        <h1 class="text-2xl font-bold">Memory {@memory.id}</h1>
        <span class={["badge", status_class(@memory.status)]} id="memory-status">{@memory.status}</span>
      </div>
      <p class="text-base-content/70 text-sm">
        {Calendar.strftime(@memory.inserted_at, "%Y-%m-%d %H:%M UTC")} &middot;
        <a :if={@memory.character_id} href={"/admin/characters/#{@memory.character_id}"} class="link">{@memory.character_name}</a>
      </p>

      <div :if={@notice} class={["alert", elem(@notice, 0) == :error && "alert-error", elem(@notice, 0) == :info && "alert-info"]}>
        {elem(@notice, 1)}
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">What the player remembers</h2>
          <p class="whitespace-pre-wrap" id="memory-text">{@memory.text}</p>
          <p class="text-sm text-base-content/70">A lead, not a fact: look for a second source before any data changes.</p>
        </div>
      </div>

      <div class="card bg-base-100 shadow" id="memory-where">
        <div class="card-body text-sm">
          <h2 class="card-title">Where and about what</h2>
          <p>
            {get_in(@memory.context, ["world", "zone_name"]) || "zone #{@memory.zone_id}"} (world {@memory.world_id}, zone {@memory.zone_id}, instance {@memory.instance_id})
            at {Enum.join(Enum.map([@memory.position_x, @memory.position_y, @memory.position_z], &(&1 && Float.round(&1, 1))), ", ")}
          </p>
          <p :if={@memory.target_creature_id}>Target: {@memory.target_name} (creature {@memory.target_creature_id})</p>
          <p :if={@memory.encounter_id}>Nearest boss: {@memory.encounter_name} (creature {@memory.encounter_creature_id}, {@memory.encounter_id})</p>
          <p :if={@memory.quest_id}>Quest: {get_in(@memory.context, ["quest", "title"])} (id {@memory.quest_id}, {get_in(@memory.context, ["quest", "state"])})</p>
          <p>Server {@memory.server_version}</p>
        </div>
      </div>

      <div class="card bg-base-100 shadow" id="memory-guesses">
        <div class="card-body text-sm">
          <h2 class="card-title">Labelled guesses it touches</h2>
          <p :if={@guesses == []} class="text-base-content/50">None found in the delta document.</p>
          <ul class="list-disc pl-5">
            <li :for={g <- @guesses}>[{g.section}] ({g.term}) {String.slice(g.text, 0, 200)}</li>
          </ul>
        </div>
      </div>

      <div class="card bg-base-100 shadow" :if={@can_review}>
        <div class="card-body">
          <h2 class="card-title">Review</h2>
          <form method="post" phx-submit="review" id="review-form" class="flex flex-col gap-2">
            <select name="status" class="select select-bordered select-sm w-48">
              <option :for={s <- @statuses} value={s} selected={@memory.status == s}>{s}</option>
            </select>
            <textarea name="note" class="textarea textarea-bordered" rows="3" placeholder="What you checked, and what you found">{@memory.review_note}</textarea>
            <button class="btn btn-sm btn-primary w-32">Save review</button>
          </form>
        </div>
      </div>
      <p :if={@memory.review_note && !@can_review} class="text-sm">Review note: {@memory.review_note}</p>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <div class="space-y-4">
      <div>
        <h1 class="text-2xl font-bold">Player memories</h1>
        <p class="text-base-content/70">
          What players remember of the original game, recorded with <SiteComponents.game_command>/c remember</SiteComponents.game_command>. Leads for the ground-truth workflow;
          <code>mix bezgelor.memories</code> lists them by creature, quest and zone and flags those that touch a labelled guess.
        </p>
      </div>

      <div class="flex gap-2 flex-wrap text-sm" id="status-counts">
        <span :for={s <- @statuses} class={["badge", status_class(s)]}>{s}: {Map.get(@counts, s, 0)}</span>
      </div>

      <div :if={@groups != []} class="card bg-base-100 shadow" id="memory-groups">
        <div class="card-body text-sm">
          <h2 class="card-title">Several memories about the same thing (unreviewed)</h2>
          <ul class="list-disc pl-5">
            <li :for={g <- @groups}>{g.kind}: {g.label}, {length(g.memories)} memories</li>
          </ul>
        </div>
      </div>

      <form method="post" phx-change="filter" class="flex gap-2">
        <select name="status" class="select select-bordered select-sm">
          <option value="">Any status</option>
          <option :for={s <- @statuses} value={s} selected={@params["status"] == s}>{s}</option>
        </select>
      </form>

      <div class="overflow-x-auto">
        <table class="table table-sm" id="memories">
          <thead>
            <tr><th>#</th><th>When</th><th>Status</th><th>About</th><th>Character</th><th>Text</th></tr>
          </thead>
          <tbody>
            <tr :for={m <- @memories} id={"memory-#{m.id}"}>
              <td><.link patch={~p"/admin/memories/#{m.id}"} class="link link-primary">{m.id}</.link></td>
              <td class="whitespace-nowrap">{Calendar.strftime(m.inserted_at, "%m-%d %H:%M")}</td>
              <td><span class={["badge badge-sm", status_class(m.status)]}>{m.status}</span></td>
              <td>{about(m)}</td>
              <td>{m.character_name}</td>
              <td class="max-w-md truncate">{m.text}</td>
            </tr>
          </tbody>
        </table>
        <p :if={@memories == []} class="text-base-content/50 py-4">No memories match.</p>
      </div>
    </div>
    """
  end

  defp about(m) do
    m.target_name || m.encounter_name || get_in(m.context, ["quest", "title"]) || get_in(m.context, ["world", "zone_name"]) || "zone #{m.zone_id}"
  end

  defp status_class("new"), do: "badge-info"
  defp status_class("reviewed"), do: "badge-ghost"
  defp status_class("used"), do: "badge-success"
  defp status_class(_), do: "badge-neutral"
end
