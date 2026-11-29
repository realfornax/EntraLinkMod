class PokeBattle_Move
  def battle=(value)
    @battle = value
  end
end

$OnlineBattle = nil
class PokeBattle_OnlineBattle < PokeBattle_Battle
  attr_accessor(:tiebreak)
  attr_accessor :moves
  attr_accessor :timer_duration
  include PokeBattle_BattleCommon

  ONLINEEXPGAIN = false
  ONLINEGAINMONEY = false
  MAXPARTYSIZE = 6

  class BattleAbortedException < StandardError; end

  def pbSrand(seed)
    @battleRandom = Random.new(seed)
  end

  def isOnline?
    return true
  end

  def pbTieBreak
    return @tiebreak
  end

  def initialize(scene, p1, p2, player, opponent, tiebreak, timer_duration = 60)
    @scene = scene
    @turncount = 0
    @decision = 0
    @tiebreak        = tiebreak #for speed ties
    @host            = (tiebreak == 1)
    @moves           = false
    @timer_duration  = timer_duration || 60

    fe_sym = ($feonline.is_a?(Symbol) && $feonline != 0 && $feonline != :"0") ? $feonline : :INDOOR
    $game_variables[:Forced_Field_Effect] = fe_sym
    $feonline = fe_sym

    super(scene,p1,p2,player,opponent)

    @field = PokeBattle_FieldOnline.new(self, fe_sym)
    $feonline = @field.overlay || @field.effect
    $game_variables[:Forced_Field_Effect] = $feonline

    for i in allMons(@party1) + allMons(@party2)
      next if !i
      i.changeFormOnBattleStart if i.respond_to?(:changeFormOnBattleStart)
    end
  end

  def pbOnBattleStart
    super
  end

  def pbSwitchInBetween(indices, lax, cancancel, agent = nil)
    is_array = indices.is_a?(Array)
    indices = [indices] unless is_array
    sorted_indices = indices.sort_by { |idx| pbOwnedByPlayer?(idx) ? (@host ? 0 : 1) : (@host ? 1 : 0) }
    ret = {}
    for index in sorted_indices
      if !pbOwnedByPlayer?(index)
        newenemy = waitnewenemy
        ret[index] = newenemy
      else
        choice_hash = @scene.pbSwitchPlayer([index], lax, cancancel)
        newpoke = choice_hash[index]
        $network.send("<BAT new=#{newpoke}>")
        ret[index] = newpoke
      end
    end
    return is_array ? ret : ret.values[0]
  end

  def waitnewenemy
    @scene.pbShowWindow(1) if @scene && @scene.respond_to?(:pbShowWindow)
    @scene.sprites["messagewindow"].text = _INTL("Waiting for opponent...") if @scene && @scene.sprites && @scene.sprites["messagewindow"]
    has_timer = @timer_duration && @timer_duration > 0
    newenemy_timeout = has_timer ? Time.now + @timer_duration : nil
    loop do
      if @scene && @scene.respond_to?(:pbGraphicsUpdate)
        @scene.pbGraphicsUpdate
      else
        Graphics.update
      end
      Input.update
      @scene.pbInputUpdate if @scene && @scene.respond_to?(:pbInputUpdate)

      if has_timer && @scene && @scene.sprites && @scene.sprites["messagewindow"]
        remaining = [0, (newenemy_timeout - Time.now).ceil].max
        @scene.sprites["messagewindow"].text = _INTL("Waiting for opponent... ({1}s)", remaining)
      end

      if has_timer && Time.now > newenemy_timeout
        @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
        $network.send("<DSC>") if $network && $network.respond_to?(:send)
        raise BattleAbortedException.new(_INTL("Connection timed out waiting for opponent to choose their next Pokémon."))
      end

      message = $network.listen
      next unless message
      case message
        when /<ACTI>/
          $network.send("<ACTI>")
        when /<BAT new=(.*)>/
          @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
          return $1.to_i
        when /<BAT choices=/
          $network.opponent_disconnected = true if $network
          @decision = 0
          $game_temp.in_battle = false
          $game_switches[:In_Battle] = false
          raise BattleAbortedException.new(_INTL("Battle Desync: Opponent's Pokémon state is out of sync with your game."))
        when /<BAT dead>/
          $network.opponent_disconnected = true if $network
          @decision = 0
          $game_temp.in_battle = false
          $game_switches[:In_Battle] = false
          raise BattleAbortedException.new(_INTL("The opponent disconnected."))
        when /<BAT forfeit>/
          $network.opponent_disconnected = true if $network
          @decision = 0
          $game_temp.in_battle = false
          $game_switches[:In_Battle] = false
          raise BattleAbortedException.new(_INTL("The opponent forfeited."))
      end
    end
  end

  def pbRun(idxPokemon,duringBattle=false)
    thispkmn=@battlers[idxPokemon]
    if pbIsOpposing?(idxPokemon)
      if @opponent
        return 0
      else
        @choices[idxPokemon][0]=5
        @choices[idxPokemon][1]=0
        @choices[idxPokemon][2]=nil
        return -1
      end
    end
    if @opponent
      if pbDisplayConfirm(_INTL("Would you like to forfeit the match and quit now?"))
        pbDisplay(_INTL("{1} forfeited the match!",self.pbPlayer.name))
        $network.send("<BAT forfeit>")
        $game_temp.in_battle = false
        $game_switches[:In_Battle] = false
        @decision=3
        return 1
      end
      return 0
    end
  end

  def pbGainEXP
    return if !ONLINEEXPGAIN
    super
  end

  def pbStartBattle(canlose=false)
    @moves = false
    begin
      receive_initial_seed
      $ai_log_data = [PokeBattle_AI_Info.new, PokeBattle_AI_Info.new, PokeBattle_AI_Info.new, PokeBattle_AI_Info.new]
      super
      loop do
        @moves = false
        PBDebug.log("***Round #{@turncount}***") if $INTERNAL
        if @debug && @turncount>=101
          @decision=pbDecisionOnTime()
          PBDebug.log("***[Undecided after 100 rounds]")
          pbAbort
          break
        end
        PBDebug.logonerr{
           pbCommandPhase
        }
        @moves = true
        break if @decision > 0

        # Clear battle references from moves to avoid serialization issues
        for i in 0..3
          @battlers[0].moves[i].battle = nil if @battlers[0] && @battlers[0].moves[i]
          @battlers[1].moves[i].battle = nil if @battlers[1] && @battlers[1].moves[i]
          @battlers[2].moves[i].battle = nil if @doublebattle && @battlers[2] && @battlers[2].moves[i]
          @battlers[3].moves[i].battle = nil if @doublebattle && @battlers[3] && @battlers[3].moves[i]
        end
        @choices[0][2].battle = nil if @choices[0][2] && @choices[0][2].respond_to?(:battle=)
        @choices[2][2].battle = nil if @choices[2][2] && @choices[2][2].respond_to?(:battle=) && @doublebattle

        # Serialize choices directly using Marshal
        choices = [Marshal.dump(@choices[0])].pack("m").delete("\n")
        choices2 = ""
        if @doublebattle
          choices2 = [Marshal.dump(@choices[2])].pack("m").delete("\n")
        end

        # Restore move references
        for i in 0..3
          @battlers[0].moves[i].battle = self if @battlers[0] && @battlers[0].moves[i]
          @battlers[1].moves[i].battle = self if @battlers[1] && @battlers[1].moves[i]
          @battlers[2].moves[i].battle = self if @doublebattle && @battlers[2] && @battlers[2].moves[i]
          @battlers[3].moves[i].battle = self if @doublebattle && @battlers[3] && @battlers[3].moves[i]
        end
        @choices[0][2].battle = self if @choices[0][2] && @choices[0][2].respond_to?(:battle=)
        @choices[2][2].battle = self if @choices[2][2] && @choices[2][2].respond_to?(:battle=) && @doublebattle

        mega_0 = @megaEvolution[0][0] || -1
        zmove_0 = @zMove[0][0] || -1
        ultra_0 = @ultraBurst[0][0] || -1
        specarr = [mega_0, zmove_0, ultra_0].join(",")
        $network.send("<BAT choices=#{choices} rseed=#{choices2} special=#{specarr}>")

        @scene.pbShowWindow(1) if @scene && @scene.respond_to?(:pbShowWindow)
        @scene.sprites["messagewindow"].text = _INTL("Waiting for opponent...") if @scene && @scene.sprites && @scene.sprites["messagewindow"]

        opponent_choices_received = false
        has_timer = @timer_duration && @timer_duration > 0
        choice_timeout = has_timer ? Time.now + @timer_duration : nil

        until opponent_choices_received
          if @scene && @scene.respond_to?(:pbGraphicsUpdate)
            @scene.pbGraphicsUpdate
          else
            Graphics.update
          end
          @scene.pbInputUpdate if @scene && @scene.respond_to?(:pbInputUpdate)
          Input.update

          if has_timer && @scene && @scene.sprites && @scene.sprites["messagewindow"]
            remaining = [0, (choice_timeout - Time.now).ceil].max
            @scene.sprites["messagewindow"].text = _INTL("Waiting for opponent... ({1}s)", remaining)
          end

          # Timeout if opponent hangs during move selection. Sends disconnect packet first.
          if has_timer && Time.now > choice_timeout
            $network.send("<BAT timeout>") if $network && $network.respond_to?(:send)
            $network.opponent_disconnected = true if $network
            Kernel.pbMessage(_INTL("The opponent did not send their moves in time."))
            @decision = 0
            $game_temp.in_battle = false
            $game_switches[:In_Battle] = false
            raise BattleAbortedException.new
          end

          message = $network.listen
          next unless message
          case message
            when /<ACTI>/
               $network.send("<ACTI>")
            when /<BAT new=/
              # Desync detection: opponent sent a switch packet during choice selection
              $network.opponent_disconnected = true if $network
              @decision = 0
              $game_temp.in_battle = false
              $game_switches[:In_Battle] = false
              Kernel.pbMessage(_INTL("Battle Desync: Opponent's Pokémon fainted on their screen but not yours."))
              raise BattleAbortedException.new
            when /<BAT choices=(.*) rseed=(.*) special=(.*)>/
              @choices[1] = Marshal.load($1.unpack("m")[0])
              @choices[3] = Marshal.load($2.unpack("m")[0]) if @doublebattle
              for i in 0..3
                @battlers[1].moves[i].battle = self if @battlers[1] && @battlers[1].moves[i]
                @battlers[3].moves[i].battle = self if @doublebattle && @battlers[3] && @battlers[3].moves[i]
              end
              @choices[1][2].battle = self if @choices[1][2] && @choices[1][2].respond_to?(:battle=)
              @choices[3][2].battle = self if @choices[3][2] && @choices[3][2].respond_to?(:battle=) && @doublebattle
              specials = $3
              newspec = specials.split(",").map { |s| (s.to_i) }
              @megaEvolution[1][0]        = newspec[0] rescue -1
              @zMove[1][0]                = newspec[1] rescue -1
              @ultraBurst[1][0]           = newspec[2] rescue -1

              # Fixing the index registered
              @megaEvolution[1][0] += 1    if @megaEvolution[1][0] == 0 || @megaEvolution[1][0] == 2
              @zMove[1][0] += 1            if @zMove[1][0] == 0 || @zMove[1][0] == 2
              @ultraBurst[1][0] += 1       if @ultraBurst[1][0] == 0 || @ultraBurst[1][0] == 2

              opponent_choices_received = true
            when /<BAT dead>/
              # Aborts battle via exception to run scene cleanup and end the match.
              $network.opponent_disconnected = true if $network
              @decision = 0
              $game_temp.in_battle = false
              $game_switches[:In_Battle] = false
              Kernel.pbMessage(_INTL("The opponent disconnected."))
              raise BattleAbortedException.new
            when /<BAT forfeit>/
              # Aborts battle via exception to run scene cleanup and end the match.
              $network.opponent_disconnected = true if $network
              @decision = 0
              $game_temp.in_battle = false
              $game_switches[:In_Battle] = false
              Kernel.pbMessage(_INTL("The opponent forfeited."))
              raise BattleAbortedException.new
          end
        end

        # Register action of opponent correctly if necessary
        if @choices[1] && (@choices[1][0] == 1 || @choices[1][0] == :move)
          if @zMove[1][pbGetOwnerIndex(1)] == 1 && @battlers[1].zmoves && @battlers[1].zmoves[@choices[1][1]]
            @choices[1][2] = @battlers[1].zmoves[@choices[1][1]]
          elsif @choices[1][2]
            matching_move = @battlers[1].moves.find { |m| m && m.move == @choices[1][2].move } if @battlers[1] && @battlers[1].moves
            @choices[1][2] = matching_move if matching_move
          end
          @choices[1][2].battle = self if @choices[1][2] && @choices[1][2].respond_to?(:battle=)
          @choices[1][3] = @choices[1][3] ^ 1 if @doublebattle && (@choices[1][0] == 1 || @choices[1][0] == :move) && @choices[1][3] && @choices[1][3] >= 0
          @battlers[1].selectedMove = @choices[1][2].move if @choices[1][2]
        end

        if @doublebattle && @choices[3] && (@choices[3][0] == 1 || @choices[3][0] == :move)
          if @zMove[1][pbGetOwnerIndex(3)] == 3 && @battlers[3].zmoves && @battlers[3].zmoves[@choices[3][1]]
            @choices[3][2] = @battlers[3].zmoves[@choices[3][1]]
          elsif @choices[3][2]
            matching_move = @battlers[3].moves.find { |m| m && m.move == @choices[3][2].move } if @battlers[3] && @battlers[3].moves
            @choices[3][2] = matching_move if matching_move
          end
          @choices[3][2].battle = self if @choices[3][2] && @choices[3][2].respond_to?(:battle=)
          @choices[3][3] = @choices[3][3] ^ 1 if @doublebattle && (@choices[3][0] == 1 || @choices[3][0] == :move) && @choices[3][3] && @choices[3][3] >= 0
          @battlers[3].selectedMove = @choices[3][2].move if @choices[3][2]
        end

        break if @decision>0
        PBDebug.logonerr{
           pbAttackPhase
        }
        break if @decision>0
        PBDebug.logonerr{
           pbEndOfRoundPhase
        }
        break if @decision>0
        @turncount+=1
      end
      return pbEndOfBattle(canlose)
    rescue Exception => e
      if e.is_a?(BattleAbortedException) || e.class.to_s =~ /BattleAbortedException/
        # Clean up scene and reset battle state
        if $network
          $network.opponent_disconnected = true
          $network.instance_variable_set(:@abort_raised, true)
        end
        @decision = 0 if @decision.nil? || @decision <= 0
        if e.message && !e.message.empty? && e.message != "PokeBattle_OnlineBattle::BattleAbortedException" && e.message != "BattleAbortedException"
          Kernel.pbMessage(e.message)
        end
        @scene.pbEndBattle(@decision) if @scene && @scene.respond_to?(:pbEndBattle)
        EntraLinkMultiplayer.in_battle = false
        $game_temp.in_battle = false if $game_temp
        $game_switches[:In_Battle] = false if $game_switches
        EntraLinkMultiplayer.reset_position_cache
        $network = nil
        return @decision
      else
        raise e
      end
    end
    return @decision
  end

  def pbEndOfBattle(canlose=false)
    $game_temp.in_battle = false
    $game_switches[:In_Battle] = false
    EntraLinkMultiplayer.in_battle = false
    decision = super(canlose)
    $network = nil
    EntraLinkMultiplayer.reset_position_cache
    return decision
  end

  def receive_initial_seed
    if @host
      seed = rand(10000000)
      $network.send("<BAT seed=#{seed}>")
      pbSrand(seed)
    else
      if @scene && @scene.sprites && @scene.sprites["messagewindow"]
        @scene.pbShowWindow(1) if @scene.respond_to?(:pbShowWindow)
        @scene.sprites["messagewindow"].text = _INTL("Waiting for opponent to load...")
      end
      seed_timeout = Time.now + 30
      seed_received = false
      until seed_received
        if @scene && @scene.respond_to?(:pbGraphicsUpdate)
          @scene.pbGraphicsUpdate
        else
          Graphics.update
        end
        Input.update
        @scene.pbInputUpdate if @scene && @scene.respond_to?(:pbInputUpdate)

        if Time.now > seed_timeout
          @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
          $network.send("<DSC>") if $network && $network.respond_to?(:send)
          raise BattleAbortedException.new(_INTL("Connection timed out waiting for opponent to load."))
        end

        message = $network.listen
        next unless message
        case message
          when /<ACTI>/
            $network.send("<ACTI>")
          when /<BAT seed=(.*)>/
            seed = $1
            pbSrand($1.to_i)
            seed_received = true
          when /<BAT dead>/
            @decision = 1
            $game_temp.in_battle = false
            $game_switches[:In_Battle] = false
            @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
            raise BattleAbortedException.new(_INTL("The opponent disconnected."))
          when /<BAT forfeit>/
            @decision = 1
            $game_temp.in_battle = false
            $game_switches[:In_Battle] = false
            @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
            raise BattleAbortedException.new(_INTL("The opponent forfeited."))
        end
      end
      @scene.sprites["messagewindow"].text = "" if @scene && @scene.sprites && @scene.sprites["messagewindow"]
    end
  end

end

class PokeBattle_FieldOnline < PokeBattle_Field
  def initialize(battle, field = nil)
    @battle = battle
    @pledge = nil
    @conversion = nil
    @counter = 0
    @counter2 = 0
    @counter3 = 0
    @counter4 = 0
    @counter5 = 0
    @duration = 0
    @duration_condition = nil
    @permanent_condition = nil
    @roll = 0
    @tempFieldIndex = nil
    @overlay = nil
    @overlayCounter = 0

    fe = ($feonline.is_a?(Symbol) && $feonline != 0 && $feonline != :"0") ? $feonline : nil
    fe ||= (field.is_a?(Symbol) && field != 0 && field != :"0") ? field : nil
    fe ||= :INDOOR

    @layer = [:INDOOR]
    if fe != :INDOOR
      @layer.push(fe)
    end
    @effect = @layer[-1]
    setData
  end

  def getRoll(update_roll: false, maximize_roll: false, rollmodifier: 0)
    return :QMARKS if !update_roll && !@fieldroll
    super(update_roll: update_roll, maximize_roll: maximize_roll, rollmodifier: rollmodifier)
  end

  def getOVRoll(update_roll: false, maximize_roll: false, rollmodifier: 0)
    return :QMARKS if !update_roll && !@overlayroll
    super(update_roll: update_roll, maximize_roll: maximize_roll, rollmodifier: rollmodifier)
  end

  def backdrop
    if @overlay && $cache.FEData[@overlay] && $cache.FEData[@overlay].graphic
      return $cache.FEData[@overlay].graphic[0]
    end
    return @data.graphic[0] if @effect && @data && @data.graphic
    return $cache.FEData[:INDOOR].graphic[0]
  end
end

# Hardcoded Domain Shift move
class PokeBattle_Move_80D < PokeBattle_Move
  def pbType(attacker, type = @type)
    return :FAIRY if @battle && @battle.isOnline?
    super(attacker, type)
  end

  def pbEffect(attacker, alltargets, hitnum = 0)
    if @battle && @battle.isOnline?
      if @battle.state.effects[:NeverMeltIce]
        @battle.state.effects[:NeverMeltIce] = false
        @battle.weather = 0
        @battle.pbDisplay(_INTL("The Nevermelt ice faded away!"))
        return
      end
      # In online battles, ensure both clients use the exact same field pool and RNG sample
      fieldlist = [:ELECTERRAIN, :GRASSY, :MISTY, :SWAMP, :DESERT, :ICY, :ROCKY, :CAVE, :MOUNTAIN, :DEEPEARTH, :PSYTERRAIN, :HAUNTED, :CITY]
      fieldlist += [:RAINBOW, :FOREST, :FACTORY, :WATERSURFACE, :CRYSTALCAVERN, :SNOWYMOUNTAIN, :HOLY, :FAIRYTALE, :STARLIGHT, :BEWITCHED, :SKY]
      fieldlist = fieldlist - [@battle.FE]
      field = @battle.sample(fieldlist)
      message = _INTL("The Core dictates a new Environment!")
      @battle.setField(field, 6, message, ignoreOverlays: true)
      return
    end
    super(attacker, alltargets, hitnum)
  end
end

# Online multiplayer battle session orchestrator.

class EntraLinkBattleNetwork
  attr_accessor :target_id
  attr_accessor :opponent_disconnected
  attr_accessor :battle

  # Send battle action payload
  def send(msg)
    return if @opponent_disconnected
    EntraLinkMultiplayer.send_message("<ENL battle_msg=#{EntraLinkMultiplayer.build_client_id},#{@target_id},#{msg}>")
  end

  def process_battle_message(msg)
    if msg == "<BAT dead>" && !@opponent_disconnected
      @opponent_disconnected = true
      $game_temp.battle_abort = true if $game_temp
      if @battle
        @battle.abort = true if @battle.respond_to?(:abort=)
        @battle.decision = 4 if @battle.respond_to?(:decision=)
      end
      Kernel.pbMessage(_INTL("The opponent disconnected."))
      raise PokeBattle_OnlineBattle::BattleAbortedException.new
    end
    return msg
  end

  def listen
    if !EntraLinkMultiplayer.is_connected? || (@opponent_disconnected && !instance_variable_get(:@abort_raised))
      instance_variable_set(:@abort_raised, true)
      $game_temp.battle_abort = true if $game_temp
      if @battle
        @battle.abort = true if @battle.respond_to?(:abort=)
        @battle.decision = 4 if @battle.respond_to?(:decision=)
      end

      klass = PokeBattle_OnlineBattle::BattleAbortedException

      if !@opponent_disconnected
        @opponent_disconnected = true
        raise klass.new("Connection to the server was lost.")
      else
        reason = EntraLinkMultiplayer.get_battle_abort_reason rescue :disconnect
        if reason == :timeout
          raise klass.new("You did not select your moves in time.")
        elsif reason == :forfeit
          raise klass.new("The opponent forfeited.")
        else
          raise klass.new("The opponent disconnected.")
        end
      end
    end

    if queued_msg = EntraLinkMultiplayer.pop_battle_message
      return process_battle_message(queued_msg)
    end

    EntraLinkMultiplayer.update_ping_display if EntraLinkMultiplayer.is_connected?

    return nil
  end
end



def pbStartEntraLinkBattle(opponent_id, opponent_name, is_host = false, is_double = false, timer_duration = nil)
  EntraLinkMultiplayer.in_battle = true
  EntraLinkMultiplayer.clear_battle_message_queue

  begin
    effective_timer = timer_duration.nil? ? 60 : timer_duration

  # Snapshot & Neutralize single-player passwords and difficulty settings to prevent battle desync
  switches_to_neutralize = [
    :FieldFrenzy,
    :No_Damage_Rolls,
    :Gen_5_Weather,
    :No_Mega_Limit,
    :No_Z_Move,
    :No_Mega_Evolution,
    :Trade_Power_For_Accuracy,
    :Nuzlocke_Mode,
    :Inversemode,
    :Only_Pulse_2,
    :Max_Trainer_IVs_Password,
    :Empty_Trainer_IVs_Password,
    :Empty_EVs_Password,
    :Full_IVs,
    :Empty_IVs_Password,
    :Flat_EV_Password,
    :Offset_Trainer_Levels,
    :Percent_Trainer_Levels,
    :Level_999,
    :Level_qmarks,
    :Blindstep,
    :Friends_Help_Plz,
    :Only_Ally_Moves,
    :RenegadeRoute
  ]
  variables_to_neutralize = [
    :DifficultyModes,
    :Level_Offset_Value,
    :Level_Offset_Percent,
    :LuckMoves,
    :DomainShift
  ]

  saved_switches = {}
  if $game_switches
    switches_to_neutralize.each do |sw|
      saved_switches[sw] = $game_switches[sw]
      $game_switches[sw] = false
    end
  end

  saved_variables = {}
  if $game_variables
    variables_to_neutralize.each do |var|
      saved_variables[var] = $game_variables[var]
      $game_variables[var] = 0
    end
  end

  # Helper to reset forced field effects
  reset_field_effect = lambda do
    $game_variables[:Forced_Field_Effect] = 0
    $game_variables[:AltFieldGraphic] = 0
    $game_variables[:Forced_BaseField] = 0
    $feonline = :INDOOR
  end

  $network = EntraLinkBattleNetwork.new
  $network.target_id = opponent_id

  $game_temp.entra_link_parties ||= {}

  for pkmn in $Trainer.party
    pkmn.heal
  end

  selected_party = nil
  pbFadeOutIn(99999) {
    scene = PokemonScreen_Scene.new
    screen = PokemonScreen.new(scene, $Trainer.party)
    ruleset = PokemonRuleSet.new
    ruleset.setNumberRange(is_double ? 2 : 1, 6)
    selected_party = screen.pbPokemonMultipleEntryScreenEx(ruleset)
  }

  if !selected_party || selected_party.length == 0
    EntraLinkMultiplayer.send_message("<ENL battle_party=#{EntraLinkMultiplayer.build_client_id},#{opponent_id},CANCEL>")
    reset_field_effect.call
    $network = nil
    return
  end

  begin
    payload_obj = {
      :party => selected_party,
      :trainertype => ($Trainer ? $Trainer.trainertype : 1),
      :outfit => ($Trainer ? ($Trainer.outfit rescue 0) : 0),
      :character_name => ($game_player ? $game_player.character_name : nil),
      :timer => effective_timer
    }
    fe_send = ($game_variables[:Forced_Field_Effect].is_a?(Symbol) && $game_variables[:Forced_Field_Effect] != 0 && $game_variables[:Forced_Field_Effect] != :"0") ? $game_variables[:Forced_Field_Effect] : :INDOOR
    payload_obj[:field] = fe_send if is_host
    party_data = [Marshal.dump(payload_obj)].pack("m").delete("\n")
    EntraLinkMultiplayer.send_message("<ENL battle_party=#{EntraLinkMultiplayer.build_client_id},#{opponent_id},#{party_data}>")
  rescue => e
    Kernel.pbMessage(_INTL("Failed to prepare party data: {1}", e.message))
    reset_field_effect.call
    $network = nil
    return
  end

  $game_temp.entra_link_parties ||= {}

  msgwindow = Window_AdvancedTextPokemon.newWithSize(_INTL("Waiting for {1} to select their team...", opponent_name), 0, Graphics.height - 96, Graphics.width, 96, nil)
  msgwindow.z = 99999

  opponent_party = nil
  timeout = Time.now + 90
  loop do
    if !EntraLinkMultiplayer.is_connected?
      Kernel.pbMessage(_INTL("Connection to the server was lost."))
      break
    end
    Graphics.update
    Input.update
    pbUpdateSceneMap if $scene && $scene.is_a?(Scene_Map)
    if msgwindow
      rem = [0, (timeout - Time.now).ceil].max
      msgwindow.text = _INTL("Waiting for {1} to select their team... ({2}s)", opponent_name, rem)
      msgwindow.update
    end

    if $game_temp.entra_link_parties[opponent_id]
      payload = $game_temp.entra_link_parties[opponent_id]
      $game_temp.entra_link_parties.delete(opponent_id)
      if payload == "CANCEL"
        Kernel.pbMessage(_INTL("{1} cancelled the battle.", opponent_name))
        break
      else
        begin
          payload_obj = Marshal.load(payload.unpack("m")[0])
          if payload_obj.is_a?(Hash)
            opponent_party = payload_obj[:party]
            $game_temp.entra_link_players[opponent_id] ||= {}
            $game_temp.entra_link_players[opponent_id][:trainertype] = payload_obj[:trainertype] if payload_obj[:trainertype]
            $game_temp.entra_link_players[opponent_id][:outfit] = payload_obj[:outfit] if payload_obj[:outfit]
            $game_temp.entra_link_players[opponent_id][:character_name] = payload_obj[:character_name] if payload_obj[:character_name]
            if payload_obj[:timer]
              effective_timer = payload_obj[:timer].to_i
            end
            if payload_obj[:field]
              f_rec = payload_obj[:field]
              f_rec = f_rec.to_sym if f_rec.is_a?(String)
              f_rec = :INDOOR if f_rec == 0 || f_rec == :"0" || f_rec.nil? || !f_rec.is_a?(Symbol)
              $game_variables[:Forced_Field_Effect] = f_rec
              $feonline = f_rec
            end
          else
            opponent_party = payload_obj
          end
        rescue
          Kernel.pbMessage(_INTL("Failed to load {1}'s party data.", opponent_name))
        end
        break
      end
    end

    if !$game_temp.entra_link_players[opponent_id] && !$game_temp.entra_link_parties[opponent_id]
      Kernel.pbMessage(_INTL("{1} disconnected.", opponent_name))
      break
    end

    if Time.now > timeout
      Kernel.pbMessage(_INTL("Connection timed out while waiting for {1}.", opponent_name))
      EntraLinkMultiplayer.send_message("<ENL battle_party=#{EntraLinkMultiplayer.build_client_id},#{opponent_id},CANCEL>")
      break
    end
  end

  msgwindow.dispose

  if !opponent_party
    reset_field_effect.call
    $network = nil
    return
  end

  # Snapshot player party to prevent item loss on crashes
  party_snapshot = nil
  begin
    party_snapshot = Marshal.dump($Trainer.party)
  rescue
    party_snapshot = nil
  end
  items_snapshot = []
  for pkmn in $Trainer.party
    next if !pkmn
    items_snapshot << [pkmn, pkmn.item] if party_snapshot.nil?
    pkmn.itemRecycle = nil if pkmn.respond_to?(:itemRecycle=)
    pkmn.itemInitial = pkmn.item if pkmn.respond_to?(:itemInitial=)
    if pkmn.respond_to?(:itemReallyInitialHonestlyIMeanItThisTime=)
      pkmn.itemReallyInitialHonestlyIMeanItThisTime = pkmn.item
    end
    pkmn.belch = false if pkmn.respond_to?(:belch=)
    pkmn.piece = nil if pkmn.respond_to?(:piece=)
  end

  decision = 0
  scene = pbNewBattleScene

  opp_data = $game_temp.entra_link_players[opponent_id]
  opp_trainertype = (opp_data && opp_data[:trainertype]) ? opp_data[:trainertype] : ($Trainer.trainertype rescue 1)
  opp_outfit = (opp_data && opp_data[:outfit]) ? opp_data[:outfit] : 0

  # Ensure opponent name is valid UTF-8 to prevent Encoding::CompatibilityError
  clean_opponent_name = opponent_name.to_s.dup.force_encoding("UTF-8")
  unless clean_opponent_name.valid_encoding?
    clean_opponent_name = clean_opponent_name.encode("UTF-8", :invalid => :replace, :undef => :replace, :replace => "")
  end

  opponent_trainer = PokeBattle_Trainer.new(clean_opponent_name, opp_trainertype)
  opponent_trainer.outfit = opp_outfit if opponent_trainer.respond_to?(:outfit=)
  opponent_trainer.setForeignID($Trainer)

  tiebreak = is_host ? 1 : 0

  begin
    battle = PokeBattle_OnlineBattle.new(scene, [selected_party], [opponent_party], $Trainer, opponent_trainer, tiebreak, effective_timer)
    battle.internalbattle = false
    battle.doublebattle = is_double

    $network.battle = battle
    battle.shiftStyle = false
    battle.battlescene = ($Settings ? $Settings.battlescene == 0 : true)
    battle.environment = :NONE
    battle.weather = 0
    battle.weatherduration = 0

    bgm = pbGetTrainerBattleBGM(opponent_trainer) rescue "Battle- Trainer.mp3"

    DiscordRPC.onOnlineBattleStart(opponent_name, is_double) rescue nil

    vs_outfit = (opponent_trainer.outfit rescue 0) || 0

    pbBattleAnimation(bgm, opponent_trainer.trainertype, opponent_trainer.name, false, vs_outfit) {
      pbSceneStandby {
        decision = battle.pbStartBattle
      }
    }
  rescue Exception => e
    if e.is_a?(PokeBattle_OnlineBattle::BattleAbortedException) || e.class.to_s =~ /BattleAbortedException/
      decision = 0
      if e.message && !e.message.empty? && e.message != "PokeBattle_OnlineBattle::BattleAbortedException" && e.message != "BattleAbortedException"
        Kernel.pbMessage(e.message)
      end
    else
      raise e
    end
  end

  if $network && $network.opponent_disconnected
    begin
      scene.pbEndBattle(0) if scene && scene.respond_to?(:pbEndBattle)
    rescue
      viewport = scene.instance_variable_get(:@viewport)
      viewport.dispose if viewport && !viewport.disposed?
      sprites = scene.instance_variable_get(:@sprites)
      pbDisposeSpriteHash(sprites) if sprites
    end
  end
  ensure
    # Restore held items and heal party
    if party_snapshot
      snapshot_party = nil
      begin
        snapshot_party = Marshal.load(party_snapshot)
      rescue
        snapshot_party = nil
      end
      if snapshot_party
        limit = [$Trainer.party.length, snapshot_party.length].min
        for i in 0...limit
          pkmn = $Trainer.party[i]
          snap = snapshot_party[i]
          next if !pkmn || !snap
          item_value = snap.respond_to?(:item) ? snap.item : nil
          item_initial = snap.respond_to?(:itemInitial) ? snap.itemInitial : item_value
          if pkmn.respond_to?(:setItem)
            pkmn.setItem(item_value)
          elsif pkmn.respond_to?(:item=)
            pkmn.item = item_value
          end
          pkmn.itemInitial = item_initial if pkmn.respond_to?(:itemInitial=)
          if pkmn.respond_to?(:itemReallyInitialHonestlyIMeanItThisTime=)
            pkmn.itemReallyInitialHonestlyIMeanItThisTime = item_initial
          end
          pkmn.itemRecycle = nil if pkmn.respond_to?(:itemRecycle=)
        end
      end
    elsif items_snapshot && items_snapshot.length > 0
      items_snapshot.each do |pkmn, item|
        next if !pkmn
        if pkmn.respond_to?(:setItem)
          pkmn.setItem(item)
        elsif pkmn.respond_to?(:item=)
          pkmn.item = item
        end
        pkmn.itemInitial = item if pkmn.respond_to?(:itemInitial=)
        if pkmn.respond_to?(:itemReallyInitialHonestlyIMeanItThisTime=)
          pkmn.itemReallyInitialHonestlyIMeanItThisTime = item
        end
        pkmn.itemRecycle = nil if pkmn.respond_to?(:itemRecycle=)
      end
    end

    # Restore passwords and difficulty settings
    if $game_switches && saved_switches
      saved_switches.each do |sw, val|
        $game_switches[sw] = val
      end
    end
    if $game_variables && saved_variables
      saved_variables.each do |var, val|
        $game_variables[var] = val
      end
    end

    $network = nil
    $game_map.autoplay if $game_map
    for pkmn in $Trainer.party
      pkmn.heal if pkmn
    end
    reset_field_effect.call rescue nil
    $game_temp.entra_link_parties.clear if $game_temp && $game_temp.entra_link_parties
    EntraLinkMultiplayer.clear_battle_message_queue
    EntraLinkMultiplayer.clear_trade_message_queue
    EntraLinkMultiplayer.in_battle = false
    $game_temp.in_battle = false if $game_temp
    $game_switches[:In_Battle] = false if $game_switches
    EntraLinkMultiplayer.reset_position_cache if EntraLinkMultiplayer.respond_to?(:reset_position_cache)
    DiscordRPC.onOnlineEnd rescue nil
  end
end


module Input
  class << self
    alias enl_turbo_update update unless method_defined?(:enl_turbo_update)
  end

  def self.update(*args)
    enl_turbo_update(*args)
    if EntraLinkMultiplayer.is_connected? && Graphics.frame_rate != 40
      $speed_up = false
      Graphics.frame_rate = 40
    end
  end
end

module PBDebug
  class << self
    unless method_defined?(:enl_logonerr)
      alias enl_logonerr logonerr
    end
  end

  def self.logonerr
    begin
      yield
    rescue Exception => e
      if e.class.to_s =~ /BattleAbortedException/
        raise e
      else
        if respond_to?(:enl_logonerr)
          enl_logonerr { raise e }
        else
          raise e
        end
      end
    end
  end
end

class PokeBattle_Scene
  alias _entralink_pbGraphicsUpdate pbGraphicsUpdate unless method_defined?(:_entralink_pbGraphicsUpdate)
  def pbGraphicsUpdate(*args)
    if $network && $network.opponent_disconnected && !$network.instance_variable_get(:@abort_raised)
      if EntraLinkMultiplayer.in_battle && @battle && @battle.isOnline?
        $network.instance_variable_set(:@abort_raised, true)
        klass = PokeBattle_OnlineBattle::BattleAbortedException
        reason = EntraLinkMultiplayer.get_battle_abort_reason
        if reason == :timeout
          raise klass.new(_INTL("You did not select your moves in time."))
        elsif reason == :forfeit
          raise klass.new(_INTL("The opponent forfeited."))
        else
          raise klass.new(_INTL("The opponent disconnected."))
        end
      end
    end
    _entralink_pbGraphicsUpdate(*args)
  end
end

alias _entralink_pbTrainerSpriteFile pbTrainerSpriteFile unless defined?(_entralink_pbTrainerSpriteFile)
def pbTrainerSpriteFile(type, outfit = 0)
  filename = _entralink_pbTrainerSpriteFile(type, outfit)
  return filename if filename && pbResolveBitmap(filename)

  if outfit.is_a?(String) && !outfit.empty?
    custom_path = sprintf("Graphics/Characters/%s", outfit)
    return custom_path if pbResolveBitmap(custom_path)
  end

  return filename
end

alias _entralink_getVsTrainerSprite getVsTrainerSprite unless defined?(_entralink_getVsTrainerSprite)
def getVsTrainerSprite(trainerID, outfit = 0, playersided: false)
  if outfit.is_a?(String) && !outfit.empty?
    custom_vs = sprintf("Graphics/Transitions/vsTrainer_%s", outfit)
    return custom_vs, false if pbResolveBitmap(custom_vs)
    custom_vs_player = sprintf("Graphics/Transitions/vsPlayer_%s", outfit)
    return custom_vs_player, true if pbResolveBitmap(custom_vs_player)
  end
  return _entralink_getVsTrainerSprite(trainerID, outfit, playersided: playersided)
end

class PokeBattle_Trainer
  alias _entralink_fullname fullname unless method_defined?(:_entralink_fullname)
  def fullname
    _entralink_fullname
  rescue Encoding::CompatibilityError
    t_name = self.name.to_s.dup.force_encoding("UTF-8")
    unless t_name.valid_encoding?
      t_name = t_name.encode("UTF-8", :invalid => :replace, :undef => :replace, :replace => "")
    end
    t_type_name = (self.trainerTypeName rescue "").to_s
    t_title = (pbGetMessageFromHash(:TrainerTypes, t_type_name) rescue t_type_name).to_s.dup.force_encoding("UTF-8")
    unless t_title.valid_encoding?
      t_title = t_title.encode("UTF-8", :invalid => :replace, :undef => :replace, :replace => "")
    end
    if $cache && $cache.trainertypes && $cache.trainertypes[self.trainertype] && $cache.trainertypes[self.trainertype].checkFlag?(:epithet)
      "#{t_name} #{t_title}".strip
    else
      "#{t_title} #{t_name}".strip
    end
  end
end
