import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/services/audio/default_audio_player_service.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:flutter_test/flutter_test.dart';

Episode _episode({
  required String guid,
  required String podcast,
  DateTime? publicationDate,
}) {
  return Episode(
    guid: guid,
    pguid: 'p-$podcast',
    podcast: podcast,
    title: 'Title $guid',
    description: '',
    publicationDate: publicationDate,
  );
}

void main() {
  group('sortQueueEpisodes', () {
    test('sorts newest first across all podcasts', () {
      final episodes = [
        _episode(guid: '1', podcast: 'Alpha', publicationDate: DateTime(2025, 1, 1)),
        _episode(guid: '2', podcast: 'Beta', publicationDate: DateTime(2025, 3, 1)),
        _episode(guid: '3', podcast: 'Alpha', publicationDate: DateTime(2025, 2, 1)),
      ];

      sortQueueEpisodes(episodes, QueueSortOrder.newestFirst);

      expect(episodes.map((e) => e.guid).toList(), ['2', '3', '1']);
    });

    test('sorts by podcast name ascending, then oldest first within each podcast', () {
      final episodes = [
        _episode(guid: 'b-new', podcast: 'beta Pod', publicationDate: DateTime(2025, 4, 1)),
        _episode(guid: 'a-new', podcast: 'Alpha Pod', publicationDate: DateTime(2025, 3, 1)),
        _episode(guid: 'b-old', podcast: 'beta Pod', publicationDate: DateTime(2025, 1, 15)),
        _episode(guid: 'a-old', podcast: 'Alpha Pod', publicationDate: DateTime(2025, 1, 1)),
        _episode(guid: 'a-mid', podcast: 'Alpha Pod', publicationDate: DateTime(2025, 2, 1)),
      ];

      sortQueueEpisodes(episodes, QueueSortOrder.byPodcast);

      expect(
        episodes.map((e) => e.guid).toList(),
        ['a-old', 'a-mid', 'a-new', 'b-old', 'b-new'],
      );
    });

    test('pins favourite podcasts first in lexicographical order when sorting by podcast', () {
      final episodes = [
        _episode(guid: 'a1', podcast: 'Alpha', publicationDate: DateTime(2025, 1, 1)),
        _episode(guid: 'z2', podcast: 'Zeta', publicationDate: DateTime(2025, 2, 1)),
        _episode(guid: 'm1', podcast: 'Mid', publicationDate: DateTime(2025, 1, 10)),
        _episode(guid: 'z1', podcast: 'Zeta', publicationDate: DateTime(2025, 1, 5)),
        _episode(guid: 'b1', podcast: 'Beta', publicationDate: DateTime(2025, 1, 20)),
      ];

      sortQueueEpisodes(
        episodes,
        QueueSortOrder.byPodcast,
        favouritePodcastGuids: {'p-Zeta', 'p-Mid'},
      );

      expect(
        episodes.map((e) => e.guid).toList(),
        ['m1', 'z1', 'z2', 'a1', 'b1'],
      );
    });

    test('does not pin favourites when sorting newest first', () {
      final episodes = [
        _episode(guid: 'fav-old', podcast: 'Zeta', publicationDate: DateTime(2025, 1, 1)),
        _episode(guid: 'other-new', podcast: 'Alpha', publicationDate: DateTime(2025, 3, 1)),
      ];

      sortQueueEpisodes(
        episodes,
        QueueSortOrder.newestFirst,
        favouritePodcastGuids: {'p-Zeta'},
      );

      expect(episodes.map((e) => e.guid).toList(), ['other-new', 'fav-old']);
    });

    test('handles null publication dates without throwing', () {
      final episodes = [
        _episode(guid: 'dated', podcast: 'Alpha', publicationDate: DateTime(2025, 1, 1)),
        _episode(guid: 'undated', podcast: 'Alpha'),
      ];

      sortQueueEpisodes(episodes, QueueSortOrder.newestFirst);
      expect(episodes.map((e) => e.guid).toList(), ['dated', 'undated']);

      sortQueueEpisodes(episodes, QueueSortOrder.byPodcast);
      expect(episodes.map((e) => e.guid).toList(), ['undated', 'dated']);
    });
  });

  group('Podcast.favourite persistence', () {
    test('defaults favourite to false when missing from map', () {
      final podcast = Podcast.fromMap(1, <String, dynamic>{
        'guid': 'g1',
        'title': 'Test Pod',
        'url': 'https://example.com/feed.xml',
      });

      expect(podcast.favourite, isFalse);
    });

    test('round-trips favourite through toMap and fromMap', () {
      final podcast = Podcast(
        guid: 'g1',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Test Pod',
        favourite: true,
      );

      final restored = Podcast.fromMap(1, podcast.toMap());
      expect(restored.favourite, isTrue);
    });
  });
}
