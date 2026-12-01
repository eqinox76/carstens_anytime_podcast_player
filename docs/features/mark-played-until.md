# Mark Episodes Played Until

## Overview

Mark all unplayed episodes of a subscribed podcast as played up to and including a chosen **cutoff date** or **specific episode** from the subscription view.

- **Scope:** Per subscribed podcast, triggered from the subscription overflow menu.
- **Persistence:** Updates `Episode.played = true` and `Episode.position = 0` in Sembast.

---

## Behavior

1. **Cutoff by Date**
   - Selecting a calendar date (e.g. `2025-11-16`) marks all unplayed episodes published on or before the end of that local calendar day (`23:59:59.999`) as played.
2. **Cutoff by Episode**
   - Selecting a specific episode (e.g. Episode 25 on `2025-11-16`) marks that episode and all older unplayed episodes (`publicationDate <= target.publicationDate`) as played.
3. **Queue & Download Cleanup**
   - If a newly marked episode is currently playing, playback is stopped.
   - Newly marked episodes are removed from the **Up Next** queue and their local downloads are deleted via `AudioPlayerService.removeUpNextEpisode`.
   - Newer unplayed episodes in the queue or downloads are left untouched.
4. **Filter & Search Refresh**
   - Reloads the podcast's episode list so active filters (such as **Unplayed**) and search terms update immediately.

---

## User Interface

- Open any subscribed podcast and tap the overflow menu (`...`) in the top bar ([`PodcastContextMenu`](../../lib/ui/podcast/podcast_context_menu.dart)).
- Tap **Mark episodes played until...** (enabled only for subscribed podcasts).
- In [`MarkPlayedUntilDialog`](../../lib/ui/widgets/mark_played_until_dialog.dart):
  - Tap the date button to pick a cutoff date (e.g. `2025-11-16`), **or**
  - Type in the search field (title, episode number, or `YYYY-MM-DD` date) and tap an episode to set the cutoff to that exact episode.
  - Review the live count of episodes that will be marked as played, then tap **OK**.

---

## Architecture Notes

- **Cutoff Model & Pure Filter:** `MarkPlayedUntilCutoff` and `filterEpisodesPlayedUntil` in [`lib/bloc/podcast/podcast_bloc.dart`](../../lib/bloc/podcast/podcast_bloc.dart) encapsulate date-based and episode-based cutoff matching.
- **State Management:** [`PodcastBloc`](../../lib/bloc/podcast/podcast_bloc.dart) exposes a `markPlayedUntil` sink, saves changed episodes via `podcastService.saveEpisodes`, cleans up active/queued/downloaded episodes via `audioPlayerService`, and refreshes the episode stream.
- **UI:** [`MarkPlayedUntilDialog`](../../lib/ui/widgets/mark_played_until_dialog.dart) and [`PodcastContextMenu`](../../lib/ui/podcast/podcast_context_menu.dart) (Material and Cupertino).
