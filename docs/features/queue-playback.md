# Up Next Queue & Playback Behavior

## Overview

Simplifies end-of-episode playback so playback stops when the Up Next queue is empty, and adds a sort direction toggle directly in the queue view.

## Behavior & Rules

### Queue Ordering & Next Episode
- **Persisted Order:** The queue is stored in Sembast as an ordered list of episode GUIDs (`Queue`), and the active sort order is persisted in `SettingsService` (`SharedPreferences` key `'queueSortOrder'`, defaulting to `newestFirst`).
- **Adding Episodes:** `addUpNextEpisode` appends new episodes and re-sorts `_queue` using the active `QueueSortOrder`.
- **Startup:** `_loadQueue` restores the persisted `QueueSortOrder` and sorts the loaded queue accordingly.
- **Manual Reordering:** Items can be dragged and dropped in `UpNextView` (`ReorderableListView`) to adjust order manually.

### End-of-Episode Playback (`_completed`)
When the currently playing episode finishes:
1. **Sleep timer (end of episode) with another episode remaining (`hasMoreEpisodes`):** Playback pauses near the end without advancing, keeping the finished episode unplayed, in `_queue`, and downloaded on disk until resumed.
2. **Removal & cleanup:** Otherwise, the finished episode is removed from `_queue` and its local download (if any) is deleted.
3. **Non-empty queue:** Playback advances to the next episode at the finished item's queue index, wrapping to index `0` if the finished episode was last in `_queue`.
4. **Empty queue:** Playback stops immediately (`AudioState.stopped` and `'queueend'`). Continuous autoplay into another episode is disabled.

### Sort Direction Toggle
Toggling the sort direction in the queue view sorts the current queue in place, persists the preference, and updates `QueueListState`:
- **Newest first (`QueueSortOrder.newestFirst`):** Sorts all queued episodes by `publicationDate` descending.
- **By podcast (`QueueSortOrder.byPodcast`):**
  1. Favourite podcasts (`Podcast.favourite == true`) are pinned first, followed by non-favourite podcasts (see [favourite-podcasts.md](favourite-podcasts.md)).
  2. Within each tier, sorted by subscription name (`Episode.podcast`, case-insensitive ascending).
  3. Within each subscription, **oldest first** (`publicationDate` ascending).

### Manual Next Episode Skip (`nextEpisode`)
- Triggered from the **Next Episode** button in `PlayerTransportControls` or from the Android notification / lock screen `Next Episode` custom media action (`'nextEpisode'`).
- `MediaAction.skipToNext` (`skipToNext()`) remains mapped to `fastForward()` so long-holding headphone controls continues to skip 30s.
- When another episode is queued (`hasMoreEpisodes`), completes and removes the current episode (including download cleanup) and advances to the next queued episode via `_completeAndAdvance(stopIfEmpty: false)`.
- When no other episode is queued, `nextEpisode()` is a no-op (and the transport button is disabled in the UI).

## UI

- **Detailed Player (`lib/ui/podcast/player_transport_controls.dart`):** Replaces the sleep timer button on the left with `SpeedSelectorWidget` and places the **Next Episode** (`Icons.skip_next`) button on the right (disabled when buffering or when no next episode is queued).
- **Android Notification & Lock Screen (`lib/services/audio/default_audio_player_service.dart`):** Exposes `[rewind, play/pause, fastforward, nextEpisode]` in `PlaybackState.controls` with `androidCompactActionIndices: [0, 1, 3]` (showing rewind, play/pause, and next episode in compact/lock-screen view).
- **Queue View (`lib/ui/podcast/up_next_view.dart`):** A compact toggle button (`Newest first` / `By podcast`) sits in the `Playing Next` header row (disabled when the queue is empty).
- **Settings (`lib/ui/settings/settings.dart`):** The Continuous Play toggle is removed since playback always stops when the queue is empty.

## Architecture & Implementation Notes

- **State & Events (`lib/state/queue_event_state.dart`):**
  - `QueueSortOrder` enum (`newestFirst`, `byPodcast`).
  - `QueueSortEvent` carrying the target `QueueSortOrder`.
  - `sortOrder` field on `QueueState` and `QueueListState`.
- **Settings (`lib/services/settings/settings_service.dart`, `lib/services/settings/mobile_settings_service.dart`):**
  - Stores and retrieves `queueSortOrder` in `SharedPreferences`.
- **BLoC (`lib/bloc/podcast/queue_bloc.dart`):**
  - Handles `QueueSortEvent` by calling `audioPlayerService.sortUpNext(event.sortOrder)` (which persists the updated order directly via `podcastService.saveQueue(...)`).
- **Audio Service (`lib/services/audio/audio_player_service.dart`, `lib/services/audio/default_audio_player_service.dart`):**
  - Implements `sortUpNext` and `sortQueueEpisodes`.
  - Re-sorts on `addUpNextEpisode` and `_loadQueue` using the persisted `QueueSortOrder`.
  - Simplified `_completed()` to stop directly when `_queue.isEmpty`.
- **Tests (`test/unit/services/queue_sort_test.dart`, `test/unit/services/settings_test.dart`):**
  - Covers `newestFirst`, two-step `byPodcast`, null `publicationDate` handling, and `queueSortOrder` persistence.
