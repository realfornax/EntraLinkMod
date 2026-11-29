class PokemonOptions
  attr_accessor :entralink_battles
  attr_accessor :entralink_trades

  alias _entralink_fixMissingValues fixMissingValues
  def fixMissingValues
    _entralink_fixMissingValues
    @entralink_battles  ||= 0
    @entralink_trades   ||= 0
  end
end


class PokemonOptionScene
  alias _entralink_initOptions initOptions
  def initOptions
    optionList = _entralink_initOptions
    insert_index = optionList.index(_INTL("Back")) || optionList.length

    if insert_index >= 0
      new_options = [
        _INTL("Entra Link"),
        EnumOption.new(
          _INTL("Allow Trades"), [_INTL("On"), _INTL("Off")],
          proc { $Settings.entralink_trades },
          proc { |val| $Settings.entralink_trades = val },
          _INTL("Allow other players to request trades with you.")
        ),
        EnumOption.new(
          _INTL("Allow Battles"), [_INTL("On"), _INTL("Off")],
          proc { $Settings.entralink_battles },
          proc { |val| $Settings.entralink_battles = val },
          _INTL("Allow other players to request battles with you.")
        )
      ]

      optionList.insert(insert_index, *new_options)
    end

    return optionList
  end
end

