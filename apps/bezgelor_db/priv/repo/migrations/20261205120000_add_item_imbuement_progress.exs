defmodule BezgelorDb.Repo.Migrations.AddItemImbuementProgress do
  use Ecto.Migration

  def change do
    alter table(:inventory_items) do
      # How many of the item's imbuements (ItemImbuement quests, in order) are done.
      add :imbuement_progress, :integer, null: false, default: 0
    end
  end
end
