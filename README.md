# CINÉ: Media Center for Apple TV

[Русский](README.ru.md)

**Movies, series and free, ad-free YouTube Music. One app for Apple TV, in Liquid Glass.**

CINÉ brings everything into one calm screen: a catalog of every movie and series with trailers and ratings, playback from your own sources, your Radarr, Sonarr and Lidarr library, and a full music service: the whole YouTube Music catalog, free, with no ads and no Premium subscription. Native SwiftUI with Liquid Glass, smooth on Apple TV hardware, in 10 languages.

Free and open source (GPL-3.0). Fork it, change it, ship it. Setting up your own server is easy too: an AI agent can do it for you with the included [setup guide](#set-it-all-up-with-an-ai-agent).

![Home](media/screenshots/01-home-hero.jpg)

## Features

**Home**

- A full-screen hero with trailers that start on their own, logos, ratings and a description, swiped left and right with the remote.
- Many shelves: Trending, Top 10 with trailers inside the cards, Netflix, HBO, Disney+, Apple TV+, Prime Video, new premieres and more. Pick and reorder them in Settings.
- Top Shelf on the Apple TV home screen.
- Titles you can't watch with your sources can be hidden automatically.

**Movies and series**

- Title pages with trailer, cast, seasons and episodes, and IMDb, Rotten Tomatoes and Metacritic ratings.
- Watch through KinoPub (with your own subscription) or torrents streamed by your TorrServer, found by Prowlarr.
- Release lists filtered by quality (4K, 1080p, 720p) and audio language, sorted by seeders. A player that handles MKV and almost any other format.
- **Add to Library** sends a movie, series or album to Radarr, Sonarr or Lidarr right from the TV. Overseerr and Jellyseerr link them automatically.

**Music: free, no ads, no Premium**

- **The whole YouTube Music catalog with no ads and no YouTube Premium**, playing in the background like a paid subscription: home feed, charts, moods and genres, new releases, albums, artists and playlists.
- A mini player in the sidebar and a Now Playing screen with synced lyrics and music videos.
- Your own music from Jellyfin and Plex in the same library.
- Optional YouTube sign-in for your likes, playlists and artists. Import Spotify playlists, CSV files or your Apple Music library.

**Profiles for the whole family**

- One Apple TV for the whole family: each person gets a profile with an avatar and their own interface language, so one can use CINÉ in English while another uses it in Russian or French.
- Each profile keeps its own order of sources, its own music (likes, history, imported playlists) and its own YouTube account.
- 10 languages: English, Français, Русский, Español, Deutsch, Italiano, Português, Українська, Polski, Türkçe.

**Search and look**

- One search across movies, series and music.
- Light and dark theme that follows tvOS.

**Remote**

- Built for the Siri Remote: Back scrolls to the top first, then steps one level out.

## Screenshots

### Home

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/01-home-hero.jpg" alt="Home"></td>
    <td width="50%"><img src="media/screenshots/02-home-top10.jpg" alt="Top 10 with trailers"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/03-home-shelf2.jpg" alt="Shelves"></td>
    <td width="50%"><img src="media/screenshots/04-home-shelves.jpg" alt="Streaming shelves"></td>
  </tr>
</table>

### Movies and series

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/08-movie-page.jpg" alt="Movie page"></td>
    <td width="50%"><img src="media/screenshots/09-movie-page-lower.jpg" alt="Cast and more"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/13-series-page.jpg" alt="Series page"></td>
    <td width="50%"><img src="media/screenshots/14-series-episodes.jpg" alt="Seasons and episodes"></td>
  </tr>
</table>

### Music

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/20-music-home.jpg" alt="Music home"></td>
    <td width="50%"><img src="media/screenshots/21-music-home-2.jpg" alt="Mixed for you"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/22-music-home-3.jpg" alt="Moods and genres"></td>
    <td width="50%"><img src="media/screenshots/50-rail.jpg" alt="Sidebar with mini player"></td>
  </tr>
</table>

### Search

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/30-search.jpg" alt="Search"></td>
    <td width="50%"><img src="media/screenshots/34-search-movies.jpg" alt="Search results"></td>
  </tr>
</table>

### Settings

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/40-settings.jpg" alt="Settings"></td>
    <td width="50%"><img src="media/screenshots/41-settings-2.jpg" alt="Sources"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/42-settings-3.jpg" alt="Home shelves"></td>
    <td width="50%"><img src="media/screenshots/06-movie-card.jpg" alt="Card preview"></td>
  </tr>
</table>

## Support CINÉ

CINÉ is built and maintained by one person in their free time. It's free and will stay free. Donations decide how much time goes into it: they keep updates coming, pay for test hardware and move the roadmap forward (Jellyfin and Plex playback, more sources, more languages). If CINÉ makes your TV better, a coffee helps keep it alive.

Made by [Denis Efremov](https://denisefremov.com), an interface designer with 16+ years of experience and the maker of [Luma](https://github.com/funnymataleao/luma-webos-launcher) and Rift, free open-source launchers.

- ☕ **Ko-fi:** [ko-fi.com/dennis_oizo](https://ko-fi.com/dennis_oizo)
- 🍵 **Buy Me a Coffee:** [buymeacoffee.com/denisefremov](https://buymeacoffee.com/denisefremov)
- 💖 **GitHub Sponsors:** [github.com/sponsors/funnymataleao](https://github.com/sponsors/funnymataleao)
- 🪙 **USDT (TRC20):** `TKPVRy9oYjLsbQMtbDzvkXDu73mg7tLN5u`

## Install

Apple TV apps can't be installed from a file, so CINÉ is installed from Xcode on a Mac:

- **Free Apple ID:** works. The app has to be reinstalled from Xcode every 7 days, and the Top Shelf shows the CINÉ banner instead of posters.
- **Apple Developer Program ($99/year):** the install lasts a year, and the Top Shelf shows posters.

Step-by-step build instructions and where to get the API keys are below.

### Set it all up with an AI agent

Torrents, Prowlarr, Radarr, Sonarr and the rest take time to set up by hand. CINÉ ships with [SETUP_AGENT.md](SETUP_AGENT.md), a ready-made guide for AI coding agents such as Claude Code or Codex. Give it to your agent with *"Read SETUP_AGENT.md and set everything up for me"*: it builds and installs CINÉ on your Apple TV, installs the services you want with Docker on your computer or server, links them together, checks that everything works and tells you exactly what to enter in CINÉ's Settings. It asks before every change.

## Build from source

### Requirements

- A Mac with Xcode 26 or later and an Apple TV on tvOS 26 or later.
- An Apple ID. A free one works: set `CINE_TOP_SHELF = NO` and reinstall from Xcode every 7 days.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- A free TMDB account (required for the catalog).

### Build

1. Clone the repository.
2. Copy the configuration template and fill it in:

   ```sh
   cp Config/Secrets.example.xcconfig Config/Secrets.local.xcconfig
   ```

   `Secrets.local.xcconfig` is git-ignored. Never commit it.

   | Setting | Required | Where to get it |
   | --- | --- | --- |
   | `DEVELOPMENT_TEAM` | yes | Xcode → Settings → Accounts, or developer.apple.com → Membership |
   | `CINE_BUNDLE_ID` | yes | Any bundle ID you own, e.g. `com.yourname.cine` |
   | `CINE_TOP_SHELF` | no | `NO` for a free Apple ID: builds without an App Group, the Top Shelf shows the CINÉ banner |
   | `TMDB_API_KEY` | yes | themoviedb.org → Settings → API |
   | `MDBLIST_API_KEY` | no | mdblist.com → Preferences → API (IMDb, Rotten Tomatoes, Metacritic ratings) |
   | `KINOPUB_CLIENT_ID` / `_SECRET` | no | See [KinoPub](#kinopub) |
   | `YTM_OAUTH_CLIENT_ID` / `_SECRET` | no | See [YouTube sign-in](#youtube-sign-in) |

   Features whose keys are empty are hidden; the rest of the app works.

3. Generate the Xcode project and run it on your Apple TV:

   ```sh
   xcodegen generate
   open CineShowcase.xcodeproj
   ```

The torrent video player (KSPlayer) has no tvOS Simulator slice, so build for a real Apple TV.

### Connecting your services

Everything is set up on the TV, in **Settings**. **Find Server** discovers services on your network, and credentials are stored in the Apple TV Keychain.

| Service | Typical port | Used for |
| --- | ---: | --- |
| TorrServer | 8090 | Streaming torrents you are authorized to download |
| Prowlarr | 9696 | Release search |
| Radarr / Sonarr / Lidarr | 7878 / 8989 / 8686 | Adding movies, series and music to your library |
| Overseerr / Jellyseerr | 5055 / 5056 | Requests; can auto-link Radarr and Sonarr |
| Jellyfin / Plex | 8096 / 32400 | Your music; video playback is in progress |

Never expose these services or their API keys to the internet.

#### KinoPub

KinoPub is a paid third-party service; you need your own subscription. Settings → KinoPub shows a code to enter on the KinoPub device page. The sign-in needs a KinoPub API client ID and secret in `Secrets.local.xcconfig`; they are not included in this repository.

#### YouTube sign-in

Music works signed out. To see your own likes, playlists and artists, create your own Google OAuth client (this project does not ship one):

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable **YouTube Data API v3**.
2. OAuth consent screen: **External**, add your Google account as a **test user** and the scope `https://www.googleapis.com/auth/youtube`.
3. Credentials → OAuth client ID → **TVs and Limited Input devices**.
4. Put the ID and secret into `YTM_OAUTH_CLIENT_ID` and `YTM_OAUTH_CLIENT_SECRET`, rebuild, and sign in from Settings → YouTube Music at google.com/device.

While the consent screen is in *Testing*, Google ends the sign-in after 7 days; switch your personal client to *In production* to avoid that. Never publish your client secret.

## Privacy

- No telemetry, no accounts, no ads.
- Passwords, tokens and API keys stay in the Apple TV Keychain, on this device only.
- No servers or keys are built in: you use your own TMDB key and your own services.

## Credits

Playback engine by [KSPlayer](https://github.com/kingslay/KSPlayer). Catalog by [TMDB](https://www.themoviedb.org), ratings by [MDBList](https://mdblist.com), lyrics by [LRCLIB](https://lrclib.net). Avatars by [DiceBear](https://www.dicebear.com).

This product uses the TMDB API but is not endorsed or certified by TMDB. CINÉ is not affiliated with Apple, YouTube, Google, KinoPub, Jellyfin or Plex. Use it only with media you own or have permission to access.

## How this was made

Most of the code was written with AI coding assistants (Claude Code and OpenAI Codex), directed and tested on a real Apple TV 4K by the maintainer. Every change was checked on the TV before release.

## License

[GPL-3.0](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
