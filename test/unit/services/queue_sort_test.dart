import 'package:anytime/entities/episode.dart';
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
}
