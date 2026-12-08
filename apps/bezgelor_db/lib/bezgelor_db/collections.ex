defmodule BezgelorDb.Collections do
  @moduledoc """
  A character's mounts, vanity pets and taught spells (type "mount" / "pet" /
  "spell"): the Spell4 ids
  of the spells that summon them (NexusForever stores them as character spells;
  the client builds its mount and pet lists from the character's spell book).

  Collections are **per character**, as in retail: the client has no account
  level mount or pet list (its only account-wide unlocks are costume items,
  dyes and entitlements, `BezgelorDb.Costumes` and `BezgelorDb.GenericUnlocks`),
  and an account item that teaches a mount ("You can only claim this account item
  if ... you haven't already learned how to use this mount") teaches the character
  that takes it. The invented account-wide collection (table `account_collections`)
  is gone. See docs/research/2026-10-11-appearance.md.
  """

  import Ecto.Query
  alias BezgelorDb.Repo
  alias BezgelorDb.Schema.CharacterCollection

  @spec get_character_mounts(integer()) :: [integer()]
  def get_character_mounts(character_id), do: list(character_id, "mount")

  @spec unlock_character_mount(integer(), integer(), String.t()) ::
          {:ok, CharacterCollection.t()} | {:error, term()}
  def unlock_character_mount(character_id, mount_id, source),
    do: unlock(character_id, "mount", mount_id, source)

  @spec remove_character_mount(integer(), integer()) :: non_neg_integer()
  def remove_character_mount(character_id, mount_id), do: remove(character_id, "mount", mount_id)

  @doc """
  The Spell4 ids a spell's AddSpell effect taught the character (type "spell"): the Riding Skill
  passives of the Advanced and Expert Riding Licenses (75441, 75442), the transmat coordinates.
  """
  @spec get_character_spells(integer()) :: [integer()]
  def get_character_spells(character_id), do: list(character_id, "spell")

  @spec learn_character_spell(integer(), integer(), String.t()) ::
          {:ok, CharacterCollection.t()} | {:error, term()}
  def learn_character_spell(character_id, spell4_id, source),
    do: unlock(character_id, "spell", spell4_id, source)

  @spec get_character_pets(integer()) :: [integer()]
  def get_character_pets(character_id), do: list(character_id, "pet")

  @spec unlock_character_pet(integer(), integer(), String.t()) ::
          {:ok, CharacterCollection.t()} | {:error, term()}
  def unlock_character_pet(character_id, pet_id, source),
    do: unlock(character_id, "pet", pet_id, source)

  @spec remove_character_pet(integer(), integer()) :: non_neg_integer()
  def remove_character_pet(character_id, pet_id), do: remove(character_id, "pet", pet_id)

  @spec owns_pet?(integer(), integer()) :: boolean()
  def owns_pet?(character_id, pet_id), do: pet_id in get_character_pets(character_id)

  defp list(character_id, type) do
    CharacterCollection
    |> where([c], c.character_id == ^character_id and c.collectible_type == ^type)
    |> order_by([c], asc: c.id)
    |> select([c], c.collectible_id)
    |> Repo.all()
  end

  defp unlock(character_id, type, id, source) do
    %CharacterCollection{}
    |> CharacterCollection.changeset(%{
      character_id: character_id,
      collectible_type: type,
      collectible_id: id,
      unlock_source: source
    })
    |> Repo.insert(on_conflict: :nothing)
  end

  defp remove(character_id, type, id) do
    {count, _} =
      CharacterCollection
      |> where(
        [c],
        c.character_id == ^character_id and c.collectible_type == ^type and c.collectible_id == ^id
      )
      |> Repo.delete_all()

    count
  end
end
