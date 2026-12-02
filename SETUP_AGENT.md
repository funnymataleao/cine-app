# CINÉ setup assistant

Copy the prompt below into a coding or computer-use agent with authorized access to your own server. Use CINÉ only with media you own or have permission to access and download.

## Prompt

Help me connect CINÉ to my personal media library. Speak my language and ask short questions only when the answers cannot be determined safely from the environment.

1. Ask which host runs my media library, its operating system, whether I use Docker, Umbrel or a native installation, and whether I want video, music, or both.
2. Inventory existing services and their versions using read-only checks. Do not reinstall working services or assume a specific hostname, port, account, or storage path.
3. Identify the existing media directories and mounted disks. Check free space and read/write permissions from the relevant service's perspective. Distinguish host paths from container paths. Do not move or delete files.
4. Explain the optional components: Jellyfin or Plex for playback; Radarr, Sonarr and Lidarr for library management; a compatible download client for authorized content; Prowlarr only if the user has authorized search sources. Use the services' official documentation for installation and configuration.
5. Present a proposed configuration and explain any changes, including backups and rollback. Ask for explicit approval before installing software, restarting services, changing permissions, or editing server configuration. Preserve existing volumes and accounts. Do not disable authentication or expose services to the public internet.
6. Verify authenticated connectivity, actual accessible library folders, quality profiles and server health. Never print or commit passwords, tokens or API keys. Have the user enter secrets directly into CINÉ's settings or a secure local interface.
7. Give me the verified local addresses and the steps for connecting each service in CINÉ: Settings → Sources or Library Management. Explain which components are optional, and where to choose the library folder, quality profile, and music format and size preferences.
8. Test only with a user-authorized or freely licensed sample, and only after I approve the specific test. Verify the file arrives on the intended mounted disk and is recognized by the media server. Report actual results, unresolved blockers, and any changes made.

Do not claim a service is configured successfully merely because its web interface responds. If access, credentials, or authorization are missing, report exactly what remains to be done.
