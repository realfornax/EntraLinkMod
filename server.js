const net = require('net');

const TCP_PORT = 5000;
const HOST = '0.0.0.0';
const VERSION = '0.7.3';
const SPAWN_X = 38;
const SPAWN_Y = 34;

// Connected clients
const clients = new Map(); // clientId -> { socket, name, x, y, direction, graphic, roomId, ready, joinedAt }

// Shared battle RNG seeds
const battleSeeds = new Map(); // battleId -> Map(turn -> seed)

// Default spawn coordinates
function chooseSpawn() {
  return [SPAWN_X, SPAWN_Y];
}

// Send message to client
function send(socket, message) {
  if (socket && !socket.destroyed) {
    socket.write(message + '\n');
  }
}

// Disconnect duplicate session
function kickDuplicateSocket(socket) {
  if (!socket || socket.destroyed) return;
  socket.end("<ENL kicked_duplicate>\n");
}

// Version mismatch reject
function rejectVersion(socket, gotVersion) {
  if (!socket || socket.destroyed || socket.versionRejected) return;
  socket.versionRejected = true;
  send(socket, `<ENL version_mismatch=${VERSION},${gotVersion || 'unknown'}>`);
  socket.end();
}

// Broadcast message to room
function broadcast(roomId, message, exceptSocket = null) {
  const targetRoom = roomId || '1';
  for (const client of clients.values()) {
    if (client.roomId === targetRoom && client.socket !== exceptSocket) {
      send(client.socket, message);
    }
  }
}

// Broadcast movement to room
function broadcastMove(roomId, message, exceptClientId = null) {
  const targetRoom = roomId || '1';
  for (const [clientId, client] of clients.entries()) {
    if (clientId === exceptClientId) continue;
    if (client.roomId === targetRoom && client.socket && !client.socket.destroyed) {
      send(client.socket, message);
    }
  }
}

// Build room roster payload
function buildRoster(roomId, exceptClientId = null) {
  const targetRoom = roomId || '1';
  const entries = [];
  for (const [clientId, client] of clients.entries()) {
    if (exceptClientId && clientId === exceptClientId) continue;
    if (client.roomId !== targetRoom) continue;
    if (!client.ready) continue;
    entries.push(`${clientId},${client.name || clientId},${client.x || SPAWN_X},${client.y || SPAWN_Y},${client.direction || 2},${client.graphic || ''}`);
  }
  return entries.join('|');
}

// Parse payload parts
function parseKeyValuePayload(payload) {
  const parts = payload.split(',');
  const clientId = parts[0];
  const name = parts[1] || parts[0];
  let roomId = '1';
  let graphic = '';

  if (parts.length >= 3) {
    if (!parts[2].includes('^')) {
      roomId = parts[2] || '1';
      graphic = parts.slice(3).join(',') || '';
    } else {
      graphic = parts.slice(2).join(',') || '';
    }
  }

  return {
    clientId,
    name,
    roomId,
    graphic
  };
}

// Clean up battle seeds
function cleanupBattleSeeds(clientId) {
  for (const battleId of battleSeeds.keys()) {
    if (battleId.split('-').includes(clientId)) {
      battleSeeds.delete(battleId);
    }
  }
}

// TCP Server
const server = net.createServer((socket) => {
  socket.setNoDelay(true);
  socket.buffer = '';
  socket.clientId = null;
  socket.clientVersion = null;
  socket.versionOk = false;
  socket.versionRejected = false;

  // Handle incoming data
  socket.on('data', (chunk) => {
    socket.buffer += chunk.toString('utf8');

    // Split and process lines
    let newlineIndex = socket.buffer.indexOf('\n');
    while (newlineIndex !== -1) {
      const rawLine = socket.buffer.slice(0, newlineIndex).trim();
      socket.buffer = socket.buffer.slice(newlineIndex + 1);
      newlineIndex = socket.buffer.indexOf('\n');

      if (!rawLine) continue;

      // Version Handshake
      if (rawLine.startsWith('<ENL version=')) {
        const inner = rawLine.slice('<ENL version='.length, -1);
        const parts = inner.split(',');
        if (parts.length >= 2) {
          const clientId = parts[0];
          const clientVersion = parts[1];
          const clientGameVersion = parts[2] || null;
          socket.clientId = socket.clientId || clientId;
          socket.clientVersion = clientVersion;
          socket.clientGameVersion = clientGameVersion;

          if (clientVersion !== VERSION) {
            rejectVersion(socket, clientVersion);
            continue;
          }

          socket.versionOk = true;
          send(socket, `<ENL version_ok=${VERSION}>`);
        }
        continue;
      }

      if (!socket.versionOk) {
        rejectVersion(socket, 'missing');
        continue;
      }

      // Heartbeat ping
      if (rawLine.startsWith('<ENL ping=')) {
        const inner = rawLine.slice('<ENL ping='.length, -1);
        const parts = inner.split(',');
        if (parts.length >= 2) {
          send(socket, `<ENL ping=${parts[0]},${parts[1]}>`);
        }
        continue;
      }

      // Player Join
      if (rawLine.startsWith('<ENL join=')) {
        const inner = rawLine.slice('<ENL join='.length, -1);
        const info = parseKeyValuePayload(inner);

        if (clients.has(info.clientId)) {
          const oldClient = clients.get(info.clientId);
          if (oldClient && oldClient.socket && oldClient.socket !== socket) {
            console.log(`DUPLICATE ID: Kicking old socket for ${info.clientId}`);
            kickDuplicateSocket(oldClient.socket);
          }
        }

        socket.clientId = info.clientId;
        const spawn = chooseSpawn();
        const rawRoomId = info.roomId || '1';
        const versionRoomId = `${socket.clientGameVersion}_${rawRoomId}`;
        clients.set(info.clientId, {
          socket,
          name: info.name || info.clientId,
          x: spawn[0],
          y: spawn[1],
          direction: 2,
          graphic: info.graphic || '',
          roomId: versionRoomId,
          ready: false,
          joinedAt: Date.now()
        });

        console.log(`JOIN ${info.clientId} (${info.name}) in room ${versionRoomId} [${info.graphic || ''}] @ ${spawn[0]},${spawn[1]}`);
        send(socket, `<ENL spawn=${spawn[0]},${spawn[1]}>`);
        send(socket, `<ENL roster=${buildRoster(versionRoomId, info.clientId)}>`);
        continue;
      }

      // Roster Synchronization
      if (rawLine.startsWith('<ENL sync=')) {
        const inner = rawLine.slice('<ENL sync='.length, -1);
        const info = parseKeyValuePayload(inner);
        let client = clients.get(info.clientId);
        const rawRoomId = info.roomId || '1';
        const versionRoomId = `${socket.clientGameVersion}_${rawRoomId}`;
        if (client) {
          if (client.socket !== socket) {
            console.log(`DUPLICATE ID: Kicking old socket for ${info.clientId} (sync)`);
            kickDuplicateSocket(client.socket);
            client.socket = socket;
          }
          client.name = info.name || client.name;
          if (info.graphic) client.graphic = info.graphic;
          client.roomId = versionRoomId;
          client.ready = client.ready || false;
        } else {
          const spawn = chooseSpawn();
          clients.set(info.clientId, {
            socket,
            name: info.name || info.clientId,
            x: spawn[0],
            y: spawn[1],
            direction: 2,
            graphic: info.graphic || '',
            roomId: versionRoomId,
            ready: false,
            joinedAt: Date.now()
          });
          socket.clientId = info.clientId;
          send(socket, `<ENL spawn=${spawn[0]},${spawn[1]}>`);
        }
        send(socket, `<ENL roster=${buildRoster(versionRoomId, info.clientId)}>`);
        continue;
      }

      // Spawn ready notification
      if (rawLine.startsWith('<ENL spawn_ready=')) {
        const inner = rawLine.slice('<ENL spawn_ready='.length, -1);
        const info = parseKeyValuePayload(inner);
        const client = clients.get(info.clientId);
        if (client && client.socket === socket) {
          client.name = info.name || client.name;
          if (info.graphic) client.graphic = info.graphic;
          client.ready = true;
          broadcastMove(client.roomId, `<ENL move=${info.clientId},${client.name},${client.x},${client.y},${client.direction},${client.graphic || ''}>`, info.clientId);
        }
        continue;
      }

      // Broadcast animation
      if (rawLine.startsWith('<ENL anim=')) {
        const inner = rawLine.slice('<ENL anim='.length, -1);
        const parts = inner.split(',');
        if (parts.length >= 2) {
          const clientId = parts[0];
          const animId = parts[1];
          const client = clients.get(clientId);
          if (client && client.socket === socket) {
            broadcastMove(client.roomId, `<ENL anim=${clientId},${animId}>`, clientId);
          }
        }
        continue;
      }

      // Movement updates
      if (rawLine.startsWith('<ENL move=')) {
        const prefixLen = '<ENL move='.length;
        const endLen = rawLine.endsWith('>') ? rawLine.length - 1 : rawLine.length;
        const inner = rawLine.slice(prefixLen, endLen);
        const parts = inner.split(',');

        if (parts.length >= 3) {
          const clientId = parts[0];
          let client = clients.get(clientId);
          if (client && client.socket !== socket) continue;

          let displayName, x, y, direction, graphic;

          if (parts.length === 3) {
            x = parseInt(parts[1], 10) || 0;
            y = parseInt(parts[2], 10) || 0;
            displayName = client ? client.name : clientId;
            direction = client ? client.direction || 2 : 2;
            graphic = client ? client.graphic || '' : '';

            if (client) {
              client.x = x;
              client.y = y;
            } else {
              const fallbackRoomId = `${socket.clientGameVersion}_1`;
              client = { socket, name: displayName, x, y, direction, graphic, roomId: fallbackRoomId, ready: false, joinedAt: Date.now() };
              clients.set(clientId, client);
            }
          } else if (parts.length === 5) {
            displayName = parts[1];
            x = parseInt(parts[2], 10) || 0;
            y = parseInt(parts[3], 10) || 0;
            direction = parseInt(parts[4], 10) || 2;
            graphic = client ? client.graphic || '' : '';

            if (!client) {
              const fallbackRoomId = `${socket.clientGameVersion}_1`;
              client = { socket, name: displayName || clientId, x, y, direction, graphic, roomId: fallbackRoomId, ready: false, joinedAt: Date.now() };
              clients.set(clientId, client);
            } else {
              client.name = displayName || client.name;
              client.x = x;
              client.y = y;
              client.direction = direction;
            }
          } else if (parts.length >= 6) {
            displayName = parts[1];
            x = parseInt(parts[2], 10) || 0;
            y = parseInt(parts[3], 10) || 0;
            direction = parseInt(parts[4], 10) || 2;
            graphic = parts.slice(5).join(',');

            if (!client) {
              const fallbackRoomId = `${socket.clientGameVersion}_1`;
              client = { socket, name: displayName || clientId, x, y, direction, graphic, roomId: fallbackRoomId, ready: false, joinedAt: Date.now() };
              clients.set(clientId, client);
            } else {
              client.name = displayName || client.name;
              client.x = x;
              client.y = y;
              client.direction = direction;
              if (graphic) client.graphic = graphic;
            }
          }

          if (client && client.ready) {
            broadcastMove(client.roomId, `<ENL move=${clientId},${client.name},${client.x},${client.y},${client.direction},${client.graphic}>`, clientId);
          }
        }
        continue;
      }

      // Session request response
      if (rawLine.startsWith('<ENL request_response=')) {
        const inner = rawLine.slice('<ENL request_response='.length, -1);
        const parts = inner.split(',');
        if (parts.length >= 4) {
          const response = parts[0];
          const action = parts[1];
          const sourceId = parts[2];
          const targetId = parts[3];

          if (response === 'accept' && (action === 'battle' || action === 'double_battle')) {
            const battleId = [sourceId, targetId].sort().join('-');
            battleSeeds.delete(battleId);
          }

          const responderClient = clients.get(targetId);
          if (responderClient && responderClient.socket !== socket) continue;
          const sourceClient = clients.get(sourceId);

          if (sourceClient && responderClient && sourceClient.roomId !== responderClient.roomId) {
            console.log(`REJECT RESPONSE: Room mismatch between ${sourceId} and ${targetId}`);
            continue;
          }

          const sourceName = parts[4] || (sourceClient ? sourceClient.name : sourceId);
          const targetName = parts[5] || (responderClient ? responderClient.name : targetId);
          console.log(`RESPONSE ${response} ${action} from ${targetId} (${targetName}) -> ${sourceId} (${sourceName})`);

          if (sourceClient && sourceClient.socket && !sourceClient.socket.destroyed) {
            send(sourceClient.socket, `<ENL request_response=${response},${action},${sourceId},${targetId},${sourceName},${targetName}>`);
          } else {
            const responderClient = clients.get(targetId);
            if (responderClient && responderClient.socket && !responderClient.socket.destroyed) {
              send(responderClient.socket, `<ENL request_response=decline,${action},${sourceId},${targetId},${sourceName},${targetName}>`);
            }
          }
        }
        continue;
      }

      // Session invite requests
      if (rawLine.startsWith('<ENL request=')) {
        const inner = rawLine.slice('<ENL request='.length, -1);
        const parts = inner.split(',');
        if (parts.length >= 3) {
          const action = parts[0];
          const sourceId = parts[1];
          const targetId = parts[2];
          const restParams = parts.slice(3).join(',');
          const sourceClient = clients.get(sourceId);
          if (sourceClient && sourceClient.socket !== socket) continue;
          const sourceName = sourceClient ? sourceClient.name : sourceId;
          const targetClient = clients.get(targetId);
          const targetName = targetClient ? targetClient.name : targetId;

          if (sourceClient && targetClient && sourceClient.roomId !== targetClient.roomId) {
            console.log(`REJECT REQUEST: Room mismatch between ${sourceId} and ${targetId}`);
            continue;
          }

          console.log(`REQUEST ${action} from ${sourceId} (${sourceName}) -> ${targetId} (${targetName})`);

          if (targetClient && targetClient.socket && !targetClient.socket.destroyed) {
            send(targetClient.socket, `<ENL request=${action},${sourceId},${targetId}${restParams ? ',' + restParams : ''}>`);
          } else {
            const sourceClient = clients.get(sourceId);
            if (sourceClient && sourceClient.socket && !sourceClient.socket.destroyed) {
              send(sourceClient.socket, `<ENL request_response=decline,${action},${sourceId},${targetId},${sourceName},${targetName}>`);
            }
          }
        }
        continue;
      }

      // Trade message relay
      if (rawLine.startsWith('<ENL trade_msg=')) {
        const prefixLen = '<ENL trade_msg='.length;
        const endLen = rawLine.endsWith('>') ? rawLine.length - 1 : rawLine.length;
        const inner = rawLine.slice(prefixLen, endLen);

        const parts = [];
        let lastIndex = 0;
        for (let i = 0; i < 4; i++) {
          const nextComma = inner.indexOf(',', lastIndex);
          if (nextComma === -1) break;
          parts.push(inner.slice(lastIndex, nextComma));
          lastIndex = nextComma + 1;
        }
        parts.push(inner.slice(lastIndex));

        let sourceId, targetId, sourceName, targetName, payload;
        if (parts.length === 5) {
          [sourceId, targetId, sourceName, targetName, payload] = parts;
        } else if (parts.length === 4) {
          [sourceId, targetId, sourceName, payload] = parts;
          targetName = clients.get(targetId)?.name || targetId;
        } else if (parts.length === 3) {
          [sourceId, targetId, payload] = parts;
          sourceName = clients.get(sourceId)?.name || sourceId;
          targetName = clients.get(targetId)?.name || targetId;
        } else {
          continue;
        }

        const sourceClient = clients.get(sourceId);
        if (sourceClient && sourceClient.socket !== socket) continue;
        const targetClient = clients.get(targetId);

        if (sourceClient && targetClient && sourceClient.roomId === targetClient.roomId) {
          console.log(`TRADE ${sourceId} (${sourceName}) -> ${targetId} (${targetName}): ${payload.substring(0, 40)}...`);
          if (targetClient.socket && !targetClient.socket.destroyed) {
            send(targetClient.socket, `<ENL trade_msg=${sourceId},${targetId},${sourceName},${targetName},${payload}>`);
          }
        }
        continue;
      }

      // Battle message relay
      if (rawLine.startsWith('<ENL battle_msg=')) {
        const inner = rawLine.slice('<ENL battle_msg='.length, -1);
        const firstComma = inner.indexOf(',');
        const secondComma = inner.indexOf(',', firstComma + 1);
        if (firstComma !== -1 && secondComma !== -1) {
          const sourceId = inner.slice(0, firstComma);
          const targetId = inner.slice(firstComma + 1, secondComma);
          const payload = inner.slice(secondComma + 1);

          const sourceClient = clients.get(sourceId);
          if (sourceClient && sourceClient.socket !== socket) continue;
          const targetClient = clients.get(targetId);

          if (sourceClient && targetClient && sourceClient.roomId !== targetClient.roomId) continue;

          if (payload.startsWith('<BAT seed turn=')) {
            const turn = payload.slice('<BAT seed turn='.length, -1);
            if (turn) {
              const battleId = [sourceId, targetId].sort().join('-');

              if (!battleSeeds.has(battleId)) {
                battleSeeds.set(battleId, new Map());
              }

              const turnMap = battleSeeds.get(battleId);
              if (!turnMap.has(turn)) {
                turnMap.set(turn, Math.floor(Math.random() * 1000000));
              }
              send(socket, `<BAT seed=${turnMap.get(turn)}>`);
            }
            continue;
          }

          if (targetClient && targetClient.socket && !targetClient.socket.destroyed) {
            send(targetClient.socket, `<ENL battle_msg=${sourceId},${targetId},${payload}>`);
          }
        }
        continue;
      }

      // Exchanged battle party sync
      if (rawLine.startsWith('<ENL battle_party=')) {
        const inner = rawLine.slice('<ENL battle_party='.length, -1);
        const firstComma = inner.indexOf(',');
        const secondComma = inner.indexOf(',', firstComma + 1);
        if (firstComma !== -1 && secondComma !== -1) {
          const sourceId = inner.slice(0, firstComma);
          const targetId = inner.slice(firstComma + 1, secondComma);
          const payload = inner.slice(secondComma + 1);

          const sourceClient = clients.get(sourceId);
          if (sourceClient && sourceClient.socket !== socket) continue;
          const targetClient = clients.get(targetId);

          if (sourceClient && targetClient && sourceClient.roomId !== targetClient.roomId) continue;

          if (targetClient && targetClient.socket && !targetClient.socket.destroyed) {
            send(targetClient.socket, `<ENL battle_party=${sourceId},${targetId},${payload}>`);
          }
        }
        continue;
      }

      // Co-Op session messages relay
      if (rawLine.startsWith('<ENL coop_')) {
        const client = clients.get(socket.clientId);
        if (client && client.roomId) {
          broadcast(client.roomId, rawLine, socket);
        }
        continue;
      }

      // Graceful departure
      if (rawLine.startsWith('<ENL left=')) {
        const inner = rawLine.slice('<ENL left='.length, -1);
        const info = parseKeyValuePayload(inner);
        const client = clients.get(info.clientId);
        if (client && client.socket !== socket) continue;
        const name = info.name || (client ? client.name : info.clientId);
        const roomId = client ? client.roomId : '1';
        cleanupBattleSeeds(info.clientId);
        clients.delete(info.clientId);
        console.log(`LEFT ${info.clientId} (${name}) in room ${roomId}`);
        broadcast(roomId, `<ENL left=${info.clientId},${name}>`, socket);
        continue;
      }

    }
  });

  // Handle socket close
  socket.on('close', () => {
    if (socket.clientId) {
      cleanupBattleSeeds(socket.clientId);
      if (clients.has(socket.clientId)) {
        const client = clients.get(socket.clientId);
        if (client.socket === socket) {
          const roomId = client.roomId || '1';
          clients.delete(socket.clientId);
          console.log(`LEFT ${socket.clientId} (${client.name}) in room ${roomId}`);
          broadcast(roomId, `<ENL left=${socket.clientId},${client.name}>`);
        }
      }
    }
  });

  socket.on('error', (err) => {
    console.error(`Socket error for client ${socket.clientId || 'unknown'}:`, err.message);
  });
});

server.listen(TCP_PORT, HOST, () => {
  console.log(`Entra Link TCP server listening on ${HOST}:${TCP_PORT}`);
});
