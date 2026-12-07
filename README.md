# Carsten's Anytime Podcast Player

This is a **highly customised personal fork** of [Anytime Podcast Player](https://github.com/amugofjava/anytime_podcast_player), tailored specifically for Carsten Rietz's (`eqinox76`) personal preferences on Android.

Because this fork is built for a single user, features and defaults are opinionated and may diverge significantly from upstream Anytime Podcast Player.

## Key Customisations

- **Per-subscription auto-download:** Automatically downloads the oldest unplayed episodes per subscription on Wi-Fi (respecting Android Battery Saver) and adds them to the playback queue once downloaded (see [docs/features/auto-download.md](docs/features/auto-download.md)).
- **Unified Queue & Downloads:** Treats queued and downloaded episodes as a single 1:1 list in the bottom navigation **Queue** tab, with mobile-data confirmation on manual queue and automatic cleanup of played/removed files (see [docs/features/unified-queue-downloads.md](docs/features/unified-queue-downloads.md)).
- **AntennaPod database import:** Imports subscriptions and played episode history directly from an AntennaPod SQLite `.db` backup (see [docs/features/antennapod-import.md](docs/features/antennapod-import.md)).
- **Up Next queue sorting & stop-on-empty:** Stops playback when the queue is empty and provides a queue sort toggle (`Newest first` / `By podcast`, oldest first per subscription) (see [docs/features/queue-playback.md](docs/features/queue-playback.md)).
- **Per-subscription skip beginning:** Skips the first `0–120s` (in `10s` steps, default `Off`) when starting an episode from `0:00` to bypass intro ads (see [docs/features/skip-beginning.md](docs/features/skip-beginning.md)).
- **Favourite podcasts:** Marks individual subscriptions as favourite so they are pinned first (sorted alphabetically) when the Up Next queue is sorted **By podcast** (see [docs/features/favourite-podcasts.md](docs/features/favourite-podcasts.md)).
- **Mark episodes played until:** Marks all episodes of a subscription as played up to a chosen date or episode from the subscription menu (see [docs/features/mark-played-until.md](docs/features/mark-played-until.md)).
- **Android Auto:** Exposes **Queue** and **Subscriptions** browse folders, voice search, completion progress badges, and cold-start playback resume for Android Auto head units (see [docs/features/android-auto.md](docs/features/android-auto.md)).
- **Automated Android releases:** GitHub Actions builds and publishes signed `arm64` release APKs directly to [GitHub Releases](https://github.com/eqinox76/carstens_anytime_podcast_player/releases) for direct installation or updates via Obtainium.

## Building & Testing

```bash
flutter pub get
flutter test
```

To enable Podcast Index search in local builds, pass your API credentials via `--dart-define`:

```bash
flutter run --dart-define=PINDEX_KEY=mykey --dart-define=PINDEX_SECRET=mysecret
```

## Credits & License

Originally created by Ben Hills as [Anytime Podcast Player](https://github.com/amugofjava/anytime_podcast_player).
Maintained as a personal fork by Carsten Rietz (`eqinox76`).

Licensed under the **BSD-3-Clause** license. See [LICENSE](LICENSE) for details.
