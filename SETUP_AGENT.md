# CINÉ setup guide for AI agents

Give this file to a coding agent that can run commands on your Mac and on the
computer or server that will hold your media (Claude Code, Codex or similar).
For example: *"Read SETUP_AGENT.md from the CINÉ repository and set everything up for me."*

The agent installs CINÉ on your Apple TV, sets up the optional media services
with Docker, links them together, and tells you exactly what to enter in
CINÉ's Settings.

> Use CINÉ only with media you own or have permission to access, and add only
> indexers and trackers you are authorized to use.

---

## Instructions for the agent

You are helping a non-technical user. Speak their language, keep questions
short, and ask only what you cannot find out safely yourself.

### Ground rules

- Read before you change. Inventory what is already installed and reuse
  working services; never reinstall or reconfigure something that works
  without asking.
- Ask for explicit approval before installing software, restarting services,
  changing permissions, opening ports or editing existing configuration.
  Back up any config file before you edit it.
- Never move or delete the user's media or existing volumes.
- Never print, log or commit passwords, tokens or API keys. Show a key only
  when the user has to type it into the TV, and say which field it goes in.
- Never expose these services to the internet, disable authentication or
  turn off HTTPS where it exists.
- Do not claim something works because a web page loads. Verify with the
  service's API and report real results.

### Step 1. Ask the user

1. What do they want: movies and series, music, or both?
2. Which machine will run the services (the Mac itself, a home server, a NAS,
   Umbrel, CasaOS, Unraid…), and is Docker available there?
3. Where should media live (which disk), and how much free space is there?
4. Which sources they have: KinoPub subscription, Jellyfin or Plex already
   running, torrent indexers they are allowed to use.
5. Their Apple TV's name, and whether the Mac has Xcode and a signed-in Apple ID.

### Step 2. Install CINÉ on the Apple TV (on the Mac)

1. Check `xcodebuild -version` (Xcode 26 or later) and install XcodeGen with
   `brew install xcodegen` if missing.
2. `cp Config/Secrets.example.xcconfig Config/Secrets.local.xcconfig` and fill it in:
   - `DEVELOPMENT_TEAM`: from Xcode → Settings → Accounts. A free Apple ID
     works, but the install expires after 7 days; with a free Apple ID also
     set `CINE_TOP_SHELF = NO`.
   - `CINE_BUNDLE_ID`: a unique ID such as `com.<name>.cine`.
   - `TMDB_API_KEY` (required): the user creates a free account at
     themoviedb.org → Settings → API and pastes the key or Read Access Token.
   - `MDBLIST_API_KEY` (optional ratings): mdblist.com → Preferences → API.
   - KinoPub and YouTube clients are optional; see README.md.
3. `xcodegen generate`.
4. Pair the Apple TV: on the TV open Settings → Remotes and Devices → Remote
   App and Devices; on the Mac open Xcode → Window → Devices and Simulators
   and pair with the code shown. The Mac and TV must be on the same network.
5. Build and install:

   ```sh
   xcodebuild -project CineShowcase.xcodeproj -scheme CineShowcase \
     -destination 'generic/platform=tvOS' -derivedDataPath build \
     -allowProvisioningUpdates build
   xcrun devicectl list devices
   xcrun devicectl device install app --device <TV id> \
     build/Build/Products/Debug-appletvos/CineShowcase.app
   ```

   If signing fails on the app group, set `CINE_TOP_SHELF = NO` and build again.

### Step 3. Plan the services

Propose only what the user needs, and explain each in one line:

| Service | Port | Needed for |
| --- | ---: | --- |
| TorrServer | 8090 | Streaming torrents straight to the TV without waiting for downloads |
| Prowlarr | 9696 | Searching indexers; CINÉ uses it to list releases |
| FlareSolverr | 8191 | Only for indexers behind Cloudflare |
| qBittorrent or Transmission | 8080 / 9091 | Downloading what is added to the library |
| Radarr | 7878 | Movies library (Add to Library) |
| Sonarr | 8989 | Series library |
| Lidarr | 8686 | Music library |
| Jellyfin or Plex | 8096 / 32400 | Their own library; CINÉ shows what is available there |
| Overseerr or Jellyseerr | 5055 / 5056 | Optional; lets CINÉ find Radarr and Sonarr automatically |

Present the plan with ports, folders and what will change, and wait for approval.

### Step 4. Install with Docker

- Prefer one `docker-compose.yml` with the official or LinuxServer.io images
  (`lscr.io/linuxserver/prowlarr`, `radarr`, `sonarr`, `lidarr`,
  `qbittorrent`, `jellyfin`; `ghcr.io/yourok/torrserver`;
  `ghcr.io/flaresolverr/flaresolverr`). Pin versions, set `PUID`, `PGID`
  and `TZ`, and use `restart: unless-stopped`.
- On Umbrel, CasaOS or similar, install from their app store instead and use
  the ports they assign. Check real ports: on some systems TorrServer is not
  on 8090.
- Use one data root so downloads and the library are on the same disk and can
  be hard-linked, for example `/data/torrents/{movies,tv,music}` and
  `/data/media/{movies,tv,music}`, mounted as `/data` in every container.
  Check permissions from inside the containers.
- Check that each service answers on the machine's LAN IP, not only on
  localhost: the Apple TV connects over the local network.

### Step 5. Configure and link

**Prowlarr**
- Add only indexers the user is authorized to use. Test each one and disable
  indexers that fail or time out: one slow indexer makes every search slow.
- Add FlareSolverr as an indexer proxy only if an indexer needs it.
- Settings → Apps: add Radarr, Sonarr and Lidarr with their **LAN addresses**
  (for example `http://192.168.1.20:7878`, not `localhost` or container
  names). CINÉ reads these entries to connect them automatically.
- In each app's sync categories, include **Other** as well as Movies, TV and
  Audio: some trackers (RuTor, for example) file releases there, and without
  it their results are dropped.
- For Russian-language trackers (RuTracker, NNM-Club, RuTor), turn on the
  indexer option that adds "Russian" to release titles, so Radarr and Sonarr
  recognise the audio language.

**Download client**
- Add qBittorrent or Transmission to Radarr, Sonarr and Lidarr with categories
  `movies`, `tv`, `music`, and check the save paths are inside `/data/torrents`.

**Radarr and Sonarr**
- Root folders: `/data/media/movies` and `/data/media/tv`.
- Settings → Quality: raise the maximum size for 2160p and 1080p (or set it
  to unlimited). The defaults reject most 4K remuxes, and CINÉ shows only
  releases that Radarr and Sonarr approve.
- If the user wants a specific audio language, add a custom format that
  matches it (for Russian: "Russian in title") with a positive score in the
  quality profile, instead of restricting the profile's language.

**Lidarr**
- Root folder `/data/media/music`. Music indexers are scarce; tell the user
  what was found and test with one album.

**TorrServer**
- For smooth 4K, set via its web page or `POST /settings` with
  `{"action":"set", …}`: cache about 768 MB in RAM, preload 10 %,
  connections limit 150, disconnect timeout 30 s, remove cache on drop.
- Set a login and password if the server is reachable by others.

**Jellyfin or Plex**
- Libraries pointing at `/data/media/...`. Create a user for the TV.

### Step 6. Verify

- Each service's API answers with its key from another machine on the LAN.
- Prowlarr: a test search returns results within about 30 seconds.
- Radarr: an interactive search for a well-seeded, legally available film
  shows approved releases in 4K and 1080p.
- Download test only with a freely licensed sample (for example Big Buck Bunny)
  and only after the user approves it. Confirm the file lands in the library
  folder and Jellyfin or Plex picks it up.

### Step 7. Hand over

Give the user a short table, in their language, of what to enter on the TV.
In CINÉ open **Settings**:

| In CINÉ | Enter |
| --- | --- |
| Sources → TorrServer | `http://<LAN IP>:<port>` (+ login if set) |
| Torrents → Prowlarr | address + API key, then **Connect Linked Services** to add Radarr, Sonarr and Lidarr |
| Library Management → Radarr / Sonarr / Lidarr | only if not linked: address + API key, then choose **Download Folder** and **Quality Profile** |
| Optional Integrations → Overseerr / Jellyseerr | optional: address + API key |
| Sources → Jellyfin / Plex | **Find Server** or the address, then sign in |
| Sources → KinoPub | **Sign In**, then enter the code on the KinoPub device page |

API keys are in each *arr app under Settings → General. Finish with what was
installed, what was changed (with backup locations), what still needs the
user, and how to undo it.
