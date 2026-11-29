# In-Game LAN Server & Auto-Discovery for Entra Link
# Allows hosting multiplayer directly from the game client
require 'socket'

module EntraLinkServer
  DEFAULT_PORT = 5000
  DISCOVERY_PORT = 5002
  VERSION = NetworkConfig::ENTRA_LINK_VERSION
  MAX_CLIENTS = 16
  MAX_PAYLOAD = 16777216
  SPAWN_X = 38
  SPAWN_Y = 34

  @@server = nil
  @@udp_server = nil
  @@server_thread = nil
  @@udp_thread = nil
  @@running = false
  @@port = DEFAULT_PORT
  # clientId => Hash
  @@clients = {}
  @@mutex = Mutex.new

  def self.running?
    @@running == true
  end

  def self.port
    @@port
  end

  def self.local_ip_addresses
    ips = []
    begin
      Socket.ip_address_list.each do |ai|
        if ai.ipv4? && !ai.ipv4_loopback?
          ips << ai.ip_address
        end
      end
    rescue => e
      PBDebug.log("Error getting local IPs: #{e.message}") if defined?(PBDebug)
    end
    ips << "127.0.0.1" if ips.empty?
    ips.uniq
  end

  # Select primary LAN IP (skipping link-local 169.254.x.x if possible)
  def self.primary_lan_ip
    ips = local_ip_addresses
    preferred = ips.find { |ip| !ip.start_with?("169.254.") && !ip.start_with?("127.") }
    preferred || ips.first || "127.0.0.1"
  end

  def self.start(port = DEFAULT_PORT)
    return true if @@running

    @@mutex.synchronize do
      begin
        @@server = TCPServer.new("0.0.0.0", port)
        @@port = port
      rescue => e
        PBDebug.log("Could not bind server: #{e.message}")
        return false
      end

      @@running = true
      @@clients.clear

      start_discovery_responder
      start_tcp_listener
    end

    return true
  end

  def self.stop
    return unless @@running

    @@mutex.synchronize do
      @@running = false

      begin
        @@udp_server.close if @@udp_server && !@@udp_server.closed?
      rescue => e
      end
      @@udp_thread.kill rescue nil if @@udp_thread
      @@udp_server = nil
      @@udp_thread = nil

      @@clients.each_value do |c|
        begin
          c[:socket].write("<ENL left=#{c[:id]},#{c[:name]}>\n") rescue nil
          c[:socket].close rescue nil
        rescue => e
        end
      end
      @@clients.clear

      begin
        @@server.close if @@server && !@@server.closed?
      rescue => e
      end
      @@server_thread.kill rescue nil if @@server_thread
      @@server = nil
      @@server_thread = nil
    end
  end

  def self.discover_hosts(timeout = 1.2)
    hosts = []
    seen = {}
    client = nil

    begin
      client = UDPSocket.new
      client.setsockopt(Socket::SOL_SOCKET, Socket::SO_BROADCAST, true)
      probe = "<ENL_DISCOVER version=#{VERSION}>\n"

      client.send(probe, 0, "255.255.255.255", DISCOVERY_PORT) rescue nil

      local_ip_addresses.each do |lip|
        parts = lip.split(".")
        if parts.length == 4
          parts[3] = "255"
          bcast = parts.join(".")
          client.send(probe, 0, bcast, DISCOVERY_PORT) rescue nil
        end
      end

      client.send(probe, 0, "127.0.0.1", DISCOVERY_PORT) rescue nil

      end_time = Time.now.to_f + timeout
      while Time.now.to_f < end_time
        remaining = end_time - Time.now.to_f
        break if remaining <= 0

        ready = IO.select([client], nil, nil, [remaining, 0.15].min)
        if ready && ready[0]
          resp, sender = client.recvfrom(512)
          sender_ip = sender[3]
          if resp =~ /<ENL_HOST\s+([^>]+)>/
            raw_attrs = $1
            attrs = {}
            raw_attrs.split(",").each do |pair|
              k, v = pair.split("=", 2)
              attrs[k.strip] = v ? v.strip : "" if k
            end

            host_ip = attrs["host"] || sender_ip
            host_ip = sender_ip if host_ip == "127.0.0.1" && sender_ip != "127.0.0.1"
            host_port = (attrs["port"] || DEFAULT_PORT).to_i
            host_name = attrs["name"] || "Host"
            host_room = attrs["room"] || "1"

            key = "#{host_ip}:#{host_port}"
            unless seen[key]
              seen[key] = true
              hosts << {
                :ip   => host_ip,
                :port => host_port,
                :name => host_name,
                :room => host_room
              }
            end
          end
        end
      end
    rescue => e
      PBDebug.log("Error in discover_hosts: #{e.message}") if defined?(PBDebug)
    ensure
      client.close rescue nil if client
    end

    hosts
  end

  private

  def self.start_discovery_responder
    begin
      @@udp_server = UDPSocket.new
      @@udp_server.setsockopt(Socket::SOL_SOCKET, Socket::SO_REUSEADDR, true) rescue nil
      @@udp_server.bind("0.0.0.0", DISCOVERY_PORT)
    rescue => e
      PBDebug.log("Discovery responder bind failed on port #{DISCOVERY_PORT}: #{e.message}") if defined?(PBDebug)
      return
    end

    @@udp_thread = Thread.new do
      while @@running
        begin
          msg, sender = @@udp_server.recvfrom(512)
          if msg =~ /^<ENL_DISCOVER version=([^>]+)>/
            client_ver = $1.strip
            next if client_ver != VERSION

            raw_name = ($Trainer && $Trainer.name) ? $Trainer.name.to_s : "Host"
            host_name = raw_name.gsub(/[^a-zA-Z0-9_\-\s]/, '').strip[0..19]
            host_name = "Host" if host_name.empty?

            lan_ip = primary_lan_ip
            resp = "<ENL_HOST host=#{lan_ip},port=#{@@port},name=#{host_name},room=1>\n"
            @@udp_server.send(resp, 0, sender[3], sender[1]) rescue nil
          end
        rescue => e
          break unless @@running
        end
      end
    end
  end

  def self.start_tcp_listener
    @@server_thread = Thread.new do
      while @@running
        begin
          sock = @@server.accept

          # Enforce connection cap to prevent thread exhaustion
          client_count = @@mutex.synchronize { @@clients.length }
          if client_count >= MAX_CLIENTS
            sock.write("<ENL error=server_full>\n") rescue nil
            sock.close rescue nil
            next
          end

          Thread.new(sock) do |client_sock|
            handle_client(client_sock)
          end
        rescue => e
          break unless @@running
        end
      end
    end
  end

  def self.handle_client(socket)
    socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1) rescue nil
    socket.sync = true rescue nil
    client_id = nil
    client_name = nil
    client_room = "1"
    version_ok = false

    begin
      while @@running && (raw_line = socket.gets("\n", MAX_PAYLOAD))
        if raw_line.length >= MAX_PAYLOAD && !raw_line.end_with?("\n")
          PBDebug.log("Client #{client_id || 'unknown'} exceeded max payload size. Disconnecting.") if defined?(PBDebug)
          break
        end
        line = raw_line.strip
        next if line.empty?

        if line =~ /^<ENL version=([^,>]+),([^,>]+)(?:,([^>]+))?>/
          client_id = $1
          ver = $2
          if ver == VERSION
            version_ok = true
            socket.write("<ENL version_ok=#{VERSION}>\n") rescue nil
          else
            socket.write("<ENL version_mismatch=#{VERSION},#{ver}>\n") rescue nil
            break
          end
          next
        end

        next unless version_ok

        if line =~ /^<ENL ping=([^,>]+),([^>]+)>/
          socket.write("<ENL ping=#{$1},#{$2}>\n") rescue nil
          next
        end

        if line =~ /^<ENL join=([^,>]+),([^,>]+),([^,>]+),(.*)>$/
          cid = $1
          if client_id && cid != client_id
            PBDebug.log("Client ID mismatch on join: claimed #{cid}, expected #{client_id}") if defined?(PBDebug)
            break
          end
          client_id = cid
          client_name = $2
          client_room = $3
          graphic = $4

          @@mutex.synchronize do
            old_client = @@clients[client_id]
            if old_client && old_client[:socket] != socket
              old_client[:socket].write("<ENL kicked_duplicate>\n") rescue nil
              old_client[:socket].close rescue nil
            end

            @@clients[client_id] = {
              :id        => client_id,
              :socket    => socket,
              :name      => client_name,
              :room_id   => client_room,
              :x         => SPAWN_X,
              :y         => SPAWN_Y,
              :direction => 2,
              :graphic   => graphic,
              :ready     => false
            }
          end

          socket.write("<ENL spawn=#{SPAWN_X},#{SPAWN_Y}>\n") rescue nil
          socket.write("<ENL roster=#{build_roster(client_room, client_id)}>\n") rescue nil
          next
        end

        if line =~ /^<ENL sync=([^,>]+),([^,>]+),([^,>]+),(.*)>$/
          cid = $1
          next if client_id && cid != client_id
          client_id = cid
          client_name = $2
          client_room = $3
          graphic = $4

          @@mutex.synchronize do
            if @@clients[client_id]
              @@clients[client_id][:socket] = socket
              @@clients[client_id][:name] = client_name
              @@clients[client_id][:room_id] = client_room
              @@clients[client_id][:graphic] = graphic
            else
              @@clients[client_id] = {
                :id        => client_id,
                :socket    => socket,
                :name      => client_name,
                :room_id   => client_room,
                :x         => SPAWN_X,
                :y         => SPAWN_Y,
                :direction => 2,
                :graphic   => graphic,
                :ready     => false
              }
              socket.write("<ENL spawn=#{SPAWN_X},#{SPAWN_Y}>\n") rescue nil
            end
          end

          socket.write("<ENL roster=#{build_roster(client_room, client_id)}>\n") rescue nil
          next
        end

        if line =~ /^<ENL spawn_ready=([^,>]+),([^,>]+),([^,>]+),(.*)>$/
          next if client_id && $1 != client_id

          bcast_room = nil
          bcast_msg = nil
          @@mutex.synchronize do
            c = @@clients[client_id]
            if c
              c[:ready] = true
              bcast_room = c[:room_id]
              bcast_msg = "<ENL move=#{c[:id]},#{c[:name]},#{c[:x]},#{c[:y]},#{c[:direction]},#{c[:graphic]}>\n"
            end
          end
          broadcast_to_room(bcast_room, bcast_msg, socket) if bcast_msg
          next
        end

        if line =~ /^<ENL move=([^,>]+),([^,>]+),(\d+),(\d+),(\d+),(.*)>$/
          next if client_id && $1 != client_id

          c_name = $2
          x = $3.to_i
          y = $4.to_i
          dir = $5.to_i
          graphic = $6

          bcast_room = nil
          bcast_msg = nil
          @@mutex.synchronize do
            c = @@clients[client_id]
            if c
              c[:name] = c_name
              c[:x] = x
              c[:y] = y
              c[:direction] = dir
              c[:graphic] = graphic
              if c[:ready]
                bcast_room = c[:room_id]
                bcast_msg = "<ENL move=#{client_id},#{c_name},#{x},#{y},#{dir},#{graphic}>\n"
              end
            end
          end
          broadcast_to_room(bcast_room, bcast_msg, socket) if bcast_msg
          next
        end

        if line =~ /^<ENL sync_player=([^,>]+),([^,>]+),([^,>]+),([^,>]+),([^,>]+),([^>]+)>$/
          cid = $1
          next if client_id && cid != client_id

          c_name = $2
          x = $3.to_i
          y = $4.to_i
          dir = $5.to_i
          graphic = $6

          bcast_room = nil
          bcast_msg = nil
          @@mutex.synchronize do
            c = @@clients[client_id]
            if c
              c[:name] = c_name
              c[:x] = x
              c[:y] = y
              c[:direction] = dir
              c[:graphic] = graphic
              if c[:ready]
                bcast_room = c[:room_id]
                bcast_msg = "#{line}\n"
              end
            end
          end
          broadcast_to_room(bcast_room, bcast_msg, socket) if bcast_msg
          next
        end

        if line =~ /^<ENL anim=([^,>]+),(\d+)>/
          next if client_id && $1 != client_id

          anim_id = $2
          bcast_room = nil
          bcast_msg = nil
          @@mutex.synchronize do
            c = @@clients[client_id]
            if c
              bcast_room = c[:room_id]
              bcast_msg = "<ENL anim=#{client_id},#{anim_id}>\n"
            end
          end
          broadcast_to_room(bcast_room, bcast_msg, socket) if bcast_msg
          next
        end

        if line =~ /^<ENL request=([^,>]+),([^,>]+),([^,>]+)(?:,(.*))?>$/
          action = $1
          source_id = $2
          target_id = $3
          rest = $4

          next if client_id && source_id != client_id

          target_sock = session_recipient(socket, client_id, target_id)&.fetch(:socket)

          if target_sock
            pkt = rest ? "<ENL request=#{action},#{source_id},#{target_id},#{rest}>\n" : "<ENL request=#{action},#{source_id},#{target_id}>\n"
            target_sock.write(pkt) rescue nil
          else
            socket.write("<ENL request_response=decline,#{action},#{source_id},#{target_id}>\n") rescue nil
          end
          next
        end

        if line =~ /^<ENL request_response=([^,>]+),([^,>]+),([^,>]+),([^,>]+)(?:,(.*))?>$/
          resp = $1
          action = $2
          source_id = $3
          target_id = $4
          rest = $5

          next if client_id && target_id != client_id

          target_sock = session_recipient(socket, client_id, source_id)&.fetch(:socket)

          if target_sock
            pkt = rest ? "<ENL request_response=#{resp},#{action},#{source_id},#{target_id},#{rest}>\n" : "<ENL request_response=#{resp},#{action},#{source_id},#{target_id}>\n"
            target_sock.write(pkt) rescue nil
          else
            socket.write("<ENL request_response=decline,#{action},#{source_id},#{target_id}>\n") rescue nil
          end
          next
        end

        if line.start_with?("<ENL battle_party=")
          inner = line[18..-2]
          if inner
            first_comma = inner.index(',')
            second_comma = inner.index(',', first_comma + 1) if first_comma
            if first_comma && second_comma
              source_id = inner[0...first_comma]
              target_id = inner[(first_comma + 1)...second_comma]
              next if client_id && source_id != client_id

              target_sock = session_recipient(socket, client_id, target_id)&.fetch(:socket)
              if target_sock
                target_sock.write("#{line}\n") rescue nil
              end
            end
          end
          next
        end

        if line =~ /^<ENL battle_msg=([^,>]+),([^,>]+),(.*)>$/
          source_id = $1
          target_id = $2
          payload = $3
          next if client_id && source_id != client_id

          target_sock = session_recipient(socket, client_id, target_id)&.fetch(:socket)
          if target_sock
            target_sock.write("<ENL battle_msg=#{source_id},#{target_id},#{payload}>\n") rescue nil
          end
          next
        end

        if line =~ /^<ENL trade_msg=([^,>]+),([^,>]+),(.*)>$/
          source_id = $1
          target_id = $2
          payload = $3
          next if client_id && source_id != client_id

          target = session_recipient(socket, client_id, target_id)
          target_sock = target && target[:socket]
          source_name = client_name || source_id
          target_name = (target && target[:name]) || target_id
          if target_sock
            target_sock.write("<ENL trade_msg=#{source_id},#{target_id},#{source_name},#{target_name},#{payload}>\n") rescue nil
          end
          next
        end

        if line =~ /^<ENL left=([^,>]+),?(.*)?>$/
          cid = $1
          next if client_id && cid != client_id

          cname = $2 || cid
          room = "1"
          @@mutex.synchronize do
            c = @@clients.delete(cid)
            room = c[:room_id] if c
          end
          broadcast_to_room(room, "<ENL left=#{cid},#{cname}>\n", socket)
          break
        end
      end
    rescue => e
      PBDebug.log("Error in client handler: #{e.message}") if defined?(PBDebug)
    ensure
      if client_id
        room = "1"
        cname = client_name || client_id
        broadcast_left = false
        @@mutex.synchronize do
          if @@clients[client_id] && @@clients[client_id][:socket] == socket
            c = @@clients.delete(client_id)
            room = c[:room_id] if c
            broadcast_left = true
          end
        end
        broadcast_to_room(room, "<ENL left=#{client_id},#{cname}>\n") if broadcast_left
      end
      socket.close rescue nil
    end
  end

  def self.session_recipient(socket, sender_id, recipient_id)
    @@mutex.synchronize do
      sender = @@clients[sender_id]
      recipient = @@clients[recipient_id]
      if sender && sender[:socket] == socket && recipient && recipient[:room_id] == sender[:room_id]
        recipient
      end
    end
  end

  def self.build_roster(room_id, except_client_id = nil)
    entries = []
    @@mutex.synchronize do
      @@clients.each do |cid, c|
        next if except_client_id && cid == except_client_id
        next if c[:room_id] != room_id
        next unless c[:ready]
        entries << "#{cid},#{c[:name]},#{c[:x]},#{c[:y]},#{c[:direction]},#{c[:graphic]}"
      end
    end
    entries.join("|")
  end

  def self.broadcast_to_room(room_id, message, except_socket = nil)
    sockets = []
    @@mutex.synchronize do
      @@clients.each_value do |c|
        if c[:room_id] == room_id && c[:socket] != except_socket
          sockets << c[:socket]
        end
      end
    end
    sockets.each { |sock| sock.write(message) rescue nil }
  end
end
