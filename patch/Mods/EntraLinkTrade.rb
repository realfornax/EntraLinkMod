require "securerandom"

# Legality check for multiplayer parties
def isLegalParty?(party)
  return false if !party.is_a?(Array)
  for pkmn in party
    next if !pkmn
    return false if pkmn.level < 1 || pkmn.level > 150
    if pkmn.respond_to?(:iv) && pkmn.iv.is_a?(Array)
      for iv_val in pkmn.iv
        return false if iv_val < 0 || iv_val > 31
      end
    end
    if pkmn.respond_to?(:ev) && pkmn.ev.is_a?(Array)
      total_ev = 0
      for ev_val in pkmn.ev
        return false if ev_val < 0 || ev_val > 255
        total_ev += ev_val
      end
      return false if total_ev > 510
    end
    if pkmn.respond_to?(:moves) && pkmn.moves.is_a?(Array)
      return false if pkmn.moves.length > 4
    end
  end
  return true
end

class Scene_Trade
  def initialize(user)
    @username = user
    @partysent = false
    @pokemonselected = false
    @theirparty = nil
    @theirpartylength = 0
    @theirchosen = nil
    @theirindex = -1
    @index = 1
    preserved_msgs = []
    found_live = false
    while msg = EntraLinkMultiplayer.pop_trade_message
      if msg == "<TRA dead>" && !found_live
        next
      else
        found_live = true
        preserved_msgs.push(msg)
      end
    end
    preserved_msgs.each { |m| EntraLinkMultiplayer.queue_trade_message(m) }
    @viewport = Viewport.new(0,0,Graphics.width,Graphics.height)
    @overlay=SpriteWrapper.new(@viewport)
    @overlay.bitmap = Bitmap.new(Graphics.width,Graphics.height)
    @overlay.z = 1000005
    @overlay2=SpriteWrapper.new(@viewport)
    @overlay2.bitmap = Bitmap.new(Graphics.width,Graphics.height)
    @overlay2.z = 1000009
    @overlay3=SpriteWrapper.new(@viewport)
    @overlay3.bitmap = Bitmap.new(Graphics.width,Graphics.height)
    @overlay3.z = 1000009
    @list=SpriteWrapper.new(@viewport)
    @list.visible = true
    @list.bitmap=RPG::Cache.load_bitmap("Graphics/Pictures/tradebg.png")
    @list.z = 1000004
    @selector=SpriteWrapper.new(@viewport)
    @selector.visible = true
    @selector.bitmap=RPG::Cache.load_bitmap("Graphics/Pictures/Storage/boxpoint1.png")
    @selector.z = 1000006
    @waiting = Window_AdvancedTextPokemon.new("Waiting...")
    @waiting.visible = false
    @waiting.width = 120
    @waiting.x = Graphics.width/2 - 50
    @waiting.y = 160
    @sprite = []
    @spritehidden = []
    @spritex = []
    @spritexhidden = []
    @sprites = {}
    @info=SpriteWrapper.new(@viewport)
    @info.visible = true
    @info.bitmap=RPG::Cache.load_bitmap("Graphics/Pictures/tradebg.png")
    @info.z = 1000008
    @info.visible = false
    @local_offer_id = nil
    @remote_offer_id = nil
    @local_approval = nil
    @remote_approval = nil
    @received = false
    @listreceived = false
  end

  def main
    for pokemon in $Trainer.party
      if pokemon.ot == ""
        pokemon.ot = $Trainer.name
        pokemon.trainerID = $Trainer.id
      end
    end
    mylist
    Graphics.transition
    loop do
      Graphics.update
      Input.update
      update
      if $scene != self
        break
      end
      if Input.trigger?(Input::B)
        if Kernel.pbConfirmMessage(_INTL("Would you like to cancel the trade?"))
          $scene=Scene_Map.new
          $network.send("<TRA dead>")
          $network.send("<DSC>")
        end
      end
    end
    Graphics.freeze
    @waiting.dispose if @waiting
    @list.dispose if @list
    @overlay.dispose if @overlay
    @overlay2.dispose if @overlay2
    @overlay3.dispose if @overlay3
    @selector.dispose if @selector
    @info.dispose if @info
    for i in 0...6
      @sprite[i].dispose if @sprite[i] != nil
      @spritehidden[i].dispose if @spritehidden[i] != nil
      @spritex[i].dispose if @spritex[i] != nil
      @spritexhidden[i].dispose if @spritexhidden[i] != nil
    end
    @viewport.dispose if @viewport
  end

  def update
    their_info if @received && @pokemonselected
    return unless $scene.equal?(self)
    their_list if @listreceived
    message = $network.listen
    handle(message)
    return unless $scene.equal?(self)
    complete_approved_trade
    return unless $scene.equal?(self)
    for i in 0...6
      @sprite[i].update if @sprite[i] != nil
      @spritehidden[i].update if @spritehidden[i] != nil
      @spritex[i].update if @spritex[i] != nil
      @spritexhidden[i].update if @spritexhidden[i] != nil
    end
    @viewport.update
    @overlay.update
    @overlay2.update
    @overlay3.update
    @selector.update
    check_input
    if !@pokemonselected
      if @index <= 6 || @theirparty != nil
        update_selector_input
        update_selector
      end
    end
    @waiting.update
  end

  def handle(message)
    case message
      when /<TRA party=(.*)>/
        theirparty($1)
      when /\A<TRA offer=(\S+) index=([0-5]) id=([0-9a-f]{32})>\z/
        receiveoffer($1, $2.to_i, $3) if @theirchosen.nil?
      when /\A<TRA accepted=([0-9a-f]{32}):([0-9a-f]{32})>\z/
        approval = [$2, $1]
        if approval == [@local_offer_id, @remote_offer_id]
          @remote_approval = approval
          complete_approved_trade
        end
      when /\A<TRA declined=([0-9a-f]{32}):([0-9a-f]{32})>\z/
        trade_declined if [$2, $1] == [@local_offer_id, @remote_offer_id]
      when /\A<TRA (?:offer=\S+ index=[0-5]|accepted|declined)>\z/
        $network.send("<TRA dead>")
        Kernel.pbMessage(_INTL("Your trade partner is using an older Entra Link trade protocol."))
        $scene = Scene_Map.new
      when /<TRA dead>/
        Kernel.pbMessage("The user exited the trade.")
        $network.send("<DSC>")
        $scene=Scene_Map.new
      end
  end

  def check_input
    return if !Input.trigger?(Input::C) || @pokemonselected
    if @index >= 1 && @index <= 6
      commands=[_INTL("Offer"),_INTL("Summary"),_INTL("Cancel")]
      choice=Kernel.pbMessage(_INTL("What do you want to do?"),commands) unless $Trainer.party[@index-1] == nil

      pkmn = $Trainer.party[@index - 1]
      if choice==0 && (pkmn.item.nil? || pkmn.item == 0 || Kernel.pbConfirmMessageSerious(_INTL("Are you sure you want to trade away your {1}?", getItemName(pkmn.item))))
        serialized = [Marshal.dump(pkmn)].pack("m").delete("\n")
        @local_offer_id = SecureRandom.hex(16)
        return unless $network.send("<TRA offer=#{serialized} index=#{@index - 1} id=#{@local_offer_id}>")
        show_information
        @waiting.visible = true
        @pokemonselected=true
      elsif choice==1
        scene=PokemonSummaryScene.new
        screen=PokemonSummary.new(scene)
        screen.pbStartScreen($Trainer.party,@index - 1)
      end
    else
      return if @theirparty.nil? || @theirparty[@index - 7].nil?
      commands=[_INTL("Summary"),_INTL("Cancel")]
      choice=Kernel.pbMessage(_INTL("What do you want to do?"),commands)
      if choice==0
        scene=PokemonSummaryScene.new
        screen=PokemonSummary.new(scene)
        screen.pbStartScreen(@theirparty,@index - 7)
      end
    end
  end

  def update_selector_input
    if Input.trigger?(Input::RIGHT)
      case @index
        when 1, 3, 5, 7, 9, 11
          @index+=1
        when 2, 4, 6
          @index+=5
        when 8, 10, 12
          @index-=7
        end
      end
    if Input.trigger?(Input::DOWN)
      case @index
        when 1, 2, 3, 4, 7, 8, 9, 10
          @index+=2
        when 5, 6, 11, 12
          @index-=4
        end
      end
    if Input.trigger?(Input::LEFT)
      case @index
        when 2, 4, 6, 8, 10, 12
          @index-=1
        when 1, 3, 5
          @index+=7
        when 7, 9, 11
          @index-=5
      end
    end
    if Input.trigger?(Input::UP)
      case @index
        when 3, 4, 5, 6, 9, 10, 11, 12
          @index-=2
        when 1, 2, 7, 8
          @index+=4
      end
    end
  end

  def update_selector
    case @index
    when 1 then @selector.x = 54; @selector.y = 31
    when 2 then @selector.x = 149; @selector.y = 31
    when 3 then @selector.x = 54; @selector.y = 127
    when 4 then @selector.x = 149; @selector.y = 127
    when 5 then @selector.x = 54; @selector.y = 223
    when 6 then @selector.x = 149; @selector.y = 223
    when 7 then @selector.x = 307; @selector.y = 31
    when 8 then @selector.x = 406; @selector.y = 31
    when 9 then @selector.x = 307; @selector.y = 127
    when 10 then @selector.x = 406; @selector.y = 127
    when 11 then @selector.x = 307; @selector.y = 223
    when 12 then @selector.x = 406; @selector.y = 223
    end
  end

  def theirparty(data)
    @theirparty = Marshal.load(data.unpack("m")[0])
    @listreceived = true
  end

  def their_list
    @listreceived = false
    for i in 0...6
      @spritex[i].dispose if @spritex[i]
      @spritexhidden[i].dispose if @spritexhidden[i]
      @spritex[i] = nil
      @spritexhidden[i] = nil
    end
    @theirpartylength = 0
    @theirpartylength = 1 if @theirparty[0] !=nil
    @theirpartylength = 2 if @theirparty[1] !=nil
    @theirpartylength = 3 if @theirparty[2] !=nil
    @theirpartylength = 4 if @theirparty[3] !=nil
    @theirpartylength = 5 if @theirparty[4] !=nil
    @theirpartylength = 6 if @theirparty[5] !=nil
    for i in 0..@theirpartylength-1
      if @theirparty[i]
        @spritex[i]= PokemonTradeIcon.new(@theirparty[i],@theirparty[i].eggsteps,@theirparty[i].personalID,false,@viewport)
        @spritexhidden[i]= PokemonTradeIcon.new(@theirparty[i],@theirparty[i].eggsteps,@theirparty[i].personalID,false,@viewport)
        @spritexhidden[i].visible = false
        @spritexhidden[i].x = 444
        @spritexhidden[i].y = 87
        @spritexhidden[i].z = 1000009
      end
    end
    @spritex[0].x = 302 if @spritex[0] != nil
    @spritex[0].y = 71 if @spritex[0] != nil
    @spritex[1].x = 401 if @spritex[1] != nil
    @spritex[1].y = 71 if @spritex[1] != nil
    @spritex[2].x = 302 if @spritex[2] != nil
    @spritex[2].y = 167 if @spritex[2] != nil
    @spritex[3].x = 401 if @spritex[3] != nil
    @spritex[3].y = 167 if @spritex[3] != nil
    @spritex[4].x = 302 if @spritex[4] != nil
    @spritex[4].y = 263 if @spritex[4] != nil
    @spritex[5].x = 401 if @spritex[5]!= nil
    @spritex[5].y = 263 if @spritex[5] != nil
    @spritex[0].z = 1000005 if @spritex[0] != nil
    @spritex[1].z = 1000005 if @spritex[1] != nil
    @spritex[2].z = 1000005 if @spritex[2] != nil
    @spritex[3].z = 1000005 if @spritex[3] != nil
    @spritex[4].z = 1000005 if @spritex[4] != nil
    @spritex[5].z = 1000005 if @spritex[5] != nil
  end
  def show_information
    @waiting.visible = false
    @info.visible = true
    pkmn = $Trainer.party[@index - 1]
    itemname = (pkmn.item.nil? || pkmn.item == 0) ? _INTL("NO ITEM") : getItemName(pkmn.item)
    imagepos = []
    @overlay2.bitmap.clear
    @spritehidden[@index-1].visible = true
    m0 = pkmn.moves[0]
    m1 = pkmn.moves[1]
    m2 = pkmn.moves[2]
    m3 = pkmn.moves[3]
    move0 = (m0.nil? || (m0.respond_to?(:move) && m0.move.nil?)) ? "--" : getMoveName(m0.respond_to?(:move) ? m0.move : m0)
    move1 = (m1.nil? || (m1.respond_to?(:move) && m1.move.nil?)) ? "--" : getMoveName(m1.respond_to?(:move) ? m1.move : m1)
    move2 = (m2.nil? || (m2.respond_to?(:move) && m2.move.nil?)) ? "--" : getMoveName(m2.respond_to?(:move) ? m2.move : m2)
    move3 = (m3.nil? || (m3.respond_to?(:move) && m3.move.nil?)) ? "--" : getMoveName(m3.respond_to?(:move) ? m3.move : m3)
     textpositions = [
 [_INTL("#{pkmn.name}"),4,0,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("Lv: #{pkmn.level}"),4,27,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{getAbilityName(pkmn.ability)}"),4,257,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{move0}"),4,149,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{move1}"),4,175,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{move2}"),4,201,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{move3}"),4,227,0,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{itemname}"),4,58,0,Color.new(255,255,255),Color.new(0,0,0)],
 ]
    if pkmn.gender==0
      textpositions.push([_INTL("♂"),227,60,false,Color.new(120,184,248),Color.new(0,120,248)])
    elsif pkmn.gender==1
      textpositions.push([_INTL("♀"),227,60,false,Color.new(248,128,128),Color.new(168,24,24)])
    end
    pbSetExtraSmallFont(@overlay2.bitmap)
    if !pkmn.isEgg?
      pbDrawTextPositions(@overlay2.bitmap,textpositions)
      imagepos = []
      if pkmn.type2.nil?
        imagepos.push([sprintf("Graphics/Icons/type%s",pkmn.type1),186,4,0,0,64,28])
      else
        imagepos.push([sprintf("Graphics/Icons/type%s",pkmn.type1),186,4,0,0,64,28])
        imagepos.push([sprintf("Graphics/Icons/type%s",pkmn.type2),186,4 + 28,0,0,64,28])
      end
      pbDrawImagePositions(@overlay2.bitmap,imagepos)
    end
  end
  def mylist
 textpos = [
 [_INTL("#{$network.username}'s list"),130,6,2,Color.new(255,255,255),Color.new(0,0,0)],
 [_INTL("#{@username}'s list"),385,6,2,Color.new(255,255,255),Color.new(0,0,0)],
 ]
  @overlay.bitmap.font.name="Power Green"
  @overlay.bitmap.font.size=32
  pbDrawTextPositions(@overlay.bitmap,textpos)
  if !@partysent
    #we must serialie the data in order to send the whole class then encode
    #in base 64 (and delete the newline that the packing causes) in order for
    #server not to go beserk (serialised data is binary, server does not understand
    #how to receive this data as it is, encoding in base 64 avoids this)
    party = [Marshal.dump($Trainer.party)].pack("m").delete("\n")
    $network.send("<TRA party="+ party +">")
    @partysent = true
  end
  for i in 0..$Trainer.party.length-1
    @sprite[i] = PokemonTradeIcon.new($Trainer.party[i],$Trainer.party[i].eggsteps,$Trainer.party[i].personalID,false,@viewport)
    @spritehidden[i] = PokemonTradeIcon.new($Trainer.party[i],$Trainer.party[i].eggsteps,$Trainer.party[i].personalID,false,@viewport)
    @spritehidden[i].visible = false if @spritehidden[i] !=nil
    @spritehidden[i].x = 186 if @spritehidden[i] !=nil
    @spritehidden[i].y = 87 if @spritehidden[i] !=nil
    @spritehidden[i].z = 1000009 if @spritehidden[i] !=nil
  end
    @sprite[0].x = 49 if @sprite[0] != nil
    @sprite[0].y = 71 if @sprite[0] != nil
    @sprite[1].x = 144 if @sprite[1] != nil
    @sprite[1].y = 71 if @sprite[1] != nil
    @sprite[2].x = 49 if @sprite[2] != nil
    @sprite[2].y = 167 if @sprite[2] != nil
    @sprite[3].x = 144 if @sprite[3] != nil
    @sprite[3].y = 167 if @sprite[3] != nil
    @sprite[4].x = 49 if @sprite[4] != nil
    @sprite[4].y = 263 if @sprite[4] != nil
    @sprite[5].x = 144 if @sprite[5] != nil
    @sprite[5].y = 263 if @sprite[5] != nil
    @sprite[0].z = 1000005 if @sprite[0] != nil
    @sprite[1].z = 1000005 if @sprite[1] != nil
    @sprite[2].z = 1000005 if @sprite[2] != nil
    @sprite[3].z = 1000005 if @sprite[3] != nil
    @sprite[4].z = 1000005 if @sprite[4] != nil
    @sprite[5].z = 1000005 if @sprite[5] != nil
  end

  def receiveoffer(data, index, offer_id)
    begin
      offer_pkmn = Marshal.load(data.unpack("m")[0])
      if !isLegalParty?([offer_pkmn])
        Kernel.pbMessage(_INTL("An illegal Pokémon was offered by the opponent. The trade will now exit."))
        $network.send("<TRA dead>")
        $scene = Scene_Map.new
        return
      end
      @remote_offer_id = offer_id
      @theirchosen = offer_pkmn
      @theirindex = index
      @received = true
    rescue => e
      Kernel.pbMessage(_INTL("Failed to read the offered Pokémon."))
    end
  end

  def their_info
    @received = false
    @waiting.visible = false
    itemname = (@theirchosen.item.nil? || @theirchosen.item == 0) ? _INTL("NO ITEM") : getItemName(@theirchosen.item)
    @spritexhidden[@theirindex].visible = true
    @overlay3.bitmap.clear
    imagepos2 = []
    mx0 = @theirchosen.moves[0]
    mx1 = @theirchosen.moves[1]
    mx2 = @theirchosen.moves[2]
    mx3 = @theirchosen.moves[3]
    move0x = (mx0.nil? || (mx0.respond_to?(:move) && mx0.move.nil?)) ? "--" : getMoveName(mx0.respond_to?(:move) ? mx0.move : mx0)
    move1x = (mx1.nil? || (mx1.respond_to?(:move) && mx1.move.nil?)) ? "--" : getMoveName(mx1.respond_to?(:move) ? mx1.move : mx1)
    move2x = (mx2.nil? || (mx2.respond_to?(:move) && mx2.move.nil?)) ? "--" : getMoveName(mx2.respond_to?(:move) ? mx2.move : mx2)
    move3x = (mx3.nil? || (mx3.respond_to?(:move) && mx3.move.nil?)) ? "--" : getMoveName(mx3.respond_to?(:move) ? mx3.move : mx3)
    textpositions2 = [
  [_INTL("{1}",@theirchosen.name),262,0,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("Lv: {1}",@theirchosen.level),262,27,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",getAbilityName(@theirchosen.ability)),262,257,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",move0x),262,149,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",move1x),262,175,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",move2x),262,201,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",move3x),262,227,0,Color.new(255,255,255),Color.new(0,0,0)],
  [_INTL("{1}",itemname),262,58,0,Color.new(255,255,255),Color.new(0,0,0)],
  ]
  if @theirchosen.gender == 0
    textpositions2.push([_INTL("♂"),485,60,false,Color.new(120,184,248),Color.new(0,120,248)])
  elsif @theirchosen.gender == 1
    textpositions2.push([_INTL("♀"),485,60,false,Color.new(248,128,128),Color.new(168,24,24)])
 end
  pbSetExtraSmallFont(@overlay3.bitmap)
  if !@theirchosen.isEgg?
    pbDrawTextPositions(@overlay3.bitmap,textpositions2)
    imagepos2 = []
    if @theirchosen.type2.nil?
      imagepos2.push([sprintf("Graphics/Icons/type%s",@theirchosen.type1),444,4,0,0,64,28])
    else
      imagepos2.push([sprintf("Graphics/Icons/type%s",@theirchosen.type1),444,4,0,0,64,28])
      imagepos2.push([sprintf("Graphics/Icons/type%s",@theirchosen.type2),444,4 + 28,0,0,64,28])
    end
    pbDrawImagePositions(@overlay3.bitmap,imagepos2)
  end
 yourName = $Trainer.party[@index-1].isEgg? ? "Egg" : getMonName($Trainer.party[@index-1].species)
 theirName = @theirchosen.isEgg? ? "Egg" : getMonName(@theirchosen.species)
 if Kernel.pbConfirmMessage(_INTL("Trade your #{yourName} for their #{theirName}?"))
   @waiting.visible = true
   approval = [@local_offer_id, @remote_offer_id]
   if $network.send("<TRA accepted=#{approval.join(':')}>")
     @local_approval = approval
     complete_approved_trade
   end
 else
   $network.send("<TRA declined=#{@local_offer_id}:#{@remote_offer_id}>")
   trade_declined
  end
end

def trade_declined
  @waiting.visible = false
  @info.visible=false
  for i in 0...$Trainer.party.length
    @spritehidden[i].visible = false
  end
  for i in 0...@theirpartylength
    @spritexhidden[i].visible = false
  end
  @overlay2.bitmap.clear
  @overlay3.bitmap.clear
  @pokemonselected = false
  @theirchosen = nil
  @theirindex = -1
  @local_offer_id = nil
  @remote_offer_id = nil
  @local_approval = nil
  @remote_approval = nil
  @received = false
  @listreceived = false
end

def complete_approved_trade
  return unless @local_approval && @local_approval == @remote_approval
  return unless EntraLinkMultiplayer.is_connected?
  return if EntraLinkMultiplayer.outgoing_pending?

  @local_approval = nil
  @remote_approval = nil
  execute_trade
end

def execute_trade
  @waiting.visible = false
  old = $Trainer.party[@index - 1]
  @theirchosen.obtainMode = 2
  @theirchosen.obtainLevel = @theirchosen.level
  @theirchosen.happiness = @theirchosen.getCacheData.Happiness
  @theirchosen.pbRecordFirstMoves unless @theirchosen.isEgg?
  @theirchosen.heal
  $Trainer.party[@index - 1] = @theirchosen
  pbFadeOutInWithMusic(99999) {
    evo = EntraLinkTradeAnimation.new
    evo.pbStartScreen(old, @theirchosen, $network.username, @username)
    evo.pbTrade
    evo.pbEndScreen
  }

  if !@theirchosen.isEgg?
    $Trainer.pokedex.setSeen(@theirchosen)
    $Trainer.pokedex.setOwned(@theirchosen)
  end
  $scene=Scene_Trade.new(@username)
end

end

class PokemonTradeIcon < PokemonIconSprite
  attr_accessor :selected
  attr_accessor :active

  def initialize(pokemon, eggsteps, personalID, active, viewport = nil)
    super(pokemon, viewport)
    @eggsteps = eggsteps
    @personalID = personalID
    @active = active
    @selected = false
  end
end

def pbSetExtraSmallFont(bitmap)
  bitmap.font.name = MessageConfig.pbGetSystemFontName
  bitmap.font.size = 32
end

class EntraLinkTradeAnimation < PokemonTradeScene
  def pbRunPictures(pictures, sprites)
    loop do
      for i in 0...pictures.length
        pictures[i].update
      end
      for i in 0...sprites.length
        sprites[i].update if sprites[i].respond_to?(:update)
        if sprites[i].is_a?(IconSprite)
          setPictureIconSprite(sprites[i], pictures[i])
        else
          setPictureSprite(sprites[i], pictures[i])
        end
      end
      Graphics.update
      Input.update
      running = false
      for i in 0...pictures.length
        running = true if pictures[i].running?
      end
      break if !running
    end
  end

  def pbScene1
    spriteBall = IconSprite.new(0, 0, @viewport)
    pictureBall = PictureEx.new(0)
    picturePoke = PictureEx.new(0)
    # Starting position of ball
    pictureBall.moveVisible(1, true)
    pictureBall.moveName(1, sprintf("Graphics/Pictures/Battle/%s", @pokemon.ballused))
    pictureBall.moveOrigin(1, PictureOrigin::Center)
    pictureBall.moveXY(0, 1, Graphics.width / 2, 48)
    # Starting position of sprite
    picturePoke.moveVisible(1, true)
    picturePoke.moveOrigin(1, PictureOrigin::Center)
    rsprite1 = @sprites["rsprite1"]
    rsprite1.ox = 0
    rsprite1.oy = 0
    picturePoke.moveXY(0, 1, rsprite1.x, rsprite1.y)
    # Change sprite color
    delay = picturePoke.totalDuration + 4
    picturePoke.moveColor(10, delay, Color.new(31 * 8, 22 * 8, 30 * 8, 255))
    # Recall
    delay = picturePoke.totalDuration
    picturePoke.moveSE(delay, "Audio/SE/recall")
    pictureBall.moveName(delay, sprintf("Graphics/Pictures/Battle/%s_open", @pokemon.ballused))
    # Move sprite to ball
    picturePoke.moveZoom(15, delay, 0)
    picturePoke.moveXY(15, delay, Graphics.width / 2, 48)
    picturePoke.moveSE(delay + 10, "Audio/SE/jumptoball")
    picturePoke.moveVisible(delay + 15, false)
    pictureBall.moveName(picturePoke.totalDuration + 2, sprintf("Graphics/Pictures/Battle/%s", @pokemon.ballused))
    delay = picturePoke.totalDuration + 20
    pictureBall.moveXY(12, delay, Graphics.width / 2, -32)
    pbRunPictures(
      [picturePoke, pictureBall],
      [@sprites["rsprite1"], spriteBall]
    )
    spriteBall.dispose
  end
end

# Entra Link Trade networking and asset placeholders.

class Scene_Trade
  alias_method :_entralink_main, :main unless method_defined?(:_entralink_main)

  def main
    _entralink_main
    if !$scene.is_a?(Scene_Trade)
      $network = nil
      EntraLinkMultiplayer.clear_trade_message_queue
      EntraLinkMultiplayer.clear_battle_message_queue
      EntraLinkMultiplayer.reset_position_cache if EntraLinkMultiplayer.respond_to?(:reset_position_cache)
      DiscordRPC.onOnlineEnd rescue nil
    end
  end
end

def pbStartEntraLinkTrade(partner_id, partner_name)
  if !isLegalParty?($Trainer.party)
    Kernel.pbMessage(_INTL("Illegal Pokémon have been detected in your party."))
    Kernel.pbMessage(_INTL("Trades are restricted until the illegal Pokémon are removed."))
    return
  end

  $network = EntraLinkTradeNetwork.new(partner_id, partner_name)
  DiscordRPC.onOnlineTradeStart(partner_name) rescue nil
  $scene = Scene_Trade.new(partner_name)
end

# Network proxy for active trades
class EntraLinkTradeNetwork
  attr_accessor :target_id
  attr_accessor :partner_name
  attr_accessor :opponent_disconnected

  def initialize(target_id, partner_name)
    @target_id = target_id
    @partner_name = partner_name
    @opponent_disconnected = false
  end

  def username
    $Trainer ? $Trainer.name : "Player"
  end

  # Send trade command packet to partner
  def send(msg)
    return if @opponent_disconnected
    EntraLinkMultiplayer.send_message("<ENL trade_msg=#{EntraLinkMultiplayer.build_client_id},#{@target_id},#{msg}>")
  end

  # Pull trade messages from queue and check connection
  def listen
    if !EntraLinkMultiplayer.is_connected? || @opponent_disconnected
      @opponent_disconnected = true
      return "<TRA dead>"
    end

    if queued_msg = EntraLinkMultiplayer.pop_trade_message
      @opponent_disconnected = true if queued_msg == "<TRA dead>"
      return queued_msg
    end

    return nil
  end
end


# Validate legality of incoming party
class Scene_Trade
  alias_method :_entralink_theirparty, :theirparty unless method_defined?(:_entralink_theirparty)

  def theirparty(data)
    begin
      decoded_party = Marshal.load(data.unpack("m")[0])
      if !isLegalParty?(decoded_party)
        Kernel.pbMessage(_INTL("Illegal Pokémon have been detected in the opponent's party. The trade will now exit."))
        $network.send("<TRA dead>")
        $scene = Scene_Map.new
        return
      end
      @theirparty = decoded_party
      @listreceived = true
      return
    rescue => e
      # Fallback if decoding fails
    end

    _entralink_theirparty(data)
  end
end
