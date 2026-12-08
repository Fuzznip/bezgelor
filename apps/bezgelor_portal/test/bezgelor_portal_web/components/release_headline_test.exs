defmodule BezgelorPortalWeb.ReleaseHeadlineTest do
  @moduledoc """
  The release box on the home page (`id="release-note"`) shows the current release's headline, the
  title of its entry in the release notes, beside the version tag, both linking to that release on the
  release notes page. A title over 140 characters is cut at a word boundary with an ellipsis; an entry
  without a title (or no numbered release at all) keeps the old fixed text.
  """
  use BezgelorPortalWeb.ConnCase, async: true
  @moduletag :no_client_data

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias BezgelorPortalWeb.SiteComponents

  @static "Every level and instance is open to play."
  @title "Fall damage, Protogames Academy and Stormtalon's Lair bosses, Crafting Voucher turn-ins, " <>
           "lighter busy zones, and community fixes"
  @href "/community/release-notes#release-2026-12-08"

  defp release(title),
    do: %{
      version: "1.1.5",
      date: "2026-12-08",
      date_label: "8 December 2026",
      href: @href,
      title: title
    }

  defp text(html),
    do: html |> String.replace(~r/<[^>]+>/, " ") |> String.replace(~r/\s+/, " ") |> String.trim()

  defp unescape(text), do: String.replace(text, "&#39;", "'")

  describe "the release box" do
    test "shows the release's headline, linked to its notes, in place of the fixed text" do
      html = render_component(&SiteComponents.release_note/1, release: release(@title))

      assert html =~ ~s(id="release-note")
      assert html =~ ~s(<a href="#{@href}" class="hud tag">Release 1.1.5</a>)
      assert unescape(text(html)) == "Release 1.1.5 " <> @title
      assert [_] = Regex.scan(~r/class="release-headline"/, html)
      [_, headline] = String.split(html, ~s(class="release-headline"), parts: 2)
      [headline | _] = String.split(headline, "</p>", parts: 2)
      assert headline =~ ~s(href="#{@href}")
      refute html =~ @static
      refute html =~ "/c bug"
    end

    test "keeps the fixed text when the entry has no title" do
      for title <- [nil, "", "   "] do
        html = render_component(&SiteComponents.release_note/1, release: release(title))

        assert html =~ ~s(<a href="#{@href}" class="hud tag">Release 1.1.5</a>), inspect(title)
        assert html =~ @static, inspect(title)
        assert html =~ ~s(href="/community/docs/roadmap"), inspect(title)
        assert html =~ "/c bug", inspect(title)
        refute html =~ "release-headline", inspect(title)
      end
    end

    test "keeps the fixed text, without a tag, when no release has a number" do
      html = render_component(&SiteComponents.release_note/1, release: nil)

      assert html =~ @static
      refute html =~ "hud tag"
      refute html =~ "release-headline"
    end

    test "cuts a title over 140 characters at a word boundary, with an ellipsis, and keeps the link" do
      long =
        "Creature abilities, cross-faction groups, the retail store, triggered AMPs, damage over time " <>
          "that ticks, ships from the capitals, and quest fixes everywhere on Nexus"

      assert String.length(long) > 140

      html = render_component(&SiteComponents.release_note/1, release: release(long))
      "Release 1.1.5 " <> shown = unescape(text(html))

      assert String.ends_with?(shown, "…")
      cut = String.trim_trailing(shown, "…")
      assert String.length(shown) <= 141
      assert String.starts_with?(long, cut)
      # the cut falls between two words, with no dangling comma before the ellipsis
      assert String.at(long, String.length(cut)) == " "
      refute String.ends_with?(cut, [",", " ", ":", ";"])
      # the whole title stays readable on hover, and the headline still links to the notes
      assert html =~ ~s(title="#{String.replace(long, "'", "&#39;")}")
      [_, headline] = String.split(html, ~s(class="release-headline"), parts: 2)
      assert headline =~ ~s(href="#{@href}")
      refute html =~ @static
    end

    test "a title of 140 characters or fewer is shown whole" do
      exact = String.duplicate("abcd ", 28) |> String.slice(0, 139) |> Kernel.<>("z")
      assert String.length(exact) == 140
      assert SiteComponents.release_headline(exact) == exact
      assert SiteComponents.release_headline(@title) == @title
      assert SiteComponents.release_headline(nil) == nil
      assert SiteComponents.release_headline("  ") == nil
    end
  end

  describe "the current release" do
    test "carries its entry's title" do
      entries = [
        %{date: "2026-12-09", version: nil, title: "A day's fixes"},
        %{date: "2026-12-08", version: "1.1.5", title: @title}
      ]

      assert %{version: "1.1.5", title: @title, href: @href} =
               SiteComponents.current_release(entries)
    end
  end

  describe "the home page" do
    test "shows the shipped release's headline, not the fixed text", %{conn: conn} do
      current = SiteComponents.current_release()
      assert current.title not in [nil, ""]

      html = conn |> get("/") |> html_response(200)
      [_, note] = String.split(html, ~s(id="release-note"), parts: 2)
      [note | _] = String.split(note, "</div>", parts: 2)

      assert note =~ "Release #{current.version}<"
      assert note =~ ~s(href="#{current.href}")

      assert note |> text() |> unescape() =~
               SiteComponents.release_headline(current.title)

      refute note =~ @static
    end

    test "clamps the headline to three lines on a phone" do
      css = File.read!(Path.expand("../../../assets/css/site.css", __DIR__))
      [_, phone] = String.split(css, "@media (max-width: 719px)", parts: 2)
      assert phone =~ ~r/\.release-headline\s*\{[^}]*-webkit-line-clamp:\s*3/
      assert css =~ ~r/\.release-headline[^{]*\{[^}]*overflow-wrap:\s*anywhere/
    end
  end
end
