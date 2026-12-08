defmodule BezgelorWorld.Death do
  @moduledoc """
  The rules of dying (owner decision on GitHub #100, retail values tracked by
  #346; research `docs/research/2026-10-14-death-and-flavour.md`). Pure
  functions; the zone side is `BezgelorWorld.Zone.DeathHooks`.

  ## The retail flow (the client's Death.lua and `GameLib.GetPlayerDeathState`)

  A dead player sees a dialog fed by ServerResurrectionShow:

    * a **countdown** (`fDeathPenalty`, the packet's `time_until_rez_ms`) that
      "takes precedence over everything": while it runs no button shows;
    * **Wake Here** (ResurrectionType 0x01): back where the body lies, for
      `monRezCost` credits (the packet's `rez_cost`), then a cooldown
      (`fWakeHereCooldown`, `time_until_wake_here_ms`) during which the button
      shows the time left;
    * while Wake Here cools down, **Wake Here for service tokens** (0x40,
      `monRezServiceTokenCost`, GameFormula 1315: 10 tokens);
    * **Wake at Holo-Crypt** (0x02): at the nearest Holo-Crypt;
    * **Exit Instance** (0x20), with a confirmation;
    * **accept another player's resurrection** (0x04), once one arrived
      (ServerResurrectRequest, ServerResurrectionUpdate);
    * the **auto-release** timer (`fForceRezTimer`, `time_until_force_rez_ms`,
      "the time before the player is forced to resurrect at the nearest
      holocrypt", LuaDoc).

  ## Two named configurations

      config :bezgelor_world, :death_penalty, :gentle   # the default
      config :bezgelor_world, :death_penalty, :retail

  `values/1` gives each one's numbers; `docs/design/designed-values.md`
  ("Death") gives their basis. Single values can be overridden for tests with
  `config :bezgelor_world, :death_overrides, %{countdown_ms: 0, ...}`.
  """

  import Bitwise

  alias BezgelorWorld.Instances.Rules

  # ResurrectionType (NexusForever, the client's RezType enum).
  @wake_here 0x01
  @holocrypt 0x02
  @caster 0x04
  @exit_instance 0x20
  @wake_here_token 0x40

  # GameFormula 1315: the service-token price of Wake Here while it cools down.
  @token_formula 1315
  @token_default 10

  @type mode :: :gentle | :retail
  @type option :: :wake_here | :holocrypt | :caster | :exit_instance | :wake_here_token

  @doc "ResurrectionType bits by option."
  @spec flag(option()) :: non_neg_integer()
  def flag(:wake_here), do: @wake_here
  def flag(:holocrypt), do: @holocrypt
  def flag(:caster), do: @caster
  def flag(:exit_instance), do: @exit_instance
  def flag(:wake_here_token), do: @wake_here_token

  @doc "The option a ResurrectionType value names, or nil."
  @spec option(non_neg_integer()) :: option() | nil
  def option(@wake_here), do: :wake_here
  def option(@holocrypt), do: :holocrypt
  def option(@caster), do: :caster
  def option(@exit_instance), do: :exit_instance
  def option(@wake_here_token), do: :wake_here_token
  def option(_), do: nil

  @doc "The configured mode (`:gentle` unless set)."
  @spec mode() :: mode()
  def mode do
    case Application.get_env(:bezgelor_world, :death_penalty, :gentle) do
      :retail -> :retail
      _ -> :gentle
    end
  end

  @doc """
  The numbers of a mode: `countdown_ms`, `wake_here_cooldown_ms` (a function of
  the account tier, 0 Basic / 1 Signature), `force_rez_ms`, the Wake Here and
  Holo-Crypt health fractions, and `cost` (the credit cost by level).
  """
  @spec values(mode()) :: map()
  def values(:gentle) do
    %{
      countdown_ms: 5_000,
      wake_here_cooldown_ms: fn _tier -> 120_000 end,
      force_rez_ms: 600_000,
      wake_here_health: 0.5,
      holocrypt_health: 1.0,
      cost: &gentle_cost/1
    }
    |> Map.merge(overrides())
  end

  def values(:retail) do
    %{
      countdown_ms: 10_000,
      # Patch notes 09/29/2015: "Free players may use Wake Here again after
      # 1 hour, Signature players may use it after 30 minutes."
      wake_here_cooldown_ms: fn
        1 -> 1_800_000
        _ -> 3_600_000
      end,
      force_rez_ms: 1_800_000,
      wake_here_health: 0.5,
      holocrypt_health: 1.0,
      cost: &retail_cost/1
    }
    |> Map.merge(overrides())
  end

  # Single values replaced (tests): numbers stand for constant functions.
  defp overrides do
    :bezgelor_world
    |> Application.get_env(:death_overrides, %{})
    |> Map.new(fn
      {:wake_here_cooldown_ms, ms} when is_integer(ms) -> {:wake_here_cooldown_ms, fn _tier -> ms end}
      {:cost, copper} when is_integer(copper) -> {:cost, fn _level -> copper end}
      other -> other
    end)
  end

  @doc "The current mode's values."
  @spec values() :: map()
  def values, do: values(mode())

  @doc """
  Gentle Wake Here cost (copper): 10 per level, so 30 copper at level 3 and
  5 silver at level 50 (designed, docs/design/designed-values.md "Death").
  """
  @spec gentle_cost(non_neg_integer()) :: non_neg_integer()
  def gentle_cost(level), do: 10 * max(level || 1, 1)

  @doc """
  Retail-mode Wake Here cost (copper). `monRezCost` came from the server and no
  source gives its formula; this is a guess that grows with level the way
  repair and vendor prices do: 4 x level squared (36 copper at level 3, 1 gold
  at level 50).
  """
  @spec retail_cost(non_neg_integer()) :: non_neg_integer()
  def retail_cost(level), do: 4 * max(level || 1, 1) * max(level || 1, 1)

  @doc "The Wake Here credit cost for a level under the current mode."
  @spec wake_here_cost(non_neg_integer()) :: non_neg_integer()
  def wake_here_cost(level), do: values().cost.(level)

  @doc "The service-token price of Wake Here while it cools down (GameFormula 1315 dataint0)."
  @spec token_cost() :: non_neg_integer()
  def token_cost do
    case BezgelorData.Store.get_game_formula(@token_formula) do
      {:ok, %{dataint0: n}} when is_integer(n) and n > 0 -> n
      _ -> @token_default
    end
  rescue
    _ -> @token_default
  end

  @doc """
  What kind of place the world is for death: `:open` (Wake Here and
  Holo-Crypts; also the tutorials and micro maps), `:instance` (a dungeon,
  adventure, expedition or raid: its Holo-Crypts and Exit Instance) or `:pvp`
  (a battleground or arena: its own respawn rules, `BezgelorWorld.Zone.PvpHooks`).
  """
  @spec place(non_neg_integer() | nil) :: :open | :instance | :pvp
  def place(world_id) do
    case Rules.kind(world_id) do
      :pvp -> :pvp
      kind when kind in [:dungeon, :adventure, :expedition, :raid] -> :instance
      # The open world, and the tutorials (an arkship has nothing to exit to:
      # its Holo-Crypt is its start).
      _ -> :open
    end
  rescue
    _ -> :open
  end

  @doc """
  The options offered (a ResurrectionType mask) to a player who died in a
  place: open world Wake Here and Holo-Crypt, plus the token Wake Here while
  Wake Here cools down; an instance its Holo-Crypt and Exit Instance; a PvP map
  Wake Here (its respawn). A pending resurrection from another player adds
  0x04.

  Wake Here stays in the mask while it cools down: the client shows the button
  with the time left (`fWakeHereCooldown > 0`, Death.lua) and offers the token
  button beside it.
  """
  @spec options(:open | :instance | :pvp, non_neg_integer(), boolean()) :: non_neg_integer()
  def options(place, cooldown_left_ms, caster_request?) do
    base =
      case place do
        :open ->
          @wake_here ||| @holocrypt ||| if(cooldown_left_ms > 0, do: @wake_here_token, else: 0)

        :instance ->
          @holocrypt ||| @exit_instance |||
            if(values()[:wake_here_everywhere], do: @wake_here, else: 0)

        :pvp ->
          @wake_here ||| @wake_here_token
      end

    if caster_request?, do: base ||| @caster, else: base
  end

  @doc """
  The options of a death that is a way out (the Stuck window's Death,
  `BezgelorWorld.Zone.UnstuckHooks`): only those that move the player from where
  it fell. The Holo-Crypt, and in an instance also Exit Instance (the
  instance's Holo-Crypt may be the very place the player was caught). No Wake
  Here, whatever the mode or its cooldown.
  """
  @spec way_out_options(:open | :instance | :pvp) :: non_neg_integer()
  def way_out_options(:instance), do: @holocrypt ||| @exit_instance
  def way_out_options(_place), do: @holocrypt

  @doc """
  Can the player take `option` now? `d` is the death record
  (`BezgelorWorld.Zone.DeathHooks`): `options` (the mask offered),
  `countdown_until`, `caster_request`; `now` monotonic ms; `cooldown_left_ms`
  of Wake Here; `credits` the player has, `cost` of Wake Here;
  `group_in_combat?`, whether a member of the player's group in the same
  instance is fighting. Returns `:ok` or `{:error, reason}`.

  An instance's Holo-Crypt is refused while a member of the group fights
  there (designed, docs/design/designed-values.md "Death: the dialog"): a
  player who died does not walk back into the fight it died in.
  """
  @spec check(option() | nil, map(), integer(), map()) :: :ok | {:error, atom()}
  def check(nil, _d, _now, _p), do: {:error, :unknown_option}

  def check(option, d, now, p) do
    cond do
      (d.options &&& flag(option)) == 0 -> {:error, :not_offered}
      now < (d.countdown_until || 0) -> {:error, :countdown}
      option == :wake_here and p.cooldown_left_ms > 0 -> {:error, :cooldown}
      option == :wake_here_token and p.cooldown_left_ms <= 0 -> {:error, :not_cooling_down}
      option == :wake_here and p.credits < p.cost -> {:error, :insufficient_credits}
      option == :caster and d[:caster_request] == nil -> {:error, :no_request}
      option == :holocrypt and group_fighting?(d, p) -> {:error, :group_in_combat}
      true -> :ok
    end
  end

  @doc "Is the Holo-Crypt of death record `d` closed because the group fights (`p` as for `check/4`)?"
  @spec group_fighting?(map(), map()) :: boolean()
  def group_fighting?(d, p), do: d[:place] == :instance and p[:group_in_combat?] == true

  @doc "The chat line for a refused choice the dialog cannot explain, or nil."
  @spec refusal_text(atom()) :: String.t() | nil
  def refusal_text(:group_in_combat), do: "You cannot wake at the Holo-Crypt while a member of your group is in combat."
  def refusal_text(_reason), do: nil

  @doc "Milliseconds left until `ready_at` (a DateTime or nil) at `now` (a DateTime)."
  @spec cooldown_left_ms(DateTime.t() | nil, DateTime.t()) :: non_neg_integer()
  def cooldown_left_ms(nil, _now), do: 0
  def cooldown_left_ms(%DateTime{} = ready_at, now), do: max(DateTime.diff(ready_at, now, :millisecond), 0)
  def cooldown_left_ms(_, _now), do: 0
end
