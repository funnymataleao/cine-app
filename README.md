# CINÉ

A free, open-source tvOS media client for your own and authorized media:
a TMDB-powered catalog in the style of the Apple TV app, streaming through your
TorrServer, library management through Radarr, Sonarr and Lidarr, optional
KinoPub, and a Music section with optional YouTube sign-in. Jellyfin and Plex
can be connected already; playback from them is in progress.

CINÉ ships with **no servers, accounts or keys**. Every user builds it with
their own Apple developer account and their own API keys, and connects their
own services from Settings on the TV.

> Use CINÉ only with media you own or have permission to access. The authors
> do not provide, host or link to any content.

## Requirements

- A Mac with Xcode 26 or later and an Apple TV on tvOS 26 or later.
- An Apple Developer account. A free Apple ID can sideload to an Apple TV, but
  the build expires after 7 days and some capabilities (App Groups for the Top
  Shelf extension, Apple Music import) may need a paid membership.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- A free TMDB account (required for the catalog).

## Build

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
   | `TMDB_API_KEY` | yes | themoviedb.org → Settings → API (API key or Read Access Token) |
   | `MDBLIST_API_KEY` | no | mdblist.com → Preferences → API (IMDb, Rotten Tomatoes, Metacritic ratings) |
   | `KINOPUB_CLIENT_ID` / `_SECRET` | no | See [KinoPub](#kinopub) |
   | `YTM_OAUTH_CLIENT_ID` / `_SECRET` | no | See [YouTube sign-in](#youtube-sign-in) |

   Features whose keys are empty are hidden; the rest of the app works.

3. Generate the Xcode project and build:

   ```sh
   xcodegen generate
   open CineShowcase.xcodeproj
   ```

   Select your Apple TV as the destination and run. With automatic signing,
   Xcode registers the bundle ID, the Top Shelf extension and the app group
   (`group.<your bundle ID>`) for your team.

The video player for torrents (KSPlayer) has no tvOS Simulator slice, so build
for a real Apple TV.

## Connecting your services

Everything below is done on the TV, in **Settings**. Addresses are editable,
**Find Server** discovers services that advertise over Bonjour, and credentials
are stored in the Keychain of the Apple TV. Allow local network access when
tvOS asks.

| Service | Typical port | Authentication | Used for |
| --- | ---: | --- | --- |
| Jellyfin | 8096 | Account | Shows what is in your library (playback in progress) |
| Plex | 32400 | Token | Shows what is in your library (playback in progress) |
| TorrServer | 8090 | Optional HTTP Basic | Streaming torrents you are authorized to download |
| Prowlarr | 9696 | API key | Release search |
| Radarr | 7878 | API key | Adding movies to your library |
| Sonarr | 8989 | API key | Adding series to your library |
| Lidarr | 8686 | API key | Adding music to your library |
| Overseerr / Jellyseerr | 5055 / 5056 | API key | Requests; can auto-link Radarr and Sonarr |

API keys of the *arr apps are in each app under Settings → General. Use HTTPS
when available and never expose these services or their keys to the internet.
[SETUP_AGENT.md](SETUP_AGENT.md) has a prompt for a coding agent that can help
you set up your own server.

### KinoPub

KinoPub is a paid third-party service; you need your own subscription. Sign-in
uses a device code: Settings → KinoPub shows a code to enter on the KinoPub
device page. The app picks a working API mirror automatically.

The sign-in needs a KinoPub API client ID and secret in
`Secrets.local.xcconfig`. They are not included in this repository; use
credentials you are allowed to use (for example, ask KinoPub support).

### YouTube sign-in

Music works signed out. To show your own likes, playlists and artists, create
your own Google OAuth client — this project does not ship one:

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project.
2. APIs & Services → Library → enable **YouTube Data API v3**.
3. OAuth consent screen: user type **External**, add your Google account as a
   **test user**, and add the scope `https://www.googleapis.com/auth/youtube`.
4. Credentials → Create credentials → OAuth client ID → application type
   **TVs and Limited Input devices**.
5. Put the client ID and secret into `YTM_OAUTH_CLIENT_ID` and
   `YTM_OAUTH_CLIENT_SECRET`, rebuild, then sign in from Settings → YouTube Music
   by entering the code at google.com/device.

While the consent screen is in *Testing*, Google expires the sign-in after
7 days. For a personal client you can switch it to *In production*: Google
then shows an "unverified app" warning that you can accept for your own
account. Do not publish your client secret.

Without OAuth, you can import your YouTube Music library with the browser
extension in [Tools/MusicBrowserLink](Tools/MusicBrowserLink/README.md), or
import Spotify playlists, CSV files or your Apple Music library from Settings.

## Contributing

Issues and pull requests are welcome. Before committing, make sure
`Config/Secrets.local.xcconfig` is not staged and no keys, tokens, server
addresses or personal data are in the diff.

## License

GPL-3.0 — see [LICENSE](LICENSE). CINÉ links KSPlayer, which is GPL-3.0
licensed. Third-party components and data sources are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This product uses the TMDB API but is not endorsed or certified by TMDB.
