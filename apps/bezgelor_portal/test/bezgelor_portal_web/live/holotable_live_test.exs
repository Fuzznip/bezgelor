defmodule BezgelorPortalWeb.HolotableLiveTest do
  @moduledoc """
  Holotable's read-only pages (docs/design/holotable.md): who may open them and
  the map images, what they show, that every spawn is on a level, pages without
  extracted maps, and the size and speed of the largest instance. Needs the
  client tables (map levels, locations, texts).
  """
  use BezgelorPortalWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias BezgelorData.Instances
  alias BezgelorDb.Accounts
  alias BezgelorPortal.Holotable

  @moduletag :database

  # A 1 x 1 PNG: the controller sends the file as it is.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
       )

  @island 20
  @molten_cavern 72

  setup tags do
    :ok = BezgelorDb.DataCase.checkout_sandbox(tags)

    # Only SkullcanoIsland has been "extracted"; the tables themselves are already loaded.
    dir =
      Path.join(
        System.tmp_dir!(),
        "bezgelor_holotable_test_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(Path.join(dir, "maps"))
    File.write!(Path.join([dir, "maps", "SkullcanoIsland.png"]), @png)
    File.write!(Path.join(dir, "secret.png"), @png)
    previous = Application.get_env(:bezgelor_data, :extracted_dir)
    Application.put_env(:bezgelor_data, :extracted_dir, dir)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:bezgelor_data, :extracted_dir, previous),
        else: Application.delete_env(:bezgelor_data, :extracted_dir)

      File.rm_rf!(dir)
    end)

    :ok
  end

  # create_account/2 makes a verified account (for tests and seeding); register_account/2 is the
  # website's sign-up, which leaves the address unverified.
  defp account(verified?) do
    email = "holo#{System.unique_integer([:positive])}@test.local"
    create = if verified?, do: &Accounts.create_account/2, else: &Accounts.register_account/2
    {:ok, account} = create.(email, "holotable pass")
    assert Accounts.email_verified?(account) == verified?
    account
  end

  defp signed_in(conn, verified? \\ true),
    do: Phoenix.ConnTest.init_test_session(conn, %{current_account_id: account(verified?).id})

  describe "who may open it" do
    test "a signed-out visitor is sent to sign in, for pages and images", %{conn: conn} do
      for path <- ["/holotable", "/holotable/skullcano"] do
        assert {:error, {:redirect, %{to: "/login"}}} = live(conn, path)
      end

      conn = get(conn, "/holotable/maps/SkullcanoIsland.png")
      assert redirected_to(conn) == "/login"
    end

    test "an unverified account gets neither pages nor images", %{conn: conn} do
      conn = signed_in(conn, false)

      for path <- ["/holotable", "/holotable/skullcano"] do
        assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, path)
      end

      assert conn |> get("/holotable/maps/SkullcanoIsland.png") |> response(403)
    end

    test "a verified account gets the image, kept only by its own browser", %{conn: conn} do
      conn = conn |> signed_in() |> get("/holotable/maps/SkullcanoIsland.png")

      assert response(conn, 200) == @png
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert get_resp_header(conn, "cache-control") == ["private, max-age=86400"]
    end

    test "only a map level's image is served", %{conn: conn} do
      conn = signed_in(conn)

      for file <- [
            "StormtalonLair.png",
            "SkullcanoIsland.jpg",
            "SkullcanoIsland",
            "..%2Fsecret.png"
          ] do
        assert conn |> get("/holotable/maps/#{file}") |> response(404)
      end
    end
  end

  test "the front page lists every instance, with the tagline", %{conn: conn} do
    {:ok, view, html} = conn |> signed_in() |> live("/holotable")

    tagline = view |> element("#ht-tagline") |> render() |> String.replace(~r/<[^>]*>/, "")

    assert tagline |> String.split() |> Enum.join(" ") ==
             "“Little thing called cartography, people. Look into it.” - A holographic cab driver"

    assert length(Holotable.instances()) == 25

    for instance <- Holotable.instances() do
      assert html =~ ~s(href="/holotable/#{instance.slug}")
    end
  end

  test "the front page puts each kind of instance in its own section", %{conn: conn} do
    {:ok, view, _html} = conn |> signed_in() |> live("/holotable")

    for instance <- Holotable.instances() do
      link = "#ht-kind-#{instance.kind} a[href='/holotable/#{instance.slug}']"
      assert has_element?(view, link)
    end
  end

  test "an instance without a map page sends the reader back", %{conn: conn} do
    conn = signed_in(conn)

    for slug <- ["walatiki-temple", "no-such-instance"] do
      assert {:error, {:live_redirect, %{to: "/holotable"}}} = live(conn, "/holotable/#{slug}")
    end
  end

  describe "an instance" do
    setup %{conn: conn} do
      {:ok, view, html} = conn |> signed_in() |> live("/holotable/skullcano")
      %{view: view, html: html}
    end

    test "opens on the top-level map with its image and levels", %{view: view, html: html} do
      assert html =~ ~s(src="/holotable/maps/SkullcanoIsland.png")
      assert has_element?(view, "#ht-map[data-level='#{@island}']")
      assert has_element?(view, "#ht-levels a[aria-current='true']")
      assert has_element?(view, "button.ht-boss[phx-value-key='spawn:sk-tugga']")
      refute has_element?(view, "#ht-no-image")
    end

    test "another level shows its own spawns, and says its image is missing", %{view: view} do
      view |> element("#ht-levels a[href$='level=#{@molten_cavern}']") |> render_click()

      assert has_element?(view, "#ht-map[data-level='#{@molten_cavern}']")
      assert has_element?(view, "#ht-no-image", "tools/extract/extract_maps.py")
      assert has_element?(view, "#ht-map button.ht-spawn")
      refute has_element?(view, "button[phx-value-key='spawn:sk-tugga']")
    end

    test "a layer can be switched off and on", %{view: view} do
      view |> element("#ht-layer-spawn") |> render_click()
      refute has_element?(view, "button[phx-value-key='spawn:sk-tugga']")

      view |> element("#ht-layer-spawn") |> render_click()
      assert has_element?(view, "button[phx-value-key='spawn:sk-tugga']")
    end

    test "selecting a spawn says what it is, where, and how sure we are", %{view: view} do
      view |> element("button[phx-value-key='spawn:sk-tugga']") |> render_click()
      detail = view |> element("#ht-detail") |> render()

      assert detail =~ "Stew-Shaman Tugga"
      assert detail =~ "Spawn (boss)"
      assert detail =~ "24493"
      assert detail =~ "24898"
      assert detail =~ "508.51, -978.86, -367.9"
      assert detail =~ ~r/reference:|derived:|guess:/

      view |> element("#ht-detail button[aria-label='Close details']") |> render_click()
      assert view |> element("#ht-detail") |> render() =~ "Select something on the map"
    end

    test "the objectives are listed with their text", %{view: view} do
      assert has_element?(view, "#ht-objectives", "Defeat Stew-Shaman Tugga")
    end

    test "selecting an objective on another level goes there", %{view: view} do
      {:ok, page} = Holotable.page("skullcano")
      target = Enum.find(page.items, &(&1.kind == :objective and &1.level_id != @island))

      view |> element("#ht-objectives button[phx-value-key='#{target.key}']") |> render_click()

      assert_patch(view, "/holotable/skullcano?level=#{target.level_id}")
      assert has_element?(view, "button.ht-selected[phx-value-key='#{target.key}']")
    end

    test "an unknown layer or key changes nothing", %{view: view} do
      render_click(view, "layer", %{"layer" => "nonsense"})
      render_click(view, "select", %{"key" => "spawn:nonsense"})

      assert has_element?(view, "button[phx-value-key='spawn:sk-tugga']")
    end
  end

  test "objective texts carry no client markup" do
    for %{slug: slug} <- Holotable.instances() do
      {:ok, page} = Holotable.page(slug)

      for objective <- page.objectives do
        refute objective.text =~ "$", "#{slug}: #{objective.text}"
        assert String.trim(objective.text) != "", slug
      end
    end
  end

  test "every spawn and door of every instance is on one of its levels" do
    for %{slug: slug} <- Holotable.instances() do
      source = Instances.get(slug)
      {:ok, page} = Holotable.page(slug)
      level_ids = MapSet.new(page.levels, & &1.id)
      by_kind = Enum.frequencies_by(page.items, & &1.kind)

      assert Map.get(by_kind, :spawn, 0) == length(source["spawns"] || []), slug
      assert Map.get(by_kind, :door, 0) == length(source["doors"] || []), slug
      assert Enum.all?(page.items, &(&1.level_id in level_ids)), slug
      assert Enum.uniq_by(page.items, & &1.key) == page.items, "#{slug}: two items share a key"
    end
  end

  test "every instance page renders without extracted maps", %{conn: conn} do
    Application.put_env(
      :bezgelor_data,
      :extracted_dir,
      Path.join(System.tmp_dir!(), "bezgelor_no_maps")
    )

    conn = signed_in(conn)

    for %{slug: slug} <- Holotable.instances() do
      {:ok, view, _html} = live(conn, "/holotable/#{slug}")
      assert has_element?(view, "#ht-no-image"), slug
    end
  end

  test "the largest instance builds within 200 ms and renders under 500 KiB", %{conn: conn} do
    pages = for %{slug: slug} <- Holotable.instances(), do: elem(Holotable.page(slug), 1)
    largest = Enum.max_by(pages, &length(&1.items))

    {microseconds, {:ok, _}} = :timer.tc(fn -> Holotable.page(largest.slug) end)
    assert microseconds < 200_000, "#{largest.slug}: #{div(microseconds, 1000)} ms"

    {:ok, _view, html} = conn |> signed_in() |> live("/holotable/#{largest.slug}")
    assert byte_size(html) < 500 * 1024, "#{largest.slug}: #{div(byte_size(html), 1024)} KiB"
  end
end
