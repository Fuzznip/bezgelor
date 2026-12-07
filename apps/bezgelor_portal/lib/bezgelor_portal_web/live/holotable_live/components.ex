defmodule BezgelorPortalWeb.HolotableLive.Components do
  @moduledoc "The parts of a Holotable instance page (`BezgelorPortalWeb.HolotableLive.Show`)."
  use BezgelorPortalWeb, :html

  alias BezgelorData.{Holotable, Names}
  alias BezgelorPortal.Holotable.{Draft, Video}

  attr :item, :map, required: true
  attr :selected, :boolean, default: false

  def marker(assigns) do
    ~H"""
    <button
      type="button"
      class={[
        "ht-item",
        marker_class(@item),
        @item.provenance == "guess" && "ht-guess",
        @item.unknown_level && "ht-unknown",
        @item.state && "ht-#{@item.state}",
        @item.needs_height && "ht-needs-height",
        @selected && "ht-selected"
      ]}
      style={"left:#{percent(@item.u)}%;top:#{percent(@item.v)}%"}
      title={@item.name}
      aria-label={@item.name}
      phx-click="select"
      phx-value-key={@item.key}
    >
    </button>
    """
  end

  defp marker_class(%{kind: :spawn, role: role}) when role in ["boss", "miniboss"],
    do: "ht-#{role}"

  defp marker_class(%{kind: kind}), do: "ht-#{kind}"

  # Three decimals of a percent is 2 mm on the widest map.
  defp percent(fraction), do: Float.round(fraction * 100, 3)

  def legend(assigns) do
    ~H"""
    <ul id="ht-legend" class="flex flex-wrap gap-x-3 gap-y-1 text-base-content/70">
      <li><span class="ht-key ht-boss"></span> boss</li>
      <li><span class="ht-key ht-miniboss"></span> miniboss</li>
      <li><span class="ht-key ht-spawn"></span> other creature</li>
      <li><span class="ht-key ht-door"></span> door</li>
      <li><span class="ht-key ht-objective"></span> objective</li>
      <li>dashed edge: our guess</li>
      <li>faded: level unknown</li>
      <li>green ring: your change</li>
      <li>red ring: you remove it</li>
    </ul>
    """
  end

  attr :selected, :map, default: nil
  attr :editable, :boolean, required: true
  attr :page, :map, required: true
  attr :pick, :any, required: true
  attr :query, :string, required: true
  attr :results, :list, required: true
  attr :mode, :any, required: true

  def detail(assigns) do
    ~H"""
    <section id="ht-detail" class="card card-border bg-base-200">
      <div class="card-body p-4 text-sm">
        <p :if={!@selected} class="text-base-content/70">
          Select something on the map to see what it is.
        </p>
        <div :if={@selected} class="space-y-2">
          <div class="flex justify-between gap-2">
            <h2 class="font-semibold">{@selected.name}</h2>
            <button
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="close"
              aria-label="Close details"
            >
              ✕
            </button>
          </div>
          <dl class="grid grid-cols-[auto_1fr] gap-x-3 gap-y-0.5">
            <dt class="text-base-content/70">What</dt>
            <dd>{what(@selected)}</dd>
            <%= for {label, id} <- @selected.creature_ids do %>
              <dt class="text-base-content/70">{label}</dt>
              <dd>{id}</dd>
            <% end %>
            <dt class="text-base-content/70">Position</dt>
            <dd class="tabular-nums">{position(@selected)}</dd>
            <%= for {label, value} <- @selected.facts do %>
              <dt class="text-base-content/70">{label}</dt>
              <dd class="break-words">{value}</dd>
            <% end %>
            <dt class="text-base-content/70">How sure</dt>
            <dd>{sure(@selected.provenance)}</dd>
          </dl>
          <p :if={@selected.unknown_level} class="text-warning">Its map level is unknown.</p>
          <p :if={@selected.state == :removed} class="text-error">Your draft removes this.</p>
          <p :if={@selected.basis} class="break-words text-base-content/70">{@selected.basis}</p>

          <div id="ht-actions" class="flex flex-wrap gap-1">
            <button :if={@editable} type="button" class="btn btn-xs" phx-click="confirm">
              It is right
            </button>
            <button
              :if={@editable}
              type="button"
              class="btn btn-xs"
              phx-click="mode"
              phx-value-mode="move"
            >
              Move
            </button>
            <button
              :if={@editable}
              type="button"
              class="btn btn-xs btn-error btn-outline"
              phx-click="remove"
            >
              Remove
            </button>
            <button type="button" class="btn btn-xs btn-ghost" phx-click="note_item">
              Add a note about it
            </button>
          </div>

          <details :if={@editable} id="ht-edit-box">
            <summary class="cursor-pointer">Edit it</summary>
            <div class="space-y-2 pt-2">
              <.creature_search
                :if={@mode == nil}
                pick={@pick}
                query={@query}
                results={@results}
                label="Change the creature"
              />
              <form method="post" id="ht-edit" phx-submit="edit" class="grid grid-cols-3 gap-1">
                <.field name="x" label="x" value={Enum.at(@selected.position, 0)} />
                <.field
                  name="y"
                  label="height"
                  value={if @selected.needs_height, do: "", else: Enum.at(@selected.position, 1)}
                />
                <.field name="z" label="z" value={Enum.at(@selected.position, 2)} />
                <.field name="yaw" label="facing °" value={@selected.entry["yaw"]} />
                <%= if @selected.kind == :spawn do %>
                  <.choice
                    name="role"
                    label="role"
                    value={@selected.entry["role"]}
                    options={Holotable.settings()["roles"]}
                  />
                  <.choice
                    name="encounter"
                    label="encounter"
                    value={@selected.entry["encounter"]}
                    options={@page.encounters}
                  />
                <% else %>
                  <.field
                    name="opens_on_objective"
                    label="opens on objective"
                    value={@selected.entry["opens_on_objective"]}
                  />
                <% end %>
                <button type="submit" class="btn btn-xs btn-primary col-span-3">
                  Apply to the draft
                </button>
              </form>
            </div>
          </details>
        </div>
      </div>
    </section>
    """
  end

  attr :videos, :list, required: true
  attr :video, :any, required: true
  attr :playing, :any, required: true

  def video_panel(assigns) do
    ~H"""
    <section id="ht-videos" class="card card-border bg-base-200">
      <div class="card-body gap-2 p-4 text-sm">
        <h2 class="font-semibold">Recording</h2>
        <ul :if={@videos != []} class="space-y-2">
          <li :for={video <- @videos} id={"ht-video-#{video["id"]}"} class="space-y-1">
            <div class="flex items-center justify-between gap-2">
              <label class="flex min-w-0 items-center gap-1">
                <input
                  type="radio"
                  name="ht-video-use"
                  class="radio radio-xs"
                  checked={@video == video["id"]}
                  phx-click="video_use"
                  phx-value-id={video["id"]}
                />
                <a href={video["url"]} target="_blank" rel="noopener noreferrer" class="link truncate">
                  {video["url"]}
                </a>
              </label>
              <button
                type="button"
                class="btn btn-ghost btn-xs"
                phx-click="video_remove"
                phx-value-id={video["id"]}
              >
                Remove
              </button>
            </div>
            <%= if youtube = Video.youtube_id(video["url"]) do %>
              <button
                :if={video["id"] not in @playing}
                type="button"
                class="btn btn-xs"
                phx-click="video_load"
                phx-value-id={video["id"]}
              >
                Load video (from YouTube)
              </button>
              <div
                :if={video["id"] in @playing}
                id={"ht-player-#{video["id"]}-#{youtube}"}
                phx-hook="HolotableVideo"
                phx-update="ignore"
                data-id={video["id"]}
                data-youtube={youtube}
                class="space-y-1"
              >
                <div class="aspect-video w-full overflow-hidden rounded">
                  <div data-ht-frame></div>
                </div>
                <button type="button" class="btn btn-xs btn-primary" data-ht-mark disabled>
                  Mark at current time
                </button>
              </div>
            <% end %>
          </li>
        </ul>
        <label :if={@videos != []} class="flex items-center gap-1">
          <input
            type="radio"
            name="ht-video-use"
            class="radio radio-xs"
            checked={@video == nil}
            phx-click="video_use"
            phx-value-id=""
          /> Cite no video
        </label>
        <form method="post" id="ht-video-add" phx-submit="video_add" class="flex gap-1">
          <input
            type="url"
            name="url"
            class="input input-sm w-full"
            placeholder="https:// link to a recording"
            aria-label="Video link"
          />
          <button type="submit" class="btn btn-sm">Add</button>
        </form>
      </div>
    </section>
    """
  end

  attr :evidence, :map, required: true
  attr :video, :any, required: true
  attr :at, :string, required: true

  def how_you_know(assigns) do
    ~H"""
    <section class="card card-border bg-base-200">
      <form
        method="post"
        id="ht-evidence"
        phx-change="evidence"
        phx-submit="evidence"
        class="card-body gap-2 p-4 text-sm"
      >
        <h2 class="font-semibold">How you know</h2>
        <div class="flex flex-wrap gap-4">
          <label class="flex items-center gap-1">
            <input
              type="radio"
              name="seen"
              value="reference"
              class="radio radio-xs"
              checked={@evidence["seen"] == "reference"}
            /> I saw it (a recording, a page, the game)
          </label>
          <label class="flex items-center gap-1">
            <input
              type="radio"
              name="seen"
              value="guess"
              class="radio radio-xs"
              checked={@evidence["seen"] == "guess"}
            /> It is my guess
          </label>
        </div>
        <label class="flex flex-col gap-1">
          Note or source <textarea
            name="note"
            maxlength="500"
            rows="2"
            class="textarea textarea-sm w-full"
            phx-debounce="300"
          >{@evidence["note"]}</textarea>
        </label>
        <.field
          name="height"
          label="Height read in game, if you have it (used for what you place or move)"
          value={@evidence["height"]}
        />
        <p class="text-base-content/70">
          These go with each change you make. To record without our dots swaying you, switch a layer off first:
          your change then says so.
        </p>
      </form>
      <form
        method="post"
        :if={@video}
        id="ht-at"
        phx-change="video_at"
        phx-submit="video_at"
        class="px-4 pb-4 text-sm"
      >
        <label class="flex items-center gap-2">
          Seen in the chosen video at
          <input
            type="text"
            name="at"
            value={@at}
            class="input input-xs w-24"
            placeholder="3:34"
            phx-debounce="300"
          />
        </label>
      </form>
    </section>
    """
  end

  attr :mode, :any, required: true
  attr :adding, :map, required: true
  attr :pick, :any, required: true
  attr :query, :string, required: true
  attr :results, :list, required: true
  attr :page, :map, required: true

  def add_panel(assigns) do
    ~H"""
    <section id="ht-add" class="card card-border bg-base-200">
      <div class="card-body gap-2 p-4 text-sm">
        <h2 class="font-semibold">Add something</h2>
        <div class="flex gap-1">
          <button
            :for={{mode, label} <- [{"spawn", "A creature"}, {"door", "A door"}, {"note", "A note"}]}
            type="button"
            class={["btn btn-xs", adding?(@mode, mode) && "btn-primary"]}
            phx-click="mode"
            phx-value-mode={mode}
          >
            {label}
          </button>
        </div>
        <%= if match?({:add, _}, @mode) do %>
          <.creature_search pick={@pick} query={@query} results={@results} label="Creature" />
          <form method="post" id="ht-adding" phx-change="adding" phx-submit="adding" class="grid grid-cols-3 gap-1">
            <%= if @mode == {:add, "spawn"} do %>
              <.choice
                name="role"
                label="role"
                value={@adding["role"]}
                options={Holotable.settings()["roles"]}
              />
              <.choice
                name="encounter"
                label="encounter"
                value={@adding["encounter"]}
                options={@page.encounters}
              />
            <% else %>
              <.field
                name="opens_on_objective"
                label="opens on objective"
                value={@adding["opens_on_objective"]}
              />
            <% end %>
            <.field name="yaw" label="facing °" value={@adding["yaw"]} />
          </form>
        <% end %>
      </div>
    </section>
    """
  end

  attr :pick, :any, required: true
  attr :query, :string, required: true
  attr :results, :list, required: true
  attr :label, :string, required: true

  defp creature_search(assigns) do
    ~H"""
    <div class="space-y-1">
      <form method="post" id="ht-search" phx-change="search" phx-submit="search">
        <label class="flex flex-col gap-1">
          {@label}
          <input
            type="search"
            name="q"
            value={@query}
            class="input input-sm w-full"
            placeholder="name or creature id"
            autocomplete="off"
            phx-debounce="250"
          />
        </label>
      </form>
      <p :if={@pick} id="ht-pick">Chosen: <strong>{elem(@pick, 1)}</strong> ({elem(@pick, 0)})</p>
      <ul :if={@results != []} id="ht-results" class="max-h-48 overflow-y-auto">
        <li :for={{id, name} <- @results}>
          <button type="button" class="link text-left" phx-click="pick" phx-value-id={id}>
            {name} ({id})
          </button>
        </li>
      </ul>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true

  defp field(assigns) do
    ~H"""
    <label class="flex flex-col gap-1">
      {@label}
      <input
        type="text"
        inputmode="decimal"
        name={@name}
        value={@value}
        class="input input-xs w-full"
        phx-debounce="300"
      />
    </label>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :options, :list, required: true

  defp choice(assigns) do
    ~H"""
    <label class="flex flex-col gap-1">
      {@label}
      <select name={@name} class="select select-xs w-full">
        <option value="" selected={@value in [nil, ""]}>none</option>
        <option
          :for={option <- with_current(@options, @value)}
          value={option}
          selected={option == @value}
        >
          {option}
        </option>
      </select>
    </label>
    """
  end

  defp with_current(options, value) when value in [nil, ""], do: options

  defp with_current(options, value),
    do: if(value in options, do: options, else: [value | options])

  attr :draft, :map, required: true
  attr :base, :map, required: true
  attr :problems, :list, required: true
  attr :summary, :any, required: true
  attr :proposal, :any, required: true

  def draft_panel(assigns) do
    ~H"""
    <section id="ht-draft" class="card card-border bg-base-200">
      <div class="card-body gap-2 p-4 text-sm">
        <h2 class="font-semibold">Your changes</h2>
        <p :if={@draft["changes"] == []} class="text-base-content/70">
          None yet. They are kept in this browser, and nothing reaches the server until a pull request is merged.
        </p>
        <form method="post" :if={@draft["changes"] != []} id="ht-title" phx-change="title" phx-submit="title">
          <label class="flex flex-col gap-1">
            Title
            <input
              type="text"
              name="title"
              maxlength="200"
              value={@draft["title"]}
              class="input input-sm w-full"
              phx-debounce="300"
              placeholder="What this changes"
            />
          </label>
        </form>
        <ol :if={@draft["changes"] != []} id="ht-changes" class="max-h-72 space-y-1 overflow-y-auto">
          <li
            :for={{change, index} <- Enum.with_index(@draft["changes"])}
            id={"ht-change-#{index}"}
            class="border-b border-base-300 pb-1"
          >
            <div class="flex justify-between gap-2">
              <span>
                {describe(change, @base)}
                <button
                  :if={cited = cited(change, @draft)}
                  type="button"
                  class="link"
                  phx-click="video_seek"
                  phx-value-id={cited.id}
                  phx-value-seconds={cited.seconds}
                >
                  at {Video.clock(cited.seconds)}
                </button>
              </span>
              <button
                type="button"
                class="btn btn-ghost btn-xs"
                phx-click="undo"
                phx-value-index={index}
              >
                Undo
              </button>
            </div>
            <form
              method="post"
              :if={needs_height?(change)}
              id={"ht-height-#{index}"}
              phx-submit="height"
              class="flex items-center gap-1"
            >
              <span class="text-warning">Needs a height</span>
              <input type="hidden" name="index" value={index} />
              <input
                type="text"
                inputmode="decimal"
                name="y"
                class="input input-xs w-24"
                aria-label="Height"
              />
              <button type="submit" class="btn btn-xs">Set</button>
            </form>
          </li>
        </ol>

        <div :if={@problems != []} id="ht-problems" class="alert alert-warning flex-col items-start">
          <span class="font-semibold">Not ready to propose:</span>
          <ul class="list-disc pl-4">
            <li :for={problem <- @problems}>{problem}</li>
          </ul>
        </div>
        <details :if={@summary} id="ht-summary-box">
          <summary class="cursor-pointer">What a reviewer reads</summary>
          <pre id="ht-summary" class="mt-1 max-h-60 overflow-auto whitespace-pre-wrap text-xs">{@summary}</pre>
          <button
            type="button"
            id="ht-copy-summary"
            class="btn btn-xs"
            phx-hook="HolotableCopy"
            data-copy="#ht-summary"
          >
            Copy
          </button>
        </details>

        <div :if={@proposal} id="ht-propose" class="space-y-1 rounded border border-base-300 p-2">
          <span class="font-semibold">Propose it</span>
          <p :if={@proposal.filled}>
            GitHub opens with the file filled in: choose “Propose changes”, then open the pull request.
          </p>
          <p :if={!@proposal.filled}>
            This file is too long for a link: copy it, open GitHub, paste it in, then choose “Propose changes”.
          </p>
          <p class="text-base-content/70">Paste “What a reviewer reads” into the pull request.</p>
          <pre id="ht-file" class="sr-only">{Draft.encode(@draft)}</pre>
          <div class="flex flex-wrap gap-1">
            <button
              type="button"
              id="ht-copy-file"
              class="btn btn-xs"
              phx-hook="HolotableCopy"
              data-copy="#ht-file"
            >
              Copy the file
            </button>
            <a
              id="ht-github"
              class="btn btn-xs btn-primary"
              href={@proposal.url}
              target="_blank"
              rel="noopener noreferrer"
            >
              Propose on GitHub
            </a>
          </div>
          <p class="break-all text-xs text-base-content/50">{@proposal.path}</p>
        </div>

        <div class="flex flex-wrap gap-1">
          <button
            type="button"
            id="ht-download"
            class="btn btn-sm"
            phx-click="download"
            disabled={@draft["changes"] == []}
          >
            Download
          </button>
          <button
            type="button"
            class="btn btn-sm btn-ghost"
            phx-click="discard"
            data-confirm="Throw away this draft?"
            disabled={@draft["changes"] == []}
          >
            Discard
          </button>
        </div>
        <label class="flex flex-col gap-1">
          Load a change file
          <input
            type="file"
            id="ht-load"
            accept=".json,application/json"
            class="file-input file-input-sm w-full"
            phx-hook="HolotableFile"
            data-busy={to_string(@draft["changes"] != [])}
          />
        </label>
      </div>
    </section>
    """
  end

  attr :objectives, :list, required: true

  def objectives(assigns) do
    ~H"""
    <section :if={@objectives != []} id="ht-objectives">
      <h2 class="font-semibold">Objectives</h2>
      <ul class="max-h-96 overflow-y-auto text-sm">
        <li :for={objective <- @objectives} class="border-b border-base-300 py-1">
          <button
            :if={objective.position}
            type="button"
            class="link text-left"
            phx-click="select"
            phx-value-key={objective.key}
          >
            {objective.text}
          </button>
          <span :if={!objective.position}>
            {objective.text} <span class="text-base-content/50">(no position)</span>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  # -- words ---------------------------------------------------------------------------

  @doc "One change in a line, for the draft's list."
  def describe(%{"op" => "note"} = change, _base),
    do: "Note: #{get_in(change, ["evidence", "note"])}"

  def describe(%{"op" => op, "kind" => kind} = change, base) do
    name = subject_name(change, base)

    case op do
      "add" ->
        "Add #{kind}: #{name}"

      "update" ->
        "Change #{kind} #{name}: #{change["set"] |> Map.keys() |> Enum.map_join(", ", &String.replace(&1, "_", " "))}"

      "remove" ->
        "Remove #{kind} #{name}"

      "confirm" ->
        "#{String.capitalize(kind)} #{name} is right"
    end
  end

  defp subject_name(change, base) do
    entry =
      change["kind"] == "spawn" && Enum.find(base["spawns"] || [], &(&1["id"] == change["id"]))

    id =
      get_in(change, ["set", "creature_id"]) || get_in(change, ["was", "creature_id"]) ||
        (entry && entry["creature_id"])

    case id do
      %{} = ids -> Names.name(:creature, ids["normal"] || ids["veteran"])
      id when is_integer(id) -> Names.name(:creature, id)
      _ -> change["id"] || ""
    end
  end

  # The video time a change cites, when it has one.
  defp cited(%{"evidence" => %{"video" => id, "seconds" => seconds}}, draft)
       when is_integer(seconds),
       do: if(Map.has_key?(Holotable.videos(draft), id), do: %{id: id, seconds: seconds})

  defp cited(_, _), do: nil

  defp needs_height?(%{"set" => %{"position" => [_, nil, _]}}), do: true
  defp needs_height?(_), do: false

  defp adding?({:add, kind}, kind), do: true
  defp adding?(:note, "note"), do: true
  defp adding?(_, _), do: false

  defp position(%{needs_height: true, position: [x, _, z]}), do: "#{x}, no height, #{z}"
  defp position(%{position: position}), do: Enum.join(position, ", ")

  defp what(%{kind: :spawn, role: nil}), do: "Spawn"
  defp what(%{kind: :spawn, role: role}), do: "Spawn (#{role})"
  defp what(%{kind: :door}), do: "Door"
  defp what(%{kind: :objective}), do: "Objective"

  defp sure("reference"), do: "reference: taken from a retail source"
  defp sure("derived"), do: "derived: worked out from client data"
  defp sure("guess"), do: "guess: our own placement"
  defp sure(_), do: "not stated"
end
