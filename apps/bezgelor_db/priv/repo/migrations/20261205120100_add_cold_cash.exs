defmodule BezgelorDb.Repo.Migrations.AddColdCash do
  use Ecto.Migration

  # ColdCash, the Winterfest currency (CurrencyType 9).
  def change do
    alter table(:character_currencies) do
      add(:cold_cash, :integer, default: 0, null: false)
    end
  end
end
