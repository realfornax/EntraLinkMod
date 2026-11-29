# Networking Layer for Entra Link.
require 'socket'

# Network Configuration
module NetworkConfig
  SERVER_HOST = "entralink.fornax.host"
  SERVER_PORT = 5000
  CONNECTION_TIMEOUT = 3.0
  MESSAGE_TERMINATOR = "\n"
  RECEIVE_FRAME_BUDGET = 0.002
  READ_CHUNK_BYTES = 64 * 1024
  MAX_READ_BUFFER_BYTES = 16 * 1024 * 1024
  MAX_WRITE_BUFFER_BYTES = 16 * 1024 * 1024
  ENTRA_LINK_VERSION = "0.8.2"
  GAME_VERSION = "Rejuv_#{::GAME_VERSION}"
end

# Map 1000 Tileset
ModCacheInjection.hook(:RXtilesets) do
  ts = RPG::Tileset.new
  ts.id = 1000
  ts.name = "Entralink"
  ts.tileset_name = "Entralink"
  ts.autotile_names = ["Ocean(Entralink)", "Waterfall crest (T)", "", "", "", "", ""]

  pass_map = {
    384=>15, 385=>8, 386=>15, 389=>15, 392=>15, 394=>15, 395=>15, 396=>15, 397=>15, 398=>15, 399=>15,
    400=>15, 401=>15, 402=>15, 403=>15, 404=>15, 405=>15, 406=>15, 408=>15, 409=>8, 410=>15, 411=>15,
    412=>15, 414=>15, 415=>15, 416=>15, 418=>15, 420=>15, 422=>15, 424=>15, 425=>15, 426=>15, 428=>15,
    429=>15, 430=>15, 442=>15, 443=>15, 444=>15, 445=>15, 446=>64, 447=>64, 450=>15, 455=>64, 456=>15,
    457=>15, 458=>15, 459=>15, 460=>15, 461=>15, 462=>15, 463=>15, 470=>15, 471=>15, 474=>15, 475=>15,
    476=>15, 477=>15, 478=>15, 479=>15, 509=>15, 510=>15, 517=>15, 518=>15, 521=>15, 522=>15, 529=>15,
    530=>15, 557=>15, 558=>15, 565=>15, 566=>15, 647=>15, 651=>2, 653=>4, 654=>2, 655=>4, 662=>2,
    663=>4, 670=>15, 671=>15
  }
  (48..143).each { |i| pass_map[i] = 15 }

  prio_map = {
    0=>5, 435=>1, 436=>1, 437=>1, 451=>1, 452=>1, 453=>1, 466=>1, 467=>1, 468=>1, 469=>1,
    511=>2, 512=>2, 513=>2, 514=>2, 515=>2, 520=>2, 523=>2, 524=>2, 525=>2, 526=>2, 527=>2,
    532=>2, 533=>2, 534=>2, 535=>2, 540=>2, 541=>2, 542=>2, 543=>2, 548=>2, 549=>2, 550=>2,
    551=>2, 556=>2, 559=>2, 639=>1
  }
  (480..508).each { |i| prio_map[i] = 2 }

  ts.passages = Table.new(2632)
  ts.priorities = Table.new(2632)
  ts.terrain_tags = Table.new(2632)

  pass_map.each { |k, v| ts.passages[k] = v }
  prio_map.each { |k, v| ts.priorities[k] = v }
  [446, 447, 455].each { |k| ts.terrain_tags[k] = 2 }

  $cache.RXtilesets[1000] = ts
end

ModCacheInjection.hook(:mapdata) do
  $cache.mapdata[1000] = MapMetadata.new(1000, nil, {
    Outdoor: false,
    ShowArea: true,
    Bicycle: true,
    SnapEdges: true,
    MapPosition: [5, 14, 9]
  })
end

ModCacheInjection.hook(:mapinfos) do
  info = RPG::MapInfo.new
  info.name = "Entra Link"
  $cache.mapinfos[1000] = info
end

# DiscordRPC
module DiscordRPC
  def self.onOnlineBattleStart(opponent_name, is_double = false)
    return unless $Settings && $Settings.discordRPC == 1
    return unless defined?(Discord) && Discord.connected?

    mode = is_double ? "Double Battle" : "Single Battle"
    is_lan = EntraLinkMultiplayer.is_lan?
    tag = is_lan ? "LAN Battle" : "Online Battle"
    state_msg = is_lan ? "EntraLink LAN #{mode}" : "EntraLink #{mode}"

    @@discordRPCInfo[:details] = "#{tag}: vs #{opponent_name}"
    @@discordRPCInfo[:state] = state_msg
    @@discordRPCInfo[:start_timestamp] = Time.now.to_i
    update
  end

  def self.onOnlineTradeStart(partner_name)
    return unless $Settings && $Settings.discordRPC == 1
    return unless defined?(Discord) && Discord.connected?

    is_lan = EntraLinkMultiplayer.is_lan?
    tag = is_lan ? "LAN Trading" : "Online Trading"
    state_msg = is_lan ? "EntraLink LAN Trade" : "EntraLink Trade"

    @@discordRPCInfo[:details] = "#{tag}: with #{partner_name}"
    @@discordRPCInfo[:state] = state_msg
    @@discordRPCInfo[:start_timestamp] = Time.now.to_i
    update
  end

  def self.onOnlineEnd
    return unless $Settings && $Settings.discordRPC == 1
    return unless defined?(Discord) && Discord.connected?

    exploration
    update
  end
end

# Graphics Frame Update Hook
module Graphics
  class << self
    alias _entra_link_update update unless method_defined?(:_entra_link_update)

    def update
      _entra_link_update

      in_entra_link = ($game_map && $game_map.map_id == EntraLinkMultiplayer::ENTRA_LINK_MAP_ID)

      if $game_map && in_entra_link && EntraLinkMultiplayer.is_connected?

        # Enforce 40 FPS limit when not busy on map
        if !$game_temp.in_battle && !$game_switches[:In_Battle] && !EntraLinkMultiplayer.in_battle && !$scene.is_a?(Scene_Trade)
          if $speed_up || Graphics.frame_rate > 40
            $speed_up = false
            Graphics.frame_rate = 40
          end
        end

        # Send player movement updates only when walking on the map
        if $scene.is_a?(Scene_Map) && !EntraLinkMultiplayer.in_battle && !$scene.is_a?(Scene_Trade)
          EntraLinkMultiplayer.send_position_update
        end

        # Read and parse socket messages on every single Graphics.update frame
        EntraLinkMultiplayer.poll_messages

        # Trigger aborts immediately if disconnected or opponent forfeited/timed out
        if EntraLinkMultiplayer.in_battle && $network && ($network.opponent_disconnected || EntraLinkMultiplayer.has_battle_abort_message?)
          $network.opponent_disconnected = true
          unless $network.instance_variable_get(:@abort_raised)
            $network.instance_variable_set(:@abort_raised, true)
            reason = EntraLinkMultiplayer.get_battle_abort_reason
            msg = case reason
                  when :timeout then _INTL("You did not select your moves in time.")
                  when :forfeit then _INTL("The opponent forfeited.")
                  else _INTL("The opponent disconnected.")
                  end
            klass = defined?(PokeBattle_OnlineBattle::BattleAbortedException) ? PokeBattle_OnlineBattle::BattleAbortedException : RuntimeError
            raise klass.new(msg)
          end
        end

        # Update ping display if on map
        if !$game_temp.in_battle && !$game_switches[:In_Battle] && !EntraLinkMultiplayer.in_battle && $scene.is_a?(Scene_Map)
          EntraLinkMultiplayer.update_ping_display
        end
      else
        # Clean up HUD if not on Entra Link map OR if disconnected
        if ($game_map && $game_map.map_id != EntraLinkMultiplayer::ENTRA_LINK_MAP_ID) || !EntraLinkMultiplayer.is_connected?
          EntraLinkMultiplayer.dispose_ping_display
        end
      end
    end
  end
end

class EntraLinkMultiplayer

  ENTRA_LINK_MAP_ID = 1000

  @@socket = nil
  @@connected = false
  @@read_buffer = "".b
  @@write_buffer = "".b
  @@room_id = "1"

  @@last_sent_x = nil
  @@last_sent_y = nil
  @@last_sent_direction = nil
  @@last_sent_graphic = nil

  @@last_response_received = false
  @@session_response_data = nil
  @@pending_request = nil
  @@expired_request = nil

  @@battle_message_queue = []
  @@trade_message_queue = []

  @@ping_sprite = nil
  @@last_ping_sent = 0

  @@server_version = nil
  @@version_confirmed = false
  @@version_mismatch = false
  @@in_battle = false
  @@client_duplicate = false
  @@room_full = false

  def self.in_battle
    return @@in_battle
  end

  def self.in_battle=(value)
    @@in_battle = value
  end

  def self.is_connected?
    return @@connected == true
  end

  def self.build_client_id
    return $game_temp.entra_link_client_id if $game_temp && $game_temp.entra_link_client_id
    base_id = ($Trainer && $Trainer.id) ? $Trainer.id.to_s : "player_#{rand(100000..999999)}"
    $game_temp.entra_link_client_id = base_id if $game_temp
    return base_id
  end

  def self.socket
    @@socket
  end

  def self.room_id
    return @@room_id
  end

  def self.room_id=(value)
    @@room_id = value
  end

  @@server_host = NetworkConfig::SERVER_HOST
  @@server_port = NetworkConfig::SERVER_PORT
  @@is_lan = false

  def self.server_host
    @@server_host ||= NetworkConfig::SERVER_HOST
  end

  def self.server_host=(value)
    @@server_host = value
  end

  def self.server_port
    @@server_port ||= NetworkConfig::SERVER_PORT
  end

  def self.server_port=(value)
    val = value.to_i
    @@server_port = val > 0 ? val : NetworkConfig::SERVER_PORT
  end

  def self.is_lan?
    @@is_lan == true
  end

  def self.is_lan=(value)
    @@is_lan = (value == true)
  end

  def self.set_server(host, port = NetworkConfig::SERVER_PORT, is_lan = false)
    self.server_host = host
    self.server_port = port
    self.is_lan = is_lan
  end

  def self.reset_network_target!
    @@server_host = NetworkConfig::SERVER_HOST
    @@server_port = NetworkConfig::SERVER_PORT
    @@is_lan = false
  end

  def self.queue_battle_message(msg)
    @@battle_message_queue.push(msg)
  end

  def self.pop_battle_message
    return @@battle_message_queue.shift
  end

  def self.queue_trade_message(msg)
    @@trade_message_queue.push(msg)
  end

  def self.pop_trade_message
    return @@trade_message_queue.shift
  end

  def self.clear_battle_message_queue
    @@battle_message_queue.clear
  end

  def self.clear_trade_message_queue
    @@trade_message_queue.clear
  end

  def self.has_battle_abort_message?
    return true if !is_connected?
    return @@battle_message_queue.any? { |msg| msg == "<BAT dead>" || msg =~ /<BAT forfeit>/ || msg == "<BAT timeout>" }
  end

  def self.get_battle_abort_reason
    return :disconnect if !is_connected?
    if @@battle_message_queue.any? { |msg| msg == "<BAT timeout>" }
      :timeout
    elsif @@battle_message_queue.any? { |msg| msg =~ /<BAT forfeit>/ }
      :forfeit
    else
      :disconnect
    end
  end

  def self.update_ping_display
    return unless is_connected?

    if Time.now.to_f - @@last_ping_sent > 2.0
      send_message("<ENL ping=#{build_client_id},#{Time.now.to_f}>")
      @@last_ping_sent = Time.now.to_f
    end

    if @@ping_sprite.nil? || @@ping_sprite.disposed?
      @@ping_sprite = Sprite.new
      @@ping_sprite.z = 999999
      @@ping_sprite.x = Graphics.width - 120
      @@ping_sprite.y = 10
      @@ping_sprite.bitmap = Bitmap.new(120, 32)
      pbSetSmallFont(@@ping_sprite.bitmap)

      label = self.is_lan? ? "LAN" : "ENL"
      green_color = Color.new(120, 248, 120)
      pbDrawTextPositions(@@ping_sprite.bitmap, [[label, 116, 0, 1, green_color, Color.new(0,0,0)]])
    end
  end

  def self.dispose_ping_display
    if @@ping_sprite && !@@ping_sprite.disposed?
      @@ping_sprite.dispose
      @@ping_sprite = nil
    end
  end

  def self.player_graphic
    char_name = $game_player ? $game_player.character_name : nil
    char_name = pbGetPlayerCharset(:walk) if char_name.nil? || char_name == "" rescue "trainer001"
    trainer_type = $Trainer ? $Trainer.trainertype : 1
    outfit = $Trainer ? ($Trainer.outfit rescue 0) : 0
    trans_val = ($game_player && $game_player.transparent) ? 1 : 0
    return "#{char_name}^#{trainer_type}^#{outfit}^#{trans_val}"
  end

  def self.connect_to_server
    return true if @@connected

    @@expired_request = nil
    @@version_confirmed = false
    @@version_mismatch = false
    @@room_full = false

    begin
      target_host = self.server_host
      target_port = self.server_port

      socket_thread = Thread.new do
        begin
          TCPSocket.new(target_host, target_port)
        rescue => e
          e
        end
      end

      join_result = socket_thread.join(NetworkConfig::CONNECTION_TIMEOUT)

      if join_result.nil?
        socket_thread.kill rescue nil
        raise Errno::ETIMEDOUT, "Connection timed out."
      end

      result = socket_thread.value
      if result.is_a?(Exception)
        raise result
      else
        @@socket = result
      end

      @@read_buffer = "".b
      @@write_buffer = "".b

      @@socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1) rescue nil
      @@socket.sync = true rescue nil
      @@connected = true
      build_client_id
      $game_temp.entra_link_players = {}
      $game_temp.entra_link_spawn_x = nil
      $game_temp.entra_link_spawn_y = nil

      trainer_name_safe = ($Trainer && $Trainer.name) ? $Trainer.name : "player"

      send_message("<ENL version=#{build_client_id},#{NetworkConfig::ENTRA_LINK_VERSION},#{NetworkConfig::GAME_VERSION}>")
      unless wait_for_version_ack
        Kernel.pbMessage(_INTL("Server did not respond to version check.")) unless @@version_mismatch
        disconnect_from_server if @@connected
        return false
      end

      send_message("<ENL join=#{build_client_id},#{trainer_name_safe},#{@@room_id},#{player_graphic}>")
      send_message("<ENL sync=#{build_client_id},#{trainer_name_safe},#{@@room_id},#{player_graphic}>")
      wait_for_spawn
      return false unless @@connected
      if !$game_temp.entra_link_spawn_x || !$game_temp.entra_link_spawn_y
        Kernel.pbMessage(_INTL("Could not enter the Entra Link. Please try again.")) unless @@room_full
        disconnect_from_server
        return false
      end

      return true
    rescue => e
      PBDebug.log("Network error in connect_to_server: #{e.class} - #{e.message}") if defined?(PBDebug)
      unless @@room_full || @@version_mismatch
        if self.is_lan?
          Kernel.pbMessage(_INTL("Could not connect to LAN server ({1}:{2}).\nPlease check the IP address, and ensure the host has started the server.", self.server_host, self.server_port))
        else
          Kernel.pbMessage(_INTL("Could not connect to the Entra Link server. Please try again."))
        end
      end
      @@connected = false
      @@socket.close rescue nil if @@socket
      @@socket = nil
      return false
    end
  end

  def self.disconnect_from_server
    return unless @@connected

    begin
      trainer_name_safe = ($Trainer && $Trainer.name) ? $Trainer.name : "player"
      send_message("<ENL left=#{build_client_id},#{trainer_name_safe}>")
      @@socket.close rescue nil if @@socket
    rescue => e
      PBDebug.log("Network error in disconnect_from_server: #{e.message}") if defined?(PBDebug)
    ensure
      @@socket = nil
      @@read_buffer = "".b
      @@write_buffer = "".b
      @@connected = false
      @@last_sent_x = nil
      @@last_sent_y = nil
      @@last_sent_direction = nil
      @@last_sent_graphic = nil
      $game_temp.entra_link_players = {} if $game_temp
      dispose_ping_display
      @@room_id = "1"
      EntraLinkServer.stop rescue nil if defined?(EntraLinkServer)
      DiscordRPC.onOnlineEnd rescue nil
    end
  end

  def self.leave_entra_link(show_message = true)
    return unless $game_map && $game_map.map_id == ENTRA_LINK_MAP_ID

    if $game_temp.entra_link_prev_map && $game_temp.entra_link_prev_map != ENTRA_LINK_MAP_ID
      $game_temp.player_new_map_id = $game_temp.entra_link_prev_map
      $game_temp.player_new_x = $game_temp.entra_link_prev_x
      $game_temp.player_new_y = $game_temp.entra_link_prev_y
    elsif $PokemonGlobal && $PokemonGlobal.pokecenterMapId && $PokemonGlobal.pokecenterMapId >= 0
      $game_temp.player_new_map_id = $PokemonGlobal.pokecenterMapId
      $game_temp.player_new_x = $PokemonGlobal.pokecenterX || 0
      $game_temp.player_new_y = $PokemonGlobal.pokecenterY || 0
    else
      homedata = $cache.metadata[:home]
      if homedata
        $game_temp.player_new_map_id = homedata[0]
        $game_temp.player_new_x = homedata[1]
        $game_temp.player_new_y = homedata[2]
      else
        $game_temp.player_new_map_id = 1
        $game_temp.player_new_x = 0
        $game_temp.player_new_y = 0
      end
    end
    $game_temp.player_new_direction = 2
    $game_player.transparent = true if $game_player && !show_message
    $scene.transfer_player if $scene && $scene.is_a?(Scene_Map)
    $game_player.transparent = false if $game_player
    if !show_message
      Graphics.transition(20) rescue nil
      Graphics.frame_reset rescue nil
    end
    disconnect_from_server
  end

  # Handle lost socket connection
  def self.handle_connection_lost(message = nil)
    was_in_entra_link = ($game_map && $game_map.map_id == ENTRA_LINK_MAP_ID)
    @@socket.close rescue nil if @@socket
    @@socket = nil
    @@read_buffer = "".b
    @@write_buffer = "".b
    @@connected = false
    $game_temp.entra_link_players = {} if $game_temp
    dispose_ping_display

    if was_in_entra_link && !@@client_duplicate && !@@version_mismatch && !@@room_full && !@@in_battle && !($scene && $scene.is_a?(Scene_Trade))
      Kernel.pbMessage(_INTL(message || "Connection to the Entra Link server was lost."))
    end
    @@client_duplicate = false
    @@version_mismatch = false
    @@room_full = false
  end

  def self.receive_message(deadline = nil)
    return nil unless @@socket && @@connected

    terminator = NetworkConfig::MESSAGE_TERMINATOR
    search_from = 0
    loop do
      if index = @@read_buffer.index(terminator, search_from)
        raw = @@read_buffer.slice!(0, index + terminator.length)
        return raw.strip.force_encoding("UTF-8").scrub("")
      end
      return nil if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      begin
        data = @@socket.read_nonblock(NetworkConfig::READ_CHUNK_BYTES, exception: false)
      rescue IOError, SystemCallError => e
        PBDebug.log("Network error in receive_message: #{e.message}") if defined?(PBDebug)
        handle_connection_lost
        return nil
      end
      return nil if data == :wait_readable
      if data.nil?
        handle_connection_lost
        return nil
      end

      search_from = @@read_buffer.bytesize
      @@read_buffer << data
      if @@read_buffer.bytesize > NetworkConfig::MAX_READ_BUFFER_BYTES
        PBDebug.log("Entra Link read buffer exceeded 16 MiB.") if defined?(PBDebug)
        handle_connection_lost
        return nil
      end
    end
  end

  # Main incoming packet routing table
  def self.parse_entra_link_message(message)
    return if message.nil? || message.empty?

    # Self-filter: Prevent processing our own broadcasted packets (exclude ping so RTT can be measured)
    if message =~ /^<ENL (?:join|move|left|sync|sync_player|anim|battle_party|battle_msg|trade_msg)=([^\,>]+)/
      return if $1 == build_client_id
    elsif message =~ /^<ENL request=[^,>]+,([^,>]+)/
      return if $1 == build_client_id
    elsif message =~ /^<ENL request_response=[^,>]+,[^,>]+,[^,>]+,([^,>]+)/
      return if $1 == build_client_id
    end

    case message
    when /^<ENL battle_msg=([^,]+),([^,]+),.*?(<BAT.*|<DSC.*)>$/
      source_id = $1
      target_id = $2
      bat_msg = $3
      if target_id == build_client_id && session_peer?(source_id, :battle)
        if bat_msg.start_with?("<BAT")
          queue_battle_message(bat_msg)
        elsif bat_msg.start_with?("<DSC")
          queue_battle_message("<BAT dead>")
        end
      end
    when /^<ENL trade_msg=([^,]+),([^,]+),.*?(<TRA.*|<DSC.*)>$/
      source_id = $1
      target_id = $2
      tra_msg = $3
      if target_id == build_client_id && session_peer?(source_id, :trade)
        if tra_msg.start_with?("<TRA")
          queue_trade_message(tra_msg)
        elsif tra_msg.start_with?("<DSC")
          queue_trade_message("<TRA dead>")
        end
      end
    when /<ENL spawn=(\d+),(\d+)>/
      $game_temp.entra_link_spawn_x = $1.to_i
      $game_temp.entra_link_spawn_y = $2.to_i
    when /<ENL version_ok=([^>]+)>/
      @@server_version = $1
      @@version_confirmed = true
    when /<ENL version_mismatch=([^,>]+),([^>]+)>/
      required = $1
      got = $2
      @@version_mismatch = true
      Kernel.pbMessage(_INTL("Entra Link version mismatch.\nServer requires v{1}. Your version: v{2}.\nPlease update the mod.", required, got))
      disconnect_from_server
    when /<ENL (?:room_full|error=server_full|error=room_full)(?:=([^>]+))?>/
      full_room = $1 || @@room_id || "1"
      @@room_full = true
      Kernel.pbMessage(_INTL("Room {1} is full.\nPlease select another room.", full_room))
      disconnect_from_server
    when /<ENL kicked_duplicate>/
      @@client_duplicate = true
      @@socket.close rescue nil if @@socket
      @@socket = nil
      @@read_buffer = "".b
      @@write_buffer = "".b
      @@connected = false
      $game_temp.entra_link_players = {} if $game_temp
      dispose_ping_display

      if $game_map && $game_map.map_id == ENTRA_LINK_MAP_ID
        Kernel.pbMessage(_INTL("Someone else connected using your save file or session.\nYou have been disconnected."))
      end
      @@client_duplicate = false
    when /^<ENL roster=(.*)>$/
      roster_data = $1
      if roster_data && !roster_data.empty?
        roster_data.split("|").each do |entry|
          next if entry.nil? || entry.empty?
          parts = entry.split(",")
          p_id = parts[0]
          next if p_id == build_client_id
          p_name = parts[1] || p_id
          p_x = (parts[2] || 38).to_i
          p_y = (parts[3] || 34).to_i
          p_dir = (parts[4] || 2).to_i
          p_graphic = parts.drop(5).join(",")
          register_player(p_id, p_name, p_x, p_y, p_graphic)
          if $game_temp && $game_temp.entra_link_players && $game_temp.entra_link_players[p_id]
            $game_temp.entra_link_players[p_id][:direction] = p_dir
          end
        end
      end
    when /<ENL join=([^>]+)>/, /<ENL sync=([^>]+)>/
      player_id, player_name, graphic = parse_identity($1)
      if player_id != build_client_id
        if !$game_temp.entra_link_players || !$game_temp.entra_link_players[player_id]
          register_player(player_id, player_name, rand(15) + 5, rand(10) + 5, graphic)
        end
        if $game_player
          trainer_name_safe = ($Trainer && $Trainer.name) ? $Trainer.name : "player"
          send_message("<ENL sync_player=#{build_client_id},#{trainer_name_safe},#{$game_player.x},#{$game_player.y},#{$game_player.direction},#{player_graphic}>")
        end
      end

    when /<ENL sync_player=([^,]+),([^,]+),([^,]+),([^,]+),([^,]+),([^>]+)>/
      player_id = $1
      player_name = $2
      x = $3.to_i
      y = $4.to_i
      dir = $5.to_i
      graphic = $6
      if player_id != build_client_id
        register_player(player_id, player_name, x, y, graphic)
        if $game_temp.entra_link_players[player_id]
          $game_temp.entra_link_players[player_id][:direction] = dir
        end
      end

    when /<ENL move=([^,]+),([^,]+),([^,]+),([^,]+),([^,]+),([^>]+)>/
      player_id = $1
      player_name = $2
      x = $3.to_i
      y = $4.to_i
      direction = $5.to_i
      graphic_full = $6

      base_graphic = graphic_full.split("~")[0] || ""

      register_player(player_id, player_name, x, y, base_graphic) if !$game_temp.entra_link_players[player_id]
      if $game_temp.entra_link_players[player_id]
        graphic_parts = base_graphic.split("^")
        $game_temp.entra_link_players[player_id][:x] = x
        $game_temp.entra_link_players[player_id][:y] = y
        $game_temp.entra_link_players[player_id][:name] = player_name if player_name && !player_name.empty?
        $game_temp.entra_link_players[player_id][:direction] = direction
        $game_temp.entra_link_players[player_id][:character_name] = graphic_parts[0] if graphic_parts[0] && !graphic_parts[0].empty?
        $game_temp.entra_link_players[player_id][:trainertype] = (graphic_parts[1] =~ /^\d+$/ ? graphic_parts[1].to_i : graphic_parts[1].to_sym) if graphic_parts[1]
        $game_temp.entra_link_players[player_id][:outfit] = graphic_parts[2] ? graphic_parts[2].to_i : 0
        $game_temp.entra_link_players[player_id][:transparent] = graphic_parts[3] ? graphic_parts[3].to_i : 0
      end
    when /<ENL request=([^,>]+),([^,>]+),([^,>]+)(?:,([^,>]+))?(?:,([^>]+))?>/
      action = $1
      source_id = $2
      target_id = $3
      field_sym = $4
      timer_val = $5 ? $5.to_i : nil
      handle_session_request(action, source_id, target_id, field_sym, timer_val)
    when /<ENL request_response=([^,>]+),([^,>]+),([^,>]+),([^,>]+)(?:,([^>]+))?>/
      response = $1
      action = $2
      source_id = $3
      target_id = $4
      handle_session_request_response(response, action, source_id, target_id)
    when /^<ENL battle_party=/
      prefix_len = 18 # "<ENL battle_party=".length
      end_idx = message.end_with?(">") ? -2 : -1
      inner = message[prefix_len..end_idx]
      if inner
        first_comma = inner.index(',')
        second_comma = inner.index(',', first_comma + 1) if first_comma
        if first_comma && second_comma
          source_id = inner[0...first_comma]
          target_id = inner[(first_comma + 1)...second_comma]
          party_payload = inner[(second_comma + 1)..-1]
          if target_id == build_client_id && session_peer?(source_id, :battle)
            $game_temp.entra_link_parties ||= {}
            $game_temp.entra_link_parties[source_id] = party_payload
          end
        end
      end
    when /^<ENL anim=([^,]+),(\d+)>/
      player_id = $1
      anim_id = $2.to_i
      if $game_temp.entra_link_players && $game_temp.entra_link_players[player_id]
        $game_temp.entra_link_players[player_id][:animation_id] = anim_id
      end
    when /<ENL left=([^>]+)>/
      player_id, player_name = parse_identity($1)
      if $game_temp.entra_link_players[player_id]
        $game_temp.entra_link_players.delete(player_id)
      end
      if $network && $network.respond_to?(:target_id) && $network.target_id.to_s == player_id.to_s
        queue_battle_message("<BAT dead>")
        queue_trade_message("<TRA dead>")
        $game_temp.battle_abort = true if $game_temp
        $network.opponent_disconnected = true if $network.respond_to?(:opponent_disconnected=)
      end
    when /^<ENL ping=([^,>]+),([^>]+)>/
      if $1 == build_client_id
        sent_time = $2.to_f
        rtt = ((Time.now.to_f - sent_time) * 1000).round
        if @@ping_sprite && !@@ping_sprite.disposed?
          green_color = Color.new(120, 248, 120)
          yellow_color = Color.new(248, 248, 120)
          red_color = Color.new(248, 120, 120)
          color = rtt < 100 ? green_color : (rtt < 250 ? yellow_color : red_color)
          @@ping_sprite.bitmap.clear
          label = self.is_lan? ? "LAN" : "ENL"
          pbDrawTextPositions(@@ping_sprite.bitmap, [[label, 116, 0, 1, color, Color.new(0,0,0)]])
        end
      end
    end
  end

  def self.parse_identity(text)
    return [nil, nil, ""] if text.nil?
    parts = text.split(",")
    return [parts[0], parts[1] || parts[0], parts.drop(2).join(",")]
  end

  def self.register_player(player_id, player_name, x, y, graphic_full = "")
    return unless $game_temp
    $game_temp.entra_link_players ||= {}
    
    clean_name = player_name.to_s.dup.force_encoding("UTF-8")
    unless clean_name.valid_encoding?
      clean_name = clean_name.encode("UTF-8", :invalid => :replace, :undef => :replace, :replace => "")
    end
    
    base_graphic = graphic_full.split("~")[0] || ""
    graphic_parts = base_graphic.split("^")

    player_hash = {
      :name => clean_name,
      :x => x,
      :y => y,
      :direction => 2,
      :graphic => base_graphic,
      :character_name => graphic_parts[0] || "",
      :trainertype => graphic_parts[1] ? (graphic_parts[1] =~ /^\d+$/ ? graphic_parts[1].to_i : graphic_parts[1].to_sym) : ($Trainer ? $Trainer.trainertype : 1),
      :outfit => graphic_parts[2] ? graphic_parts[2].to_i : 0,
      :transparent => graphic_parts[3] ? graphic_parts[3].to_i : 0,
      :sprite => nil
    }

    $game_temp.entra_link_players[player_id] = player_hash
  end

  def self.outgoing_pending?
    !@@write_buffer.empty?
  end

  def self.flush_outgoing(deadline = nil)
    return false unless @@connected && @@socket

    until @@write_buffer.empty?
      chunk = @@write_buffer.byteslice(0, NetworkConfig::READ_CHUNK_BYTES)
      written = @@socket.write_nonblock(chunk, exception: false)
      return true if written == :wait_writable

      @@write_buffer.slice!(0, written)
      break unless deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
    end
    return true
  rescue IOError, SystemCallError => e
    PBDebug.log("Network error in send_message: #{e.message}") if defined?(PBDebug)
    handle_connection_lost
    return false
  end

  def self.send_message(message)
    return false unless @@connected && @@socket

    if @@write_buffer.bytesize + message.bytesize + NetworkConfig::MESSAGE_TERMINATOR.bytesize > NetworkConfig::MAX_WRITE_BUFFER_BYTES
      handle_connection_lost
      return false
    end

    @@write_buffer << message.b << NetworkConfig::MESSAGE_TERMINATOR.b
    flush_outgoing
  end

  def self.poll_messages
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + NetworkConfig::RECEIVE_FRAME_BUDGET
    return unless flush_outgoing

    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      message = receive_message(deadline)
      break unless message
      next if message.empty?

      begin
        parse_entra_link_message(message)
      rescue => e
        PBDebug.log("Error parsing incoming message: #{e.message}") if defined?(PBDebug)
      end
      break if block_given? && yield
    end
    flush_outgoing(deadline) if Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
  end

  def self.send_position_update
    return unless @@connected && $game_map && $game_map.map_id == ENTRA_LINK_MAP_ID
    return unless $game_player

    x = $game_player.x
    y = $game_player.y
    direction = $game_player.direction
    graphic = player_graphic

    return if @@last_sent_x == x && @@last_sent_y == y && @@last_sent_direction == direction && @@last_sent_graphic == graphic

    @@last_sent_x = x
    @@last_sent_y = y
    @@last_sent_direction = direction
    @@last_sent_graphic = graphic
    trainer_name_safe = ($Trainer && $Trainer.name) ? $Trainer.name : "player"
    send_message("<ENL move=#{build_client_id},#{trainer_name_safe},#{x},#{y},#{direction},#{graphic}>")
  end

  # Force immediate position broadcast upon scene transitions (e.g. exiting battle or trade)
  def self.reset_position_cache
    @@last_sent_x = nil
    @@last_sent_y = nil
    @@last_sent_direction = nil
    @@last_sent_graphic = nil
  end

  def self.get_other_players
    return $game_temp.entra_link_players || {}
  end

  def self.session_peer?(source_id, kind)
    if $network
      session_class = kind == :trade ? EntraLinkTradeNetwork : EntraLinkBattleNetwork
      return $network.is_a?(session_class) && $network.target_id.to_s == source_id
    end

    return false unless @@pending_request && @@session_response_data
    return false unless @@session_response_data[:response] == "accept"

    action, target_id = @@pending_request
    expected_kind = action == "trade" ? :trade : :battle
    target_id == source_id && expected_kind == kind
  end

  def self.is_busy?
    return true if @@in_battle || @@pending_request
    return true if $scene && ($scene.is_a?(Scene_Trade) || $scene.class.to_s.include?("Trade"))
    return true if $game_temp && $game_temp.in_battle
    return true if $game_switches && $game_switches[:In_Battle]
    return true if $game_temp && (($game_temp.message_window_showing rescue false) || ($game_temp.menu_calling rescue false))
    return false
  end

  def self.session_player_entries
    entries = []
    get_other_players.each do |player_id, player_data|
      next if player_id == build_client_id
      entries.push([player_id, player_data])
    end
    entries.sort_by! do |entry|
      name = entry[1] && entry[1][:name] ? entry[1][:name].to_s.downcase : entry[0].to_s.downcase
      name
    end
    return entries
  end

  def self.choose_session_player(prompt)
    entries = session_player_entries
    if entries.length == 0
      Kernel.pbMessage(_INTL("There are no other players in this session."))
      return nil
    end
    commands = []
    for entry in entries
      player_name = entry[1] && entry[1][:name] && entry[1][:name] != "" ? entry[1][:name] : entry[0]
      commands.push(player_name)
    end
    commands.push(_INTL("Cancel"))
    choice = Kernel.pbMessage(prompt, commands, commands.length)
    return nil if choice < 0 || choice >= entries.length
    return entries[choice]
  end

  def self.request_session_action(action_str, target_id, timer_sec = 60)
    return false unless @@connected
    field_sym = ($feonline.is_a?(Symbol) && $feonline != 0 && $feonline != :"0") ? $feonline : :INDOOR
    timer_val = timer_sec.nil? ? 60 : timer_sec
    @@last_response_received = false
    @@session_response_data = nil
    @@pending_request = [action_str, target_id]
    @@expired_request = nil
    $game_temp.entra_link_parties&.delete(target_id) if action_str != "trade"
    return true if send_message("<ENL request=#{action_str},#{build_client_id},#{target_id},#{field_sym},#{timer_val}>")

    @@pending_request = nil
    return false
  end

  def self.handle_session_request(action, source_id, target_id, field_sym = nil, timer_val = nil)
    return if target_id != build_client_id
    return unless ["battle", "double_battle", "trade"].include?(action)
    if action == "trade" && $Settings && $Settings.entralink_trades == 1 # Off
      send_message("<ENL request_response=decline,#{action},#{source_id},#{build_client_id}>")
      return
    end
    if (action == "battle" || action == "double_battle") && $Settings && $Settings.entralink_battles == 1 # Off
      send_message("<ENL request_response=decline,#{action},#{source_id},#{build_client_id}>")
      return
    end
    if is_busy?
      send_message("<ENL request_response=decline_busy,#{action},#{source_id},#{build_client_id}>")
      return
    end
    source_data = get_other_players[source_id]
    source_name = (source_data && source_data[:name] && source_data[:name] != "") ? source_data[:name] : source_id

    timer_str = (timer_val == 0) ? _INTL("Unlimited") : _INTL("{1}s", timer_val || 60)
    prompt = _INTL("{1} wants to trade with you. Accept?", source_name)
    if action == "battle"
      prompt = _INTL("{1} wants to battle you (Timer: {2}). Accept?", source_name, timer_str)
    elsif action == "double_battle"
      prompt = _INTL("{1} wants to have a Double Battle with you (Timer: {2}). Accept?", source_name, timer_str)
    end

    if Kernel.pbConfirmMessage(prompt)
      if action == "trade" && !isLegalParty?($Trainer.party)
        Kernel.pbMessage(_INTL("Illegal Pokémon have been detected in your party."))
        Kernel.pbMessage(_INTL("Trades are restricted until the illegal Pokémon are removed."))
        send_message("<ENL request_response=decline,#{action},#{source_id},#{build_client_id}>")
        return
      end
      $game_temp.entra_link_parties&.delete(source_id) if action != "trade"
      return unless send_message("<ENL request_response=accept,#{action},#{source_id},#{build_client_id}>")
      if action == "battle" || action == "double_battle"
        if field_sym.nil? || field_sym.to_s.empty? || field_sym == "0" || field_sym == 0 || field_sym == :"0"
          field_sym = :INDOOR
        else
          field_sym = field_sym.to_sym if field_sym.is_a?(String)
        end
        $game_variables[:Forced_Field_Effect] = field_sym
        $feonline = field_sym
        timer_to_use = timer_val.nil? ? 60 : timer_val
        pbStartEntraLinkBattle(source_id, source_name, false, action == "double_battle", timer_to_use)
      elsif action == "trade"
        pbStartEntraLinkTrade(source_id, source_name)
      end
    else
      send_message("<ENL request_response=decline,#{action},#{source_id},#{build_client_id}>")
    end

  end

  def self.handle_session_request_response(response, action, source_id, target_id)
    return if source_id != build_client_id

    return unless ["accept", "decline", "decline_busy"].include?(response)

    request = [action, target_id]
    if @@expired_request == request && !@@pending_request && !$network
      @@expired_request = nil
      if response == "accept"
        if action == "trade"
          send_message("<ENL trade_msg=#{build_client_id},#{target_id},<TRA dead>>")
        else
          send_message("<ENL battle_party=#{build_client_id},#{target_id},CANCEL>")
        end
      end
      return
    end
    return unless @@pending_request == request
    return if @@last_response_received

    @@last_response_received = true
    target_data = get_other_players[target_id]
    target_name = (target_data && target_data[:name] && target_data[:name] != "") ? target_data[:name] : target_id

    @@session_response_data = {
      :response => response,
      :action => action,
      :target_id => target_id,
      :target_name => target_name
    }
  end

  def self.wait_for_response(timeout_seconds = 30.0, msgwindow = nil)
    return nil unless @@socket && @@connected
    return nil unless @@pending_request
    base_text = msgwindow ? msgwindow.text.sub(/\s*\(\d+s\)$/, '') : ""
    deadline = Time.now + timeout_seconds
    while Time.now < deadline
      break unless @@socket && @@connected
      poll_messages { @@last_response_received } unless $game_map && $game_map.map_id == ENTRA_LINK_MAP_ID
      if msgwindow
        remaining = [0, (deadline - Time.now).ceil].max
        msgwindow.text = "#{base_text} (#{remaining}s)"
        msgwindow.update
      end
      Graphics.update
      Input.update
      break if @@last_response_received
    end
    return @@session_response_data
  ensure
    @@expired_request = @@pending_request if @@connected && @@pending_request && !@@last_response_received
    @@pending_request = nil
  end

  def self.wait_for_version_ack
    deadline = Time.now + 5.0
    while Time.now < deadline
      break unless @@socket && @@connected
      poll_messages { @@version_confirmed }
      break if @@version_confirmed
      Graphics.update
      Input.update
      sleep 0.05
    end
    return @@version_confirmed
  end

  def self.wait_for_spawn
    deadline = Time.now + 5.0
    while Time.now < deadline
      break unless @@socket && @@connected
      poll_messages
      break if $game_temp.entra_link_spawn_x && $game_temp.entra_link_spawn_y
      Graphics.update
      Input.update
      sleep 0.05
    end
  end

  def self.drain_pending_messages
    poll_messages
  end

  def self.mark_spawn_ready
    return unless @@socket && @@connected
    trainer_name_safe = ($Trainer && $Trainer.name) ? $Trainer.name : "player"
    send_message("<ENL spawn_ready=#{build_client_id},#{trainer_name_safe},#{@@room_id},#{player_graphic}>")
  end

  def self.animation(anim_id)
    return unless @@socket && @@connected
    send_message("<ENL anim=#{build_client_id},#{anim_id}>")
  end
end
