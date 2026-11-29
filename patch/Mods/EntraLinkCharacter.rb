class EntraLinkRemoteCharacter < Game_Character

  attr_accessor :entra_link_id
  attr_accessor :entra_link_name

  def initialize(map, player_id, player_name, x, y, direction = 2, character_name = nil)
    super(map)
    @entra_link_id = player_id
    @entra_link_name = player_name
    @through = true
    @move_speed = 4
    @walk_anime = true
    @step_anime = false
    @direction_fix = false
    @transparent = false

    if character_name && !character_name.empty?
      @character_name = character_name
    else
      player_data = $game_temp.entra_link_players[player_id] if $game_temp && $game_temp.entra_link_players
      if player_data && player_data[:character_name] && !player_data[:character_name].empty?
        @character_name = player_data[:character_name]
      else
        @character_name = EntraLinkMultiplayer.player_graphic.split("^")[0]
      end
    end

    @character_hue = 0
    moveto(x, y)
    @direction = direction || 2
    @pattern = 0
    @anime_count = 0
    
    @target_queue = []
  end

  def queue_movement(new_x, new_y)
    current_x = @target_queue.empty? ? @x : @target_queue.last[0]
    current_y = @target_queue.empty? ? @y : @target_queue.last[1]

    if current_x != new_x || current_y != new_y
      # Snap directly if teleporting or lagging too far (> 4 tiles)
      if (current_x - new_x).abs > 4 || (current_y - new_y).abs > 4
        moveto(new_x, new_y)
        @target_queue.clear
      else
        cx = current_x
        cy = current_y
        while cx != new_x || cy != new_y
          if cx != new_x
            cx += (new_x <=> cx)
            @target_queue.push([cx, cy])
          end
          if cy != new_y
            cy += (new_y <=> cy)
            @target_queue.push([cx, cy])
          end
        end
      end
    end
  end

  def update_from_player(player_data)
    return if !player_data
    @entra_link_name = player_data[:name] if player_data[:name]
    if player_data[:character_name] && player_data[:character_name] != ""
      @character_name = player_data[:character_name]
    elsif @character_name.nil? || @character_name == ""
      @character_name = EntraLinkMultiplayer.player_graphic.split("^")[0]
    end
    
    @transparent = (player_data[:transparent] == 1) if player_data[:transparent]
    
    if player_data[:animation_id]
      @animation_id = player_data[:animation_id]
      player_data.delete(:animation_id)
    end

    new_x = player_data[:x] ? player_data[:x].to_i : nil
    new_y = player_data[:y] ? player_data[:y].to_i : nil
    queue_movement(new_x, new_y) if new_x && new_y
    
    @direction = player_data[:direction].to_i if player_data[:direction] && @target_queue.empty? && new_x == @x && new_y == @y
  end

  def update
    if !moving? && @target_queue && !@target_queue.empty?
      target = @target_queue.shift
      new_x, new_y = target
      
      if new_x > @x
        move_right
      elsif new_x < @x
        move_left
      elsif new_y > @y
        move_down
      elsif new_y < @y
        move_up
      else
        moveto(new_x, new_y)
      end
    end
    
    super
    
    base_speed = 4
    if @character_name
      name_lower = @character_name.downcase
      base_speed = 5 if name_lower.include?("run") || name_lower.include?("bike") || name_lower.include?("surf")
    end
    
    if @target_queue && @target_queue.size >= 2
      @move_speed = base_speed + 1.0
    elsif @target_queue && @target_queue.size > 0
      @move_speed = base_speed + 0.5
    else
      @move_speed = base_speed
    end
  end

  # Prevent remote characters from executing local event trigger callbacks during turning
  def turnGeneric(dir)
    return if @direction_fix
    @direction = dir
    @stop_count = 0
  end

  # Defensive no-op handlers for Game_Character event trigger calls
  def pbCheckEventTriggerAfterTurning; end
  def check_event_trigger_touch(x, y); end
end

# Sprite_Character update hook
class Sprite_Character < RPG::Sprite
  alias entra_link_sprite_update update unless method_defined?(:entra_link_sprite_update)
  
  def update(*args)
    if @character.is_a?(EntraLinkRemoteCharacter)
      @character.update
    end
    entra_link_sprite_update(*args)
  end
end

# Spriteset_Map hooks to manage remote client sprites
class Spriteset_Map
  alias _entra_link_initialize initialize unless method_defined?(:_entra_link_initialize)
  
  def initialize(*args)
    @entra_link_player_characters = {}
    @entra_link_player_sprites = {}
    _entra_link_initialize(*args)
  end

  alias _entra_link_dispose dispose unless method_defined?(:_entra_link_dispose)
  
  def dispose(*args)
    dispose_entra_link_players
    _entra_link_dispose(*args)
  end

  alias _entra_link_update update unless method_defined?(:_entra_link_update)
  
  def update(*args)
    _entra_link_update(*args)
    refresh_entra_link_players
    for sprite in @entra_link_player_sprites.values
      sprite.update if sprite && sprite.character
    end
  end

  def refresh_entra_link_players
    if !@map || @map.map_id != EntraLinkMultiplayer::ENTRA_LINK_MAP_ID || !EntraLinkMultiplayer.is_connected?
      dispose_entra_link_players
      return
    end

    current_players = EntraLinkMultiplayer.get_other_players
    
    @entra_link_player_sprites.keys.each do |player_id|
      next if current_players[player_id]
      @entra_link_player_sprites[player_id].dispose if @entra_link_player_sprites[player_id]
      @entra_link_player_sprites.delete(player_id)
      @entra_link_player_characters.delete(player_id)
    end
    
    current_players.each do |player_id, player_data|
      if !@entra_link_player_characters[player_id]
        remote_character = EntraLinkRemoteCharacter.new(@map, player_id, player_data[:name], player_data[:x], player_data[:y], player_data[:direction] || 2, player_data[:character_name])
        @entra_link_player_characters[player_id] = remote_character
        @entra_link_player_sprites[player_id] = Sprite_Character.new(@viewport1, remote_character)
      else
        @entra_link_player_characters[player_id].update_from_player(player_data)
      end
    end
  end

  def dispose_entra_link_players
    for sprite in @entra_link_player_sprites.values
      sprite.dispose if sprite
    end
    @entra_link_player_sprites.clear
    @entra_link_player_characters.clear
  end
end

class Game_Player
  alias _entralink_animation_id animation_id= unless method_defined?(:_entralink_animation_id)

  def animation_id=(value)
    _entralink_animation_id(value)
    if value && value > 0 && EntraLinkMultiplayer.is_connected? && $game_map && $game_map.map_id == EntraLinkMultiplayer::ENTRA_LINK_MAP_ID
      EntraLinkMultiplayer.animation(value)
    end
  end
end
