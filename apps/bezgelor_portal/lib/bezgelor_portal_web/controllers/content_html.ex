defmodule BezgelorPortalWeb.ContentHTML do
  @moduledoc """
  This module contains pages rendered by ContentController.
  """
  use BezgelorPortalWeb, :html

  embed_templates "content_html/*"

  # The release notes page: each section's icon and its colour class (assets/css/site.css).
  defp section_icon(:new), do: "hero-sparkles"
  defp section_icon(:improved), do: "hero-arrow-up-circle"
  defp section_icon(:fixed), do: "hero-wrench-screwdriver"
  defp section_icon(:known_issues), do: "hero-exclamation-triangle"

  defp section_class(:new), do: "rel-new"
  defp section_class(:improved), do: "rel-improved"
  defp section_class(:fixed), do: "rel-fixed"
  defp section_class(:known_issues), do: "rel-known"

  attr :entry, :map, required: true

  # One release: its version and date on a plate at the left (on a phone, above), then its sections.
  # The release notes page shows it open or inside the "Earlier releases" block.
  defp release_entry(assigns) do
    ~H"""
    <article id={"release-#{@entry.date}"} class="release">
      <div class="rel-plate">
        <%= if @entry.version do %>
          <span class="rel-ver">{@entry.version}</span>
        <% else %>
          <span class="rel-ver patch hud">Update</span>
        <% end %>
        <time datetime={@entry.date} class="hud rel-date">
          {SiteComponents.release_date(@entry.date)}
        </time>
      </div>
      <div class="rel-body">
        <h2>{@entry.title}</h2>

        <section :for={section <- @entry.sections} class={["rel-sec", section_class(section.key)]}>
          <h3 class="hud">
            <.icon name={section_icon(section.key)} class="size-5 shrink-0" />
            {section.label}
          </h3>
          <ul>
            <li :for={item <- section.items}>
              <span :if={item.field_kit} class="kit">Field Kit {item.field_kit}</span>
              {item.text}
              <%!-- The text sits right against the tag's edges: a space inside the tag lets the line break
                   after its left border and leave a sliver of the tag at the end of the line. --%>
              <span :if={item.credit} class="credit">{item.credit}</span>
            </li>
          </ul>
        </section>
      </div>
    </article>
    """
  end
end
