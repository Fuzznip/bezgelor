defmodule BezgelorPortalWeb.SiteHeaderTest do
  @moduledoc """
  The header of every public page carries the live status line, "Server online · 12 players ·
  Release 1.1.1, 1 December 2026", read from the world server and the shipped release notes, never
  written into a template; the release links to its notes. The home page has no second status block.
  """
  use BezgelorPortalWeb.ConnCase, async: true
  @moduletag :no_client_data

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias BezgelorPortalWeb.{ServerStatus, SiteComponents}
  alias BezgelorWorld.BugReport.ReleaseNotes

  @pages ~w(/ /features /features/combat /news /download /community /community/release-notes
            /community/docs /help /about /terms /privacy)

  defp text(html),
    do: html |> String.replace(~r/<[^>]+>/, " ") |> String.replace(~r/\s+/, " ") |> String.trim()

  defp release,
    do: %{
      version: "1.1.1",
      date: "2026-12-01",
      date_label: "1 December 2026",
      href: "/community/release-notes#release-2026-12-01"
    }

  describe "status line" do
    test "reads: server online, the players, the release and its date; 'online' once" do
      html =
        render_component(&SiteComponents.status_line/1,
          status: {:ok, %{online_players: 12}},
          release: release()
        )

      assert text(html) == "Server online · 12 players · Release 1.1.1, 1 December 2026"

      assert html =~
               ~s(<a id="current-release" href="/community/release-notes#release-2026-12-01">)

      assert length(Regex.scan(~r/online/i, text(html))) == 1
    end

    test "one player in the singular" do
      html =
        render_component(&SiteComponents.status_line/1,
          status: {:ok, %{online_players: 1}},
          release: release()
        )

      assert text(html) =~ "Server online · 1 player · Release"
    end

    test "an unanswering server is 'status unavailable', never zero players" do
      html =
        render_component(&SiteComponents.status_line/1, status: :unavailable, release: release())

      assert text(html) == "Server status unavailable · Release 1.1.1, 1 December 2026"
      refute html =~ "players"
    end

    test "the current release is the newest numbered one in the release notes" do
      entries = [
        %{date: "2026-12-05", version: nil, title: "A day's fixes"},
        %{date: "2026-12-01", version: "1.1.1", title: "x"},
        %{date: "2026-11-30", version: "1.1.0", title: "y"}
      ]

      assert SiteComponents.current_release(entries) == %{
               version: "1.1.1",
               date: "2026-12-01",
               date_label: "1 December 2026",
               href: "/community/release-notes#release-2026-12-01",
               title: "x"
             }

      assert SiteComponents.current_release([%{date: "2026-12-05", version: nil}]) == nil

      shipped = Enum.find(ReleaseNotes.entries(), & &1.version)
      assert SiteComponents.current_release().version == shipped.version
    end
  end

  describe "every public page" do
    test "has the status line in its header, with the live count and the shipped release", %{
      conn: conn
    } do
      current = SiteComponents.current_release()
      assert current, "the release notes have no numbered release"

      for path <- @pages do
        html = conn |> get(path) |> html_response(200)
        [_, header] = String.split(html, ~s(<header class="navbar-gaming">), parts: 2)
        [header, _] = String.split(header, "</header>", parts: 2)

        assert header =~ ~s(id="server-status"), path

        assert header =~
                 ~s(<a id="current-release" href="#{current.href}">Release #{current.version}, #{current.date_label}</a>),
               path

        case ServerStatus.fetch() do
          {:ok, %{online_players: n}} ->
            assert text(header) =~ "Server online · #{n} player", path

          :unavailable ->
            assert text(header) =~ "Server status unavailable", path
        end
      end
    end

    test "the release link leads to that release on the release notes page", %{conn: conn} do
      current = SiteComponents.current_release()
      notes = conn |> get("/community/release-notes") |> html_response(200)
      assert notes =~ ~s(id="release-#{current.date}")
    end

    test "ends with the owner's unofficial-project notice, once, as the last words of the page",
         %{conn: conn} do
      notice =
        "Bezgelor is an unofficial fan project, not associated with, endorsed by or sponsored by NCSOFT or " <>
          "Carbine Studios. WildStar and its artwork, trademarks and copyrights are the property of NCSOFT " <>
          "Corporation and their respective owners."

      for path <- @pages ++ ["/login", "/register"] do
        html = conn |> get(path) |> html_response(200)
        [_, after_notice] = String.split(html, ~s(id="unofficial"), parts: 2)
        [notice_html, rest] = String.split(after_notice, "</p>", parts: 2)

        assert text("<p " <> notice_html) =~ notice, path
        assert length(Regex.scan(~r/unofficial fan project/, html)) == 1, path
        refute html =~ "not affiliated with or endorsed by NCSOFT or Carbine Studios.<", path
        # nothing readable follows it (the flash messages after it are hidden until needed)
        [rest | _] = String.split(rest, ~s(id="flash-group"), parts: 2)
        refute rest |> String.replace(~r/<[^>]*$/, "") |> text() =~ ~r/[A-Za-z]{3}/, path
      end
    end
  end

  describe "home page" do
    test "shows the server status once (in the header) and the current release in the hero", %{
      conn: conn
    } do
      html = conn |> get("/") |> html_response(200)
      current = SiteComponents.current_release()

      assert length(Regex.scan(~r/id="server-status"/, html)) == 1
      assert length(Regex.scan(~r/Server online|Server status unavailable/, html)) == 1
      refute html =~ "players online"

      [_, note] = String.split(html, ~s(id="release-note"), parts: 2)
      [note | _] = String.split(note, "</div>", parts: 2)
      assert note =~ ~s(href="#{current.href}")
      assert note =~ "Release #{current.version}<"
      refute html =~ "Release 1.0<"
      # no other line names a past release as the current one
      refute html =~ ~r/release 1\.0\b/i
      assert html =~ "See what has been tested, what has not, and how to help:"
    end

    test "has the owner's opening words, each from one place", %{conn: conn} do
      html = conn |> get("/") |> html_response(200)
      kicker = BezgelorPortalWeb.PageHTML.hero_kicker()
      subtitle = BezgelorPortalWeb.PageHTML.hero_subtitle()

      assert kicker == "Fan-built, open source, unofficial WildStar server."

      assert subtitle ==
               "Built by players for players: a free community project rebuilding WildStar's server from " <>
                 "what survives. We stay as close to the original as the evidence, and awesomeness, allows."

      assert html =~ ~s(<span class="hud hero-kicker">#{kicker}</span>)
      escaped = subtitle |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ ~s(<p class="hero-sub-text">#{escaped}</p>)
      # the page's description repeats the subtitle
      assert html =~ ~s(<meta name="description" content="#{escaped}">)
      refute html =~ "WildStar, carried on as Bezgelor"
      refute html =~ "Back on Nexus"
      refute html =~ ~r/\bofficial (server|site|game)|NCSOFT presents|Carbine presents/i
    end
  end
end
