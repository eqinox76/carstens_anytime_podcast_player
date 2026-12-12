# Per-Subscription Auto-Download

## Overview

Automatically downloads the oldest unplayed, unstarted `X` episodes for each subscribed podcast so episodes are ready for offline listening without manual intervention.

## Behavior & Rules

### Per-Subscription Count (`X`)
- **Default:** `5` episodes for every subscribed podcast (existing and newly subscribed).
- **Override:** Can be set per subscription to `0` (off) or any positive number (e.g., `3` for one podcast, `5` for another).
- **No global setting:** There is no global auto-download toggle or global default UI in Settings.

### Episode Selection
For each subscribed podcast with `autoDownloadCount > 0`:
1. Filter episodes to **unplayed and unstarted** only (`!episode.played && episode.position == 0`).
   - Partially played episodes (`position > 0`) do **not** count toward `X`.
2. Sort eligible episodes **oldest first** (`publicationDate` ascending).
3. Take the first `X` episodes.
4. For each of those `X` episodes:
   - Skip if already downloaded (`DownloadState.downloaded`), currently downloading (`DownloadState.downloading`), or queued (`DownloadState.queued`).
   - Otherwise, mark `episode.queueAfterDownload = true` and enqueue for download via `DownloadService.downloadEpisode`.

### Automatic Queueing After Download
- When an auto-downloaded episode finishes downloading (`DownloadState.downloaded`, 100%), it is automatically appended to the playback queue via `AudioPlayerService.addUpNextEpisode` and persisted.
- Manual queueing initiates downloads directly (see [unified-queue-downloads.md](unified-queue-downloads.md)).
- Episodes that fail, are cancelled, are deleted, or are marked played before download finishes are not queued, and `queueAfterDownload` is cleared.
- Duplicates are skipped by `addUpNextEpisode`.

### Deleted Episodes & Cleanup
- **Deleted episodes:** Marked as played so they are not re-downloaded on subsequent runs (`markDeletedEpisodesAsPlayed` defaults to `true`, and deleting an episode from a subscription with auto-download enabled marks it as played).
- **No excess cleanup on count reduction:** This feature only tops up missing downloads up to `X`. It does not delete excess downloads if `X` is lowered (e.g., from `5` to `3`). Played episodes always have their downloaded files deleted automatically (see [unified-queue-downloads.md](unified-queue-downloads.md)).

### Scheduling & Constraints
- **Combined with feed refresh:** Runs as part of the normal refresh flow (`MobilePodcastService.refreshFeeds`), both on the background refresh (`BackgroundFetchConfig` using `autoUpdateEpisodePeriod` clamped to `15–2880` minutes, stopped when disabled, and keeping `stopOnTerminate: true` and `enableHeadless: false`) and on **manual** refresh.
- **Wi-Fi only:** Auto-download strictly requires an active Wi-Fi connection (`ConnectivityResult.wifi`). If *Background refresh on mobile data* is enabled, RSS feeds may still refresh over mobile data, but auto-download is skipped until on Wi-Fi.
- **Battery & Battery Saver:**
  - Uses Android's standard `requiresBatteryNotLow: true` constraint on background fetch.
  - Checks Android Battery Saver mode (`PowerManager.isPowerSaveMode`) before enqueuing downloads; skips auto-download when Battery Saver is active.

## UI

- **Per-subscription configuration:** 3-dot overflow menu (`PodcastContextMenu`) on the `PodcastDetails` screen (enabled only when subscribed). Opens a simple dialog/bottom sheet showing the current value (default `5`, `0` = Off) with a `+/-` stepper to adjust `X` for that subscription.
- **Manual trigger:** 3-dot overflow menu on the home screen app bar (`AnytimeHomePage`), directly under **Refresh Library** (`Start Auto-download`), triggers `PodcastEvent.autoDownload` via `PodcastBloc`. While auto-download is running (manually or during a refresh), the item is disabled and displays a `CircularProgressIndicator`.

## Architecture & Implementation Notes

- **Entity & Persistence (`lib/entities/podcast.dart`, `lib/entities/episode.dart`, Sembast):**
  - Add `int autoDownloadCount` to `Podcast` (default `5`).
  - Persist `autoDownloadCount` in `Podcast.toMap()` and read it in `Podcast.fromMap()` with a fallback to `5` when absent so existing Sembast records remain backwards-compatible.
  - Add `bool queueAfterDownload` to `Episode` (default `false`, persisted in Sembast with fallback `false`) so auto-downloaded episodes are still queued even if the app restarts before the download completes.
- **BLoC (`lib/bloc/podcast/podcast_bloc.dart`):**
  - Add an event/method to update `podcast.autoDownloadCount` and persist via `podcastService.save(podcast, withEpisodes: false)`.
- **Refresh & Download Integration (`lib/services/podcast/mobile_podcast_service.dart`, `lib/services/download/mobile_download_service.dart`):**
  - After refreshing feeds in `refreshFeeds`, check Wi-Fi connectivity and Battery Saver state, then enqueue missing episodes for each subscription.
  - Enqueueing via `flutter_downloader` is asynchronous, so the background refresh task only needs time to enqueue tasks rather than wait for downloads to finish.
  - When `MobileDownloadService` observes a completed download with `queueAfterDownload == true`, it clears the flag, saves the episode, and invokes `onAutoDownloadComplete` (`AudioPlayerService.addUpNextEpisode`).
- **Risk Checks:**
  - **Sembast persistence:** Additive fields (`Podcast.autoDownloadCount` default `5`, `Episode.queueAfterDownload` default `false`); no destructive migration required.
  - **Android audio focus:** Unaffected.
  - **Dependencies:** Checking Android Battery Saver mode can be done via a small platform `MethodChannel` to `PowerManager.isPowerSaveMode` (avoids adding a new dependency).
