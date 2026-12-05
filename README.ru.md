<p align="center"><img src="media/icon.png" width="320" alt="CINÉ"></p>

# CINÉ: медиацентр для Apple TV

[English](README.md)

**Фильмы, сериалы и бесплатная музыка YouTube без рекламы. Одно приложение для Apple TV в стиле Liquid Glass.**

CINÉ собирает всё на одном спокойном экране: каталог всех фильмов и сериалов с трейлерами и рейтингами, просмотр из ваших собственных источников, вашу медиатеку Radarr, Sonarr и Lidarr и полноценный музыкальный сервис: весь каталог YouTube Music бесплатно, без рекламы и без подписки Premium. Нативный SwiftUI с Liquid Glass, плавно работает на Apple TV, 10 языков интерфейса.

Бесплатно и с открытым кодом (GPL-3.0). Форкайте, меняйте, выпускайте своё. Свой сервер тоже настроить просто: это за вас сделает ИИ‑агент по готовой [инструкции](#настроить-всё-с-помощью-ииагента).

![Главная](media/screenshots/01-home-hero.jpg)

## Возможности

**Главная**

- Полноэкранный слайдер: трейлеры запускаются сами, логотип, рейтинги и описание, листается пультом влево и вправо.
- Много полок: В тренде, Топ‑10 с трейлерами прямо в карточках, Netflix, HBO, Disney+, Apple TV+, Prime Video, новые премьеры и другие. Выбор и порядок полок в Настройках.
- Top Shelf на главном экране Apple TV.
- То, что нельзя посмотреть через ваши источники, можно автоматически скрывать.

**Фильмы и сериалы**

- Страница фильма и сериала: трейлер, актёры, сезоны и серии, рейтинги IMDb, Rotten Tomatoes и Metacritic.
- Смотрите через KinoPub (по своей подписке) или торренты, которые находит Prowlarr и стримит ваш TorrServer.
- Список раздач с фильтром по качеству (4K, 1080p, 720p) и языку озвучки, по сидам. Плеер открывает MKV и почти любой другой формат.
- **Добавить в медиатеку** отправляет фильм, сериал или альбом в Radarr, Sonarr или Lidarr прямо с телевизора. Overseerr и Jellyseerr подключают их автоматически.

**Музыка: бесплатно, без рекламы, без Premium**

- **Весь каталог YouTube Music без рекламы и без YouTube Premium**, с фоновым воспроизведением, как в платной подписке: лента, чарты, подборки по настроению и жанрам, новинки, альбомы, исполнители и плейлисты.
- Мини‑плеер в боковой панели и экран «Сейчас играет» с синхронным текстом песен и клипами.
- Ваша музыка из Jellyfin и Plex в той же медиатеке.
- Вход в YouTube по желанию: ваши лайки, плейлисты и исполнители. Импорт плейлистов Spotify, CSV и медиатеки Apple Music.

**Профили для всей семьи**

- Одна Apple TV на всю семью: у каждого свой профиль с аватаром и своим языком интерфейса. Один смотрит CINÉ на английском, другой на русском или французском.
- У каждого профиля свой порядок источников, своя музыка (лайки, история, импортированные плейлисты) и свой аккаунт YouTube.
- 10 языков: English, Français, Русский, Español, Deutsch, Italiano, Português, Українська, Polski, Türkçe.

**Поиск и оформление**

- Единый поиск по фильмам, сериалам и музыке.
- Светлая и тёмная тема по настройке tvOS.

**Пульт**

- Сделано под Siri Remote: кнопка «Назад» сначала прокручивает наверх, потом выходит на уровень выше.

## Скриншоты

### Главная

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/01-home-hero.jpg" alt="Главная"></td>
    <td width="50%"><img src="media/screenshots/02-home-top10.jpg" alt="Топ‑10 с трейлерами"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/03-home-shelf2.jpg" alt="Полки"></td>
    <td width="50%"><img src="media/screenshots/04-home-shelves.jpg" alt="Полки стримингов"></td>
  </tr>
</table>

### Фильмы и сериалы

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/08-movie-page.jpg" alt="Страница фильма"></td>
    <td width="50%"><img src="media/screenshots/09-movie-page-lower.jpg" alt="Актёры и другое"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/13-series-page.jpg" alt="Страница сериала"></td>
    <td width="50%"><img src="media/screenshots/14-series-episodes.jpg" alt="Сезоны и серии"></td>
  </tr>
</table>

### Музыка

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/20-music-home.jpg" alt="Главная Музыки"></td>
    <td width="50%"><img src="media/screenshots/21-music-home-2.jpg" alt="Подборки"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/22-music-home-3.jpg" alt="Настроения и жанры"></td>
    <td width="50%"><img src="media/screenshots/50-rail.jpg" alt="Боковая панель с мини‑плеером"></td>
  </tr>
</table>

### Поиск

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/30-search.jpg" alt="Поиск"></td>
    <td width="50%"><img src="media/screenshots/34-search-movies.jpg" alt="Результаты поиска"></td>
  </tr>
</table>

### Настройки

<table>
  <tr>
    <td width="50%"><img src="media/screenshots/40-settings.jpg" alt="Настройки"></td>
    <td width="50%"><img src="media/screenshots/41-settings-2.jpg" alt="Источники"></td>
  </tr>
  <tr>
    <td width="50%"><img src="media/screenshots/42-settings-3.jpg" alt="Полки главной"></td>
    <td width="50%"><img src="media/screenshots/06-movie-card.jpg" alt="Карточка"></td>
  </tr>
</table>

## Поддержать CINÉ

CINÉ делает и поддерживает один человек в свободное время. Приложение бесплатное и останется бесплатным. От донатов зависит, сколько времени я смогу в него вкладывать: они позволяют регулярно выпускать обновления, покупать технику для тестов и двигать планы вперёд (воспроизведение из Jellyfin и Plex, новые источники, новые языки). Если CINÉ сделал ваш телевизор лучше, чашка кофе поможет ему жить дальше.

Автор — [Денис Ефремов](https://denisefremov.com), дизайнер интерфейсов с опытом более 16 лет, автор бесплатных лаунчеров с открытым кодом [Luma](https://github.com/funnymataleao/luma-webos-launcher) и Rift.

- ☕ **Ko-fi:** [ko-fi.com/dennis_oizo](https://ko-fi.com/dennis_oizo)
- 🍵 **Buy Me a Coffee:** [buymeacoffee.com/denisefremov](https://buymeacoffee.com/denisefremov)
- 💖 **GitHub Sponsors:** [github.com/sponsors/funnymataleao](https://github.com/sponsors/funnymataleao)
- 🪙 **USDT (TRC20):** `TKPVRy9oYjLsbQMtbDzvkXDu73mg7tLN5u`

## Установка

На Apple TV нельзя поставить приложение из файла, поэтому CINÉ устанавливается из Xcode на Mac:

- **Бесплатный Apple ID:** работает. Раз в 7 дней приложение нужно переустановить из Xcode, а в Top Shelf вместо постеров будет баннер CINÉ.
- **Apple Developer Program (99 $ в год):** установка живёт год, в Top Shelf показываются постеры.

Пошаговая сборка и где взять ключи API — ниже.

### Настроить всё с помощью ИИ‑агента

Торренты, Prowlarr, Radarr, Sonarr и остальное вручную настраивать долго. В CINÉ есть [SETUP_AGENT.md](SETUP_AGENT.md) — готовая инструкция для ИИ‑агентов вроде Claude Code или Codex. Отдайте её агенту со словами *«Прочитай SETUP_AGENT.md и настрой мне всё»*: он соберёт и поставит CINÉ на Apple TV, установит через Docker нужные сервисы на ваш компьютер или сервер, свяжет их между собой, проверит, что всё работает, и подскажет, что именно ввести в Настройках CINÉ. Перед каждым изменением он спрашивает разрешения.

## Сборка из исходников

### Что нужно

- Mac с Xcode 26 или новее и Apple TV на tvOS 26 или новее.
- Apple ID. Подойдёт бесплатный: поставьте `CINE_TOP_SHELF = NO` и переустанавливайте из Xcode раз в 7 дней.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.
- Бесплатный аккаунт TMDB (нужен для каталога).

### Сборка

1. Склонируйте репозиторий.
2. Скопируйте шаблон настроек и заполните его:

   ```sh
   cp Config/Secrets.example.xcconfig Config/Secrets.local.xcconfig
   ```

   `Secrets.local.xcconfig` в .gitignore. Никогда его не коммитьте.

   | Параметр | Обязателен | Где взять |
   | --- | --- | --- |
   | `DEVELOPMENT_TEAM` | да | Xcode → Settings → Accounts или developer.apple.com → Membership |
   | `CINE_BUNDLE_ID` | да | Любой свой bundle ID, например `com.yourname.cine` |
   | `CINE_TOP_SHELF` | нет | `NO` для бесплатного Apple ID: сборка без App Group, в Top Shelf баннер CINÉ |
   | `TMDB_API_KEY` | да | themoviedb.org → Settings → API |
   | `MDBLIST_API_KEY` | нет | mdblist.com → Preferences → API (рейтинги IMDb, Rotten Tomatoes, Metacritic) |
   | `KINOPUB_CLIENT_ID` / `_SECRET` | нет | См. [KinoPub](#kinopub) |
   | `YTM_OAUTH_CLIENT_ID` / `_SECRET` | нет | См. [Вход в YouTube](#вход-в-youtube) |

   Если ключа нет, соответствующая функция просто скрыта, остальное работает.

3. Сгенерируйте проект Xcode и запустите на Apple TV:

   ```sh
   xcodegen generate
   open CineShowcase.xcodeproj
   ```

У плеера торрентов (KSPlayer) нет сборки для симулятора tvOS, поэтому собирайте на настоящую Apple TV.

### Подключение сервисов

Всё настраивается на телевизоре, в **Настройках**. **Найти сервер** ищет сервисы в вашей сети, пароли и ключи хранятся в Keychain Apple TV.

| Сервис | Обычный порт | Зачем |
| --- | ---: | --- |
| TorrServer | 8090 | Стриминг торрентов, на которые у вас есть права |
| Prowlarr | 9696 | Поиск раздач |
| Radarr / Sonarr / Lidarr | 7878 / 8989 / 8686 | Добавление фильмов, сериалов и музыки в медиатеку |
| Overseerr / Jellyseerr | 5055 / 5056 | Запросы; сами подключают Radarr и Sonarr |
| Jellyfin / Plex | 8096 / 32400 | Ваша музыка; воспроизведение видео в работе |

Не открывайте эти сервисы и их ключи API в интернет.

#### KinoPub

KinoPub — платный сторонний сервис, нужна своя подписка. Настройки → KinoPub показывают код, который вводится на странице устройств KinoPub. Для входа нужны client ID и secret API KinoPub в `Secrets.local.xcconfig`; в репозитории их нет.

#### Вход в YouTube

Музыка работает без входа. Чтобы видеть свои лайки, плейлисты и исполнителей, создайте свой OAuth‑клиент Google (в проекте его нет):

1. В [Google Cloud Console](https://console.cloud.google.com/) создайте проект и включите **YouTube Data API v3**.
2. OAuth consent screen: **External**, добавьте свой аккаунт Google в **test users** и scope `https://www.googleapis.com/auth/youtube`.
3. Credentials → OAuth client ID → **TVs and Limited Input devices**.
4. Впишите ID и secret в `YTM_OAUTH_CLIENT_ID` и `YTM_OAUTH_CLIENT_SECRET`, пересоберите и войдите в Настройки → YouTube Music через google.com/device.

Пока consent screen в режиме *Testing*, Google сбрасывает вход через 7 дней; переключите свой клиент в *In production*. Никогда не публикуйте client secret.

## Приватность

- Никакой телеметрии, аккаунтов и рекламы.
- Пароли, токены и ключи API хранятся в Keychain Apple TV, только на этом устройстве.
- В приложении нет встроенных серверов и ключей: вы используете свой ключ TMDB и свои сервисы.

## Благодарности

Движок воспроизведения — [KSPlayer](https://github.com/kingslay/KSPlayer). Каталог — [TMDB](https://www.themoviedb.org), рейтинги — [MDBList](https://mdblist.com), тексты песен — [LRCLIB](https://lrclib.net). Аватары — [DiceBear](https://www.dicebear.com).

Продукт использует TMDB API, но не одобрен и не сертифицирован TMDB. CINÉ не связан с Apple, YouTube, Google, KinoPub, Jellyfin или Plex. Используйте его только с контентом, который вам принадлежит или к которому у вас есть законный доступ.

## Как это сделано

Большая часть кода написана с помощью ИИ‑ассистентов (Claude Code и OpenAI Codex) под руководством автора и проверена на настоящей Apple TV 4K. Каждое изменение проверялось на телевизоре перед выпуском.

## Лицензия

[GPL-3.0](LICENSE). См. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
