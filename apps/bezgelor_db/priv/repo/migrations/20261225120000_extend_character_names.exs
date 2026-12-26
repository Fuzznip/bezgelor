defmodule BezgelorDb.Repo.Migrations.ExtendCharacterNames do
  use Ecto.Migration

  def change do
    alter table(:characters) do
      modify(:name, :string, size: 29, from: {:string, size: 24})
      modify(:original_name, :string, size: 29, from: {:string, size: 24})
    end
  end
end
