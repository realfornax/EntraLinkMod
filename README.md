# EntraLinkMod

Entra Link adds an online multiplayer hub to Pokémon Rejuvenation, with player movement, trades, and battles. You can run the dedicated server on a computer or VPS, or host a LAN game directly from Rejuvenation.

## Install the mod

Use a Rejuvenation installation that supports the mod's v14 pause-menu integration. With the game closed, copy the **contents** of `patch/` into the game folder alongside the game executable. Merge the `Data/`, `Graphics/`, `Init/`, and `Mods/` folders into their counterparts, preserving the paths. Back up any files you replace. If you're updating an existing installation, reapply your server settings after copying the new files.

## Run a dedicated server

Use the `server.js` and `patch/` files from the same revision. The dedicated server listens on **TCP port 5000** by default.

### With Node.js

Install Node.js and run this from the repository folder. The server uses built-in Node.js modules and requires no npm install.

```sh
node server.js
```

When you see `Entra Link TCP server listening on 0.0.0.0:5000`, leave the process running while people play. Press Ctrl+C to stop it.

### With Docker

Run these commands from the repository folder.

```sh
docker build -t entralink-server .
docker run -d --name entralink-server --restart unless-stopped -p 5000:5000/tcp entralink-server
docker logs -f entralink-server
```

To stop the container, run `docker stop entralink-server`. To start it again, run `docker start entralink-server`.

### Give players an address they can reach

| Where players connect from | Address to use |
| --- | --- |
| The same computer as the server | `127.0.0.1` |
| Another computer on the same network | The server computer's LAN IP, for example `192.168.1.50` |
| Outside your network | The server's public IPv4 address or a hostname that resolves to it |

Allow inbound TCP 5000 through the host firewall for the players you want to reach. On a VPS, check the provider's firewall or security group too. For internet hosting behind a home router, forward TCP 5000 to the host's LAN IP. If your ISP uses carrier-grade NAT, a VPS or a shared VPN can provide a reachable address. Players on the home network can use the LAN IP if the router can't loop connections back through its public address.

The server uses plain TCP. The **Private Room** code selects a room and provides no access control. For a friends-only server, restrict access using a firewall or a private network.

## Point the mod at your server

1. Close the game and open `Mods/EntraLinkMultiplayer.rb` in the game folder. To prepare a patch for other players, edit `patch/Mods/EntraLinkMultiplayer.rb` before sharing it.
2. Near the top, find `module NetworkConfig` and replace the two server settings with your own host and port. Keep the hostname or IP in quotes and the port as a number.

   ```ruby
   SERVER_HOST = "play.example.net"
   SERVER_PORT = 5000
   ```

3. Save the file and start the game again. Each player who uses **Online** needs a copy of the mod configured with an address they can reach. Enter only the hostname or IPv4 address in `SERVER_HOST`.
4. With at least one Pokémon in your party, open the pause menu and choose **Entra Link → Online**. Everyone should choose **Public Room** or enter the same **Private Room** code. Room codes are up to 12 letters or digits and are case-insensitive.

To try the dedicated server without editing the mod first, select **Entra Link → Join LAN Game → Direct IP Entry** and enter its address and port, such as `192.168.1.50:5000`. Direct entry joins the public room.

## Customize the server

| What to change | Where to edit |
| --- | --- |
| Default address for **Online** | Set `SERVER_HOST` and `SERVER_PORT` in `patch/Mods/EntraLinkMultiplayer.rb`, then install the edited file on each player's copy of the game. |
| Dedicated server port | Set `TCP_PORT` near the top of `server.js`, restart the server, and update your firewall, router forwarding, and clients to match. With Docker, you can leave the internal port at 5000 and publish another host port with `-p 5500:5000/tcp`. Players then use port 5500. |
| Spawn tile | Set `SPAWN_X` and `SPAWN_Y` in `server.js` to a walkable tile on Entra Link's map (`patch/Data/Map1000.rxdata`). The built-in LAN server has its own spawn settings in `patch/Mods/EntraLinkServer.rb`, and the client fallback is in `patch/Mods/EntraLinkMenu.rb`. |

Restart Node.js after changing `server.js`. If you use Docker, rebuild the image and recreate the container from that image so it picks up the edited file. Keep `VERSION` in `server.js` aligned with `ENTRA_LINK_VERSION` in the Ruby mod. This revision uses `0.8.2` for both.

## Host a LAN game from Rejuvenation

On the host's computer, choose **Entra Link → Host LAN Game**. Keep the host in Entra Link while everyone plays. On other computers on the same network, choose **Entra Link → Join LAN Game → Auto-Search Network**, or use **Direct IP Entry** with the address shown by the host. The host uses TCP 5000 for gameplay and UDP 5002 for discovery. If auto-search fails, try direct entry and check the host firewall.

## Troubleshooting

- **Connection fails.** Check the server log for the listening message. Try from the same computer with `127.0.0.1:5000`, then from another player's network using the address they were given. Check the firewall, port forwarding, and Docker port mapping if the local connection succeeds.
- **Address already in use.** Check whether another server or the in-game LAN host is already using TCP 5000 on that computer.
- **Version mismatch.** Install the client patch that came with the server revision. Changing just the version number leaves any protocol differences in place.
- **Players connect but can't see each other.** Check that everyone joined the same server and room using the same Rejuvenation game version. The dedicated server groups players by game version as well as room.
