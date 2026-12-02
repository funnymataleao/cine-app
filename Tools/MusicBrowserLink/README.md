# CINÉ Music Link

Local browser-assisted import for CINÉ on tvOS. This is separate from the
legacy YouTube Data API/OAuth integration.

## First connection

1. In Chrome, visit chrome://extensions and enable Developer mode.
2. Select Load unpacked and select this MusicBrowserLink directory.
3. Sign in at https://music.youtube.com using Google's normal website.
4. On CINÉ, open Settings → YouTube Music → Connect via browser.
5. On the Mac, open the CINÉ Music Link extension from the Extensions menu.
   Paste the one-time address shown on the TV (or open that address in Chrome,
   then select the extension). Choose Sync and approve the connection to the
   local TV. Do not send the one-time address to anyone else.

Both devices need to be on the same local network. The pairing address
expires in 15 minutes. Keep the TV pairing screen open until transfer ends.
To refresh, choose Update music from browser in CINÉ and repeat the pairing.
No existing Google sign-in needs to be removed.

## Scope and limitations

The extension reads displayed music-page renderer data on music.youtube.com.
It does not read browser cookies, passwords, OAuth tokens or browser history.
The data transfer contains music metadata only, encrypted with AES-GCM using
a one-use 128-bit random key and a fixed protocol label for authentication.
No third-party relay or remote upload is involved. The TV rejects empty or
anonymous-only imports and validates item IDs and artwork domains. It stores
a profile-specific snapshot in the app cache.

The extension imports the accessible Home, likes, albums, playlists and
listening history, with bounded scrolling and up to 30 playlist tracklists
within the time/size limits. Not all pages or tracks are guaranteed to load.
This is a user-triggered snapshot import, not a live authenticated account
client: cloud likes, writes and automatic cross-device synchronization are
not implemented. Unavailable private playlists may require another import.

The Chrome extension is unpacked development software; it is not published
in the Chrome Web Store. Signed-in real-account operation needs verification
with the user's explicit browser consent. The fixture parser and encrypted
transport have passed tests, but a fresh anonymous browser smoke test did
not produce music renderer data.
