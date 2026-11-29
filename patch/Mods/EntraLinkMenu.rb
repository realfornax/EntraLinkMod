class Game_Temp
  attr_accessor :entra_link_prev_map
  attr_accessor :entra_link_prev_x
  attr_accessor :entra_link_prev_y
  attr_accessor :entra_link_players
  attr_accessor :entra_link_client_id
  attr_accessor :entra_link_spawn_x
  attr_accessor :entra_link_spawn_y
  attr_accessor :entra_link_parties
end

# Register Entra Link natively to the v14 pause menu registry
MenuHandlers.add(:pause_menu, :entra_link,
  name:      proc { _INTL("Entra Link") },
  order:     55,
  condition: proc { |scene, screen| $Trainer && $Trainer.party.length > 0 },
  effect:    proc { |scene, screen|
    scene.pbEndScene
    screen.pbEntraLinkMenuAction
    next :break
  }
)

class PokemonMenu
  def pbEntraLinkRequest(action)
    if action == :trade && !isLegalParty?($Trainer.party)
      Kernel.pbMessage(_INTL("Illegal Pokémon have been detected in your party."))
      Kernel.pbMessage(_INTL("Trades are restricted until the illegal Pokémon are removed."))
      return false
    end

    target = EntraLinkMultiplayer.choose_session_player(
      action == :battle ? _INTL("Choose a player to battle.") : _INTL("Choose a player to trade with.")
    )
    return false if !target
    target_id = target[0]
    target_data = target[1]
    target_name = target_data && target_data[:name] && target_data[:name] != "" ? target_data[:name] : target_id

    action_str = action.to_s.downcase
    timer_sec = 60
    if action == :battle
      double_choice = Kernel.pbMessage(_INTL("Choose battle format:"), [_INTL("Single Battle"), _INTL("Double Battle"), _INTL("Cancel")], -1)
      return false if double_choice < 0 || double_choice == 2
      action_str = (double_choice == 1) ? "double_battle" : "battle"

      @available_fields = []
      if $cache && $cache.FEData
        $cache.FEData.each_key do |key|
          next if key.nil? || key.is_a?(Integer) || key.to_s.include?("INDOOR")
          @available_fields.push(key)
        end
        @available_fields.sort_by! { |key| $cache.FEData[key].name }
      end
      commands = ["0. No Field / Indoor"]
      @available_fields.each_with_index do |sym, index|
        commands.push("#{index + 1}. #{$cache.FEData[sym].name}")
      end
      field_id = Kernel.pbMessage(_INTL("Choose the Field Effect for the battle:"), commands, -1)
      return false if field_id < 0

      sym = (field_id == 0) ? :INDOOR : @available_fields[field_id - 1]
      sym = :INDOOR if sym.nil?
      $game_variables[:Forced_Field_Effect] = sym
      $feonline = $game_variables[:Forced_Field_Effect]

      timer_commands = [
        _INTL("30 Seconds"),
        _INTL("60 Seconds"),
        _INTL("90 Seconds"),
        _INTL("120 Seconds"),
        _INTL("Unlimited"),
        _INTL("Cancel")
      ]
      timer_choice = Kernel.pbMessage(_INTL("Choose Turn Timer:"), timer_commands, -1)
      return false if timer_choice < 0 || timer_choice == 5
      timer_durations = [30, 60, 90, 120, 0]
      timer_sec = timer_durations[timer_choice]
    end

    if EntraLinkMultiplayer.request_session_action(action_str, target_id, timer_sec)
      msgwindow = Kernel.pbCreateMessageWindow
      msgwindow.letterbyletter = false
      msgwindow.text = _INTL("Waiting for {1} to respond...", target_name)

      response_data = EntraLinkMultiplayer.wait_for_response(30.0, msgwindow)
      Kernel.pbDisposeMessageWindow(msgwindow)

      if response_data
        response = response_data[:response]
        if response == "accept"
          if action == :battle
            pbStartEntraLinkBattle(target_id, target_name, true, response_data[:action] == "double_battle", timer_sec)
          elsif action == :trade
            pbStartEntraLinkTrade(target_id, target_name)
          end
        elsif response == "decline_busy"
          Kernel.pbMessage(_INTL("{1} is currently busy.", target_name))
        else
          Kernel.pbMessage(_INTL("{1} declined your request.", target_name))
        end
      elsif EntraLinkMultiplayer.is_connected?
        Kernel.pbMessage(_INTL("No response received from {1}.", target_name))
      end
    elsif !EntraLinkMultiplayer.is_connected?
      Kernel.pbMessage(_INTL("Failed to send request. Are you still connected to the Entra Link server?"))
    end
    return true
  end

  def pbEntraLinkSessionMenu
    commands = [_INTL("Battle"), _INTL("Trade")]
    @menu_actions = [:battle, :trade]

    commands.push(_INTL("Leave Entra Link"))
    @menu_actions.push(:leave)
    commands.push(_INTL("Cancel"))
    @menu_actions.push(:cancel)

    choice = Kernel.pbMessage(_INTL("What would you like to do?"), commands, commands.length)
    return nil if choice < 0 || choice >= @menu_actions.length
    return @menu_actions[choice]
  end

  def pbEntraLinkMenuAction
    # Already connected / inside the Entra Link
    if ($game_map.map_id == EntraLinkMultiplayer::ENTRA_LINK_MAP_ID)
      force_leave = false
      unless EntraLinkMultiplayer.is_connected?
        Kernel.pbMessage(_INTL("Connection to the Entra Link server was lost."))
        force_leave = true
      end

      loop do
        choice = force_leave ? :leave : pbEntraLinkSessionMenu
        if choice == :battle
          break if pbEntraLinkRequest(:battle)
        elsif choice == :trade
          break if pbEntraLinkRequest(:trade)
        elsif choice == :leave
          if force_leave || Kernel.pbConfirmMessage(_INTL("Would you like to leave the Entra Link?"))
            pbFadeOutIn(99999) {
              EntraLinkMultiplayer.leave_entra_link
            }
            break
          end
        else
          break
        end
      end
    else
      # Outside the Entra Link map (connect and transfer)
      if $Trainer.party.length == 0
        Kernel.pbMessage(_INTL("You need at least one Pokémon to enter the Entra Link."))
        return
      end
      if Kernel.pbConfirmMessage(_INTL("Would you like to go to the Entra Link?"))
        connection_success = false
        pbFadeOutIn(99999) {
          loop do
            mode_choice = Kernel.pbMessage(_INTL("Select Entra Link Mode:"), [
              _INTL("Online"),
              _INTL("Host LAN Game"),
              _INTL("Join LAN Game"),
              _INTL("Cancel")
            ], 4)

            is_host = false
            EntraLinkMultiplayer.reset_network_target!

            if mode_choice == 0
            elsif mode_choice == 1
              if defined?(EntraLinkServer)
                if !EntraLinkServer.start(5000)
                  Kernel.pbMessage(_INTL("Failed to start LAN server.\nPlease check your local network permissions."))
                  next
                end
                lan_ip = EntraLinkServer.primary_lan_ip
                lan_port = EntraLinkServer.port
                Kernel.pbMessage(_INTL("LAN Host Active!\nYour LAN IP: {1}:{2}\nOther players can connect via Auto-Search or this IP.", lan_ip, lan_port))
                EntraLinkMultiplayer.set_server("127.0.0.1", lan_port, true)
                EntraLinkMultiplayer.room_id = "1"
                is_host = true
              else
                Kernel.pbMessage(_INTL("LAN Server module is not loaded."))
                next
              end

            elsif mode_choice == 2
              join_choice = Kernel.pbMessage(_INTL("Join LAN Game:"), [
                _INTL("Auto-Search Network"),
                _INTL("Direct IP Entry"),
                _INTL("Back")
              ], 2)

              if join_choice == 2 || join_choice < 0
                next
              end

              if join_choice == 0
                found_hosts = defined?(EntraLinkServer) ? EntraLinkServer.discover_hosts(1.4) : []
                if found_hosts.empty?
                  if Kernel.pbConfirmMessage(_INTL("No active LAN games were found.\nWould you like to enter an IP directly?"))
                    join_choice = 1
                  else
                    next
                  end
                elsif found_hosts.length == 1
                  target_host = found_hosts[0]
                  if Kernel.pbConfirmMessage(_INTL("Found game hosted by {1} at {2}:{3}.\nConnect to this game?", target_host[:name], target_host[:ip], target_host[:port]))
                    EntraLinkMultiplayer.set_server(target_host[:ip], target_host[:port], true)
                    EntraLinkMultiplayer.room_id = target_host[:room] || "1"
                  else
                    next
                  end
                else
                  host_commands = found_hosts.map { |h| "#{h[:name]} (#{h[:ip]}:#{h[:port]})" }
                  host_commands << _INTL("Cancel")
                  selected_index = Kernel.pbMessage(_INTL("Select a LAN Host:"), host_commands, host_commands.length)
                  if selected_index >= 0 && selected_index < found_hosts.length
                    target_host = found_hosts[selected_index]
                    EntraLinkMultiplayer.set_server(target_host[:ip], target_host[:port], true)
                    EntraLinkMultiplayer.room_id = target_host[:room] || "1"
                  else
                    next
                  end
                end
              end

              if join_choice == 1
                direct_aborted = false
                loop do
                  input_ip = Kernel.pbMessageFreeText(
                    _INTL("Enter Host IP (e.g. 192.168.1.5 or 127.0.0.1):"),
                    "",
                    40
                  )
                  input_ip = input_ip.to_s.strip
                  if input_ip.empty? || input_ip.downcase == "exit" || input_ip.downcase == "cancel"
                    direct_aborted = true
                    break
                  end

                  host = input_ip
                  port = NetworkConfig::SERVER_PORT
                  if input_ip =~ /^(.+):(\d+)$/
                    host = $1.strip
                    port = $2.to_i
                  end

                  if host.empty? || port <= 0 || port > 65535
                    Kernel.pbMessage(_INTL("Invalid server address or port!"))
                    next
                  end

                  EntraLinkMultiplayer.set_server(host, port, true)
                  EntraLinkMultiplayer.room_id = "1"
                  break
                end

                next if direct_aborted
              end

            else # Cancel
              break
            end

            if EntraLinkMultiplayer.is_lan?
              EntraLinkMultiplayer.room_id ||= "1"
              connection_success = EntraLinkMultiplayer.connect_to_server
            else
              loop do
                lobby_choice = Kernel.pbMessage(_INTL("Select Entra Link Room:"), [
                  _INTL("Public Room"),
                  _INTL("Private Room"),
                  _INTL("Back")
                ], 3)

                if lobby_choice == 0
                  EntraLinkMultiplayer.room_id = "1"
                  connection_success = EntraLinkMultiplayer.connect_to_server
                  break if connection_success
                elsif lobby_choice == 1
                  loop do
                    room_code = Kernel.pbMessageFreeText(_INTL("Enter Room Code:"), "", 12)
                    room_code = room_code.strip.downcase

                    if room_code.empty? || room_code == "exit" || room_code == "cancel"
                      break
                    end

                    if room_code =~ /^[a-z0-9]+$/
                      EntraLinkMultiplayer.room_id = room_code
                      connection_success = EntraLinkMultiplayer.connect_to_server
                      break
                    else
                      Kernel.pbMessage(_INTL("Invalid Room Code! The code must only contain numbers or alphabets."))
                    end
                  end
                  break if connection_success
                else
                  break
                end
              end
            end

            if !connection_success && is_host
              EntraLinkServer.stop rescue nil if defined?(EntraLinkServer)
            end

            break if connection_success
          end

          if connection_success
            EntraLinkMultiplayer.drain_pending_messages rescue nil
            $game_temp.entra_link_prev_map = $game_map.map_id
            $game_temp.entra_link_prev_x = $game_player.x
            $game_temp.entra_link_prev_y = $game_player.y

            $game_temp.player_new_map_id = EntraLinkMultiplayer::ENTRA_LINK_MAP_ID
            $game_temp.player_new_x = $game_temp.entra_link_spawn_x || 38
            $game_temp.player_new_y = $game_temp.entra_link_spawn_y || 34

            $game_temp.player_new_direction = 2

            if $scene && $scene.is_a?(Scene_Map)
              $scene.transfer_player
            end
            $game_player.transparent = false if $game_player
            EntraLinkMultiplayer.mark_spawn_ready rescue nil
          end
        }
      end
    end
  end
end
