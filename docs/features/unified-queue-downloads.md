# Unified Queue & Downloads

## Overview

Unifies the playback **Queue** and **Downloads** into a single 1:1 concept (`Downloaded / Downloading Episodes ⇔ {Now Playing} ∪ Queue`) and replaces the **Downloads** bottom navigation tab with **Queue**.

## Behavior & Rules

### 1:1 Queue & Download Invariant
- **Manual Add to Queue:**
  - Adding an episode (`QueueAddEvent`, `QueueAddLatestEpisodeEvent`, `QueueAddNextUnplayedEpisodeEvent`) immediately places it in `_queue` (sorted by the active `QueueSortOrder`), persists the queue, and starts downloading via `DownloadService.downloadEpisode`.
  - **Mobile Data Confirmation:** Before queueing an undownloaded episode on mobile data (`ConnectivityResult.mobile` without Wi-Fi or Ethernet), `queueWithMobileDataCheck` shows a confirmation dialog. On Wi-Fi, queueing and downloading start immediately.
  - Queued items that are `queued` or `downloading` display a progress bar in `UpNextView`.
- **Background Auto-Download (`AutoDownloadService`):**
  - Continues to run on Wi-Fi (when Battery Saver is off) during feed refreshes using `queueAfterDownload = true`, so background auto-downloads enter the queue once 100% downloaded.
- **Remove from Queue:**
  - Removing a single episode (`QueueRemoveEvent`) is immediate (no confirmation dialog): it removes the item from `_queue`, cancels any active `FlutterDownloader` task, and deletes local files via `PodcastService.deleteDownload`.
  - The **Clear Queue** button is removed from `UpNextView`; episodes are removed individually via swipe-to-dismiss or the tile's queue controls.
  - `deleteDownload` marks deleted/cancelled episodes as played when *Mark deleted episodes as played* is enabled (default `true`) or `podcast.autoDownloadCount > 0`, preventing auto-download loops.
- **Direct Streaming & Displaced Now Playing:**
  - Tapping **Play** on an unqueued episode still streams immediately without forcing a download.
  - If `_currentEpisode` is unplayed and downloaded/downloading when another episode starts playing or `stop()` is called, `_requeueInterruptedEpisode` returns it to `_queue` (sorted by `_queueSortOrder`) so local files are never orphaned.
- **Played & Unsubscribed Cleanup:**
  - Completing playback in `DefaultAudioPlayerService._completed` (unless paused by the end-of-episode sleep timer) always deletes any local download.
  - Marking an episode (or all podcast episodes) as played, or unsubscribing from a podcast, stops playback if active, removes affected episodes from `_queue`, and deletes their downloads.
  - The *Delete downloaded episodes once played* (`deleteDownloadedPlayedEpisodes`) setting is removed.
- **Startup Reconciliation (`_loadQueue`):**
  - Reconciles `repository.findDownloads()` with `_queue` on startup: unplayed downloads not in `_queue` (and not `_currentEpisode`) are added to `_queue` and persisted; played downloads on disk are deleted.

## UI

- **Bottom Navigation (`lib/ui/anytime_podcast_app.dart`):**
  - Tabs are **Library**, **Discover**, and **Queue** (`Icons.queue_music`), replacing **Downloads**.
  - Removes the top-bar Queue icon, `UpNextPage`, `lib/ui/library/downloads.dart`, and unused `lib/ui/library/episodes.dart`.
  - Renders `UpNextView` with a standard `AppBar` on tab `2` to avoid `CustomScrollView` / `ReorderableListView` scroll conflicts.
- **Queue View (`lib/ui/podcast/up_next_view.dart`):**
  - Removes the **Clear Queue** button and confirmation dialog from the **Playing Next** header, keeping the sort toggle (`Newest first` / `By podcast`).
  - Reuses `EpisodeTile` (removing `DraggableEpisodeTile`) for both **Now Playing** and **Playing Next** entries, providing the same expandable description, 3-button action row, `PlayControl`, and `QueueControl` as the podcast view.
  - Passes an optional `reorderIndex` to `EpisodeTile` / `ExpandableEpisodeTile` to render a `ReorderableDragStartListener` (`Icons.drag_handle`) alongside `EpisodeTransportControls` inside `ReorderableListView.builder`.
- **Unified Episode Controls (`lib/ui/podcast/transport_controls.dart`, `lib/ui/widgets/episode_tile.dart`, `lib/ui/podcast/episode_details.dart`):**
  - Replaces `DownloadControl` and duplicate **Delete** buttons with a single **Queue** action (`QueueControl` on collapsed tiles; 3 actions on expanded tiles and details toolbar):
    - *Unqueued:* `playlist_add` → mobile-data check, add to queue, start download.
    - *Downloading:* circular progress (`DownloadButton`) → cancel download and remove from queue.
    - *Queued / Downloaded:* `playlist_add_check` → remove from queue and delete file.

## Architecture & Implementation Notes

- **Single Owner (`DefaultAudioPlayerService`):**
  - Owns queue persistence (`podcastService.saveQueue(_queue)` on every mutation, removing `QueueBloc`'s 2-second debounce), download triggering/deletion, startup reconciliation, and live download progress updates via `repository.episodeListener`.
- **Simplified BLoCs (`QueueBloc`, `EpisodeBloc`, `PodcastBloc`):**
  - Removes unused download/episode list streams from `EpisodeBloc` and manual download plumbing from `PodcastBloc`.
- **Risk Checks:**
  - **Sembast persistence:** Existing `_episodeStore` and `_queueStore` schemas are unchanged; startup reconciliation safely adopts pre-existing unqueued downloads.
  - **Android audio focus:** `AudioService` / `_DefaultAudioPlayerHandler` focus handling is unchanged.
  - **Dependencies:** Zero new packages added.

