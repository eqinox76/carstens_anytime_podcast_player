# Favourite Podcasts (Pinning in Queue Sort)

## Overview

Mark individual subscribed podcasts as **Favourite** in their subscription settings to pin them to the top of the **Up Next** queue when sorting **By podcast**.

- **Default:** Off (`false`)
- **Scope:** Per subscribed podcast, stored locally in Sembast.

---

## Behavior

1. **Sorting By Podcast (`QueueSortOrder.byPodcast`)**
   - **Favourite** podcasts (`favourite == true`) are pinned first, sorted alphabetically by podcast title (case-insensitive ascending), then oldest episode first (`publicationDate` ascending).
   - Non-favourite podcasts follow, also sorted alphabetically by podcast title (case-insensitive ascending), then oldest episode first.
2. **Newest First (`QueueSortOrder.newestFirst`)**
   - Unchanged; sorts strictly by `publicationDate` descending regardless of favourite status.
3. **Persistence & Feed Refresh**
   - Stored on `Podcast.favourite` in Sembast (`false` fallback for existing records).
   - Preserved across RSS feed refreshes.
   - Toggling **Favourite** immediately re-sorts the queue if **By podcast** is active.

---

## User Interface

- Open any subscribed podcast and tap the overflow menu (`...`) in the top bar ([`PodcastContextMenu`](../../lib/ui/podcast/podcast_context_menu.dart)).
- Tap **Favourite (`On` / `Off`)** (enabled only for subscribed podcasts) to toggle pinning.

---

## Architecture Notes

- **Entity:** `Podcast.favourite` in [`lib/entities/podcast.dart`](../../lib/entities/podcast.dart) (`defaultFavourite = false`).
- **Feed Refresh:** Preserved in [`MobilePodcastService`](../../lib/services/podcast/mobile_podcast_service.dart) alongside `filter`, `sort`, `autoDownloadCount`, and `skipBeginningSeconds`.
- **State Management:** [`PodcastBloc`](../../lib/bloc/podcast/podcast_bloc.dart) exposes a `favourite` sink, persists via `podcastService.save(..., withEpisodes: false)`, emits the updated `Podcast`, and triggers `audioPlayerService.refreshQueueSort()`.
- **Queue Sorting:** [`sortQueueEpisodes`](../../lib/services/audio/default_audio_player_service.dart) accepts `favouritePodcastGuids` and pins matching `episode.pguid` entries first when `QueueSortOrder.byPodcast` is selected.
