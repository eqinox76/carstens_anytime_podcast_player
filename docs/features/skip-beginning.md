# Skip Beginning (Per-Subscription)

## Overview

The **Skip beginning** feature allows you to automatically skip a configurable number of seconds at the start of episodes for individual podcast subscriptions (for example, to bypass recurring intro ads or sponsor reads).

- **Default:** Off (`0s`)
- **Range:** `0s` to `120s` in `10s` steps (`Off`, `10s`, `20s`, ..., `120s`)
- **Scope:** Per subscribed podcast, stored locally in Sembast.

---

## Behavior

1. **When it applies**
   - Skipping is applied only when an episode starts from position `0` (`episode.position == 0`), including:
     - Playing an unplayed episode for the first time.
     - Replaying a completed episode whose position was reset to `0`.
     - Auto-playing the next episode from the **Up Next** queue.
   - If an episode already has a saved resume position (`episode.position > 0`), playback resumes from that saved position instead of jumping back or skipping again.
   - Even if an episode is shorter than the configured skip duration, the configured skip offset is still applied without special-case clamping.

2. **Manual seeking**
   - Setting the skip option only sets the initial playback position when starting from `0`. You can still manually rewind or scrub back into the skipped intro at any time.

3. **Persistence & Feed Refresh**
   - The setting is stored on the `Podcast` entity (`skipBeginningSeconds`) in the local Sembast database.
   - Refreshing a podcast's RSS feed preserves the saved `skipBeginningSeconds` value.

---

## User Interface

- Open any subscribed podcast and tap the overflow menu (`...`) in the top bar ([`PodcastContextMenu`](../../lib/ui/podcast/podcast_context_menu.dart)).
- Select **Skip beginning (`Off` / `Ns`)** (enabled only for subscribed podcasts).
- Adjust the slider (`0s` to `120s` in `10s` increments) in [`SkipBeginningDialog`](../../lib/ui/widgets/skip_beginning_dialog.dart) and tap **OK** to save.

---

## Architecture Notes

- **Entity:** `Podcast.skipBeginningSeconds` in [`lib/entities/podcast.dart`](../../lib/entities/podcast.dart) (`defaultSkipBeginningSeconds = 0`, `maxSkipBeginningSeconds = 120`, clamped on deserialization).
- **Feed Refresh:** Preserved in [`MobilePodcastService`](../../lib/services/podcast/mobile_podcast_service.dart) alongside `filter`, `sort`, and `autoDownloadCount`.
- **State Management:** [`PodcastBloc`](../../lib/bloc/podcast/podcast_bloc.dart) exposes `skipBeginningSeconds` sink, persists updates via `podcastService.save(..., withEpisodes: false)`, and emits the updated `Podcast` state.
- **Playback:** [`DefaultAudioPlayerService._playNextEpisode`](../../lib/services/audio/default_audio_player_service.dart) checks `episode.position == 0` and looks up the parent podcast by `episode.pguid`; if `skipBeginningSeconds > 0`, it sets `episode.position = skipBeginningSeconds * 1000` before broadcasting position and calling `_audioHandler.playMediaItem(...)`.
