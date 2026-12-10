defmodule BezgelorWorld.Script.EncounterStoryPanelTest do
  @moduledoc """
  An encounter's `story_panel` action: a LocalizedText line in the client's story panel to every player in the zone
  (ServerStoryPanelCustomShow), by default the Urgent window for 5 s.
  """
  use ExUnit.Case, async: true

  @moduletag :no_client_data

  alias BezgelorProtocol.Packets.World.ServerStoryPanelCustomShow
  alias BezgelorWorld.Script.EncounterSpec

  test "by default the Urgent window for 5 s" do
    assert [
             {:packet, :players,
              %ServerStoryPanelCustomShow{text_id: 634_999, panel_type: 6, duration_ms: 5_000}}
           ] =
             EncounterSpec.actions([%{"story_panel" => 634_999}])
  end

  test "a type by name or number and a duration" do
    assert [
             {:packet, :players, %ServerStoryPanelCustomShow{panel_type: 3, duration_ms: 8_000}},
             {:packet, :players, %ServerStoryPanelCustomShow{panel_type: 8}}
           ] =
             EncounterSpec.actions([
               %{"story_panel" => 1, "type" => "center", "ms" => 8_000},
               %{"story_panel" => 1, "type" => 8}
             ])
  end

  test "an unknown type is an error that names it" do
    assert_raise ArgumentError, ~r/unknown story panel type "urgnet"/, fn ->
      EncounterSpec.actions([%{"story_panel" => 1, "type" => "urgnet"}])
    end
  end
end
