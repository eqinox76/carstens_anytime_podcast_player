# Android Auto

## Overview

Exposes Anytime Podcast Player as a native Android Auto media app via `audio_service`'s `MediaBrowserServiceCompat` integration so the user can browse **Queue** and **Subscriptions**, run voice searches, and control playback from the car head unit—including cold starts before opening the phone UI.

---

## Manifest & Automotive Capability

- **Automotive Descriptor ([`automotive_app_desc.xml`](../../android/app/src/main/res/xml/automotive_app_desc.xml)):**
  - Declares `<uses name="media" />` inside `<automotiveApp>`.
- **Android Manifest ([`AndroidManifest.xml`](../../android/app/src/main/AndroidManifest.xml)):**
  - Adds `<meta-data android:name="com.google.android.gms.car.application" android:resource="@xml/automotive_app_desc" />` inside `<application>`.
  - Reuses the existing exported `com.ryanheise.audioservice.AudioService` (`android.media.browse.MediaBrowserService`) and `MediaButtonReceiver` entries.

---

## Browse Tree & Content Style

Configured in [`DefaultAudioPlayerService`](../../lib/services/audio/default_audio_player_service.dart) via `AudioServiceConfig.androidBrowsableRootExtras` (`AndroidContentStyle.listItemHintValue` for both browsable and playable items, plus `android.media.browse.SEARCH_SUPPORTED: true`):

- **Root (`root`):**
  - `queue` (**Queue**, browsable)
  - `subscriptions` (**Subscriptions**, browsable)
- **Queue (`queue`):**
  - Mirrors `_queue` directly when the playing episode is queued (keeping its queue position intact), or prepends an unqueued directly-streamed/cold-restored episode at index `0` without duplicates (capped at 50 items to stay well within Android Binder IPC limits).
- **Subscriptions (`subscriptions`):**
  - Lists subscribed podcasts with favourite subscriptions pinned first, sorted alphabetically (case-insensitive ascending) within each tier (capped at 200 items).
- **Podcast Episodes (`podcast:<guid>`):**
  - Lists unplayed episodes sorted by the podcast's configured `PodcastEpisodeSort` (falling back to all episodes if none are unplayed, and falling back to podcast artwork if episode artwork is missing), capped at 50 items.
- **Recent (`recent`):**
  - Returns the active or first queued episode for Android media resumption.
- **Progress Indicators:**
  - Episode browse items include `android.media.extra.PLAYBACK_STATUS` (`0` = unplayed, `1` = partially played, `2` = played) and `androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE` (`0.0`–`1.0`).

---

## Playback, Queue Sync & Search

- **Media ID Alignment:** Active `MediaItem.id` uses `episode:<guid>` (matching browse items so Android Auto highlights the currently playing item and updates its browse progress bar), while the playback file/stream URL is carried in `extras['uri']`.
- **Queue Synchronization:** Queue and episode state updates push the active queue to `_audioHandler.updateQueue(...)` (with `queueTitle = 'Up Next'` and `queueIndex` matching `currentBrowseQueueIndex` while active) and emit non-null `{}` notifications on subscribed browse nodes (`queue`, `recent`, `subscriptions`, `podcast:<guid>`).
- **Playback Handlers (`_DefaultAudioPlayerHandler`):**
  - `playFromMediaId`: Plays or resumes a tapped episode, or plays the next unplayed / latest playable episode when given a `podcast:<guid>`.
  - `skipToQueueItem`: Switches playback to the chosen index in the active queue.
  - `search` & `playFromSearch`: Searches local queue, matching subscribed podcasts, and local episodes (prioritising queued and unplayed items, capped at 30 results); `search` returns up to 30 queue items for an empty query, while `playFromSearch` falls back to `playFromIdle()`.
- **Cold-Start Resilience:**
  - `getBrowseChildren`, `getBrowseMediaItem`, `playFromMediaId`, `skipToQueueItem`, `search`, and `play()` from an idle player restore a previously paused episode from `PersistentState` (`state.json`) if the service was launched directly by Android Auto without opening `MainActivity`.
  - Pausing via `MediaSession` persists `LastState.paused` so progress survives process restarts even when the UI was never opened.

---

## Risk Checks

- **Sembast persistence:** No database schema or store structure changed; `SembastRepository.findEpisodeById` was made null-safe so missing cold-start IDs return `null` cleanly instead of throwing.
- **Android audio focus:** Existing `AudioService` / `AudioSession` (`AudioInterruptionController`) audio-focus and transport-control handling (10s rewind, play/pause, 30s fast-forward) is unchanged.
- **Dependencies:** Zero new packages added to `pubspec.yaml`.
