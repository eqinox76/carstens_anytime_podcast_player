import 'package:anytime/bloc/podcast/podcast_bloc.dart';
import 'package:anytime/entities/episode.dart';
import 'package:flutter_test/flutter_test.dart';

Episode _episode({
  required String guid,
  DateTime? publicationDate,
  bool played = false,
  int episodeNumber = 0,
}) {
  return Episode(
    guid: guid,
    pguid: 'p-1',
    podcast: 'Test Podcast',
    title: 'Episode $guid',
    description: '',
    publicationDate: publicationDate,
    played: played,
    episode: episodeNumber,
  );
}

void main() {
  group('filterEpisodesPlayedUntil', () {
    test('marks unplayed episodes on or before cutoff date (inclusive of end of day)', () {
      final episodes = [
        _episode(guid: 'ep26', publicationDate: DateTime(2025, 11, 17, 8, 0), episodeNumber: 26),
        _episode(guid: 'ep25', publicationDate: DateTime(2025, 11, 16, 20, 30), episodeNumber: 25),
        _episode(guid: 'ep24', publicationDate: DateTime(2025, 11, 16, 6, 0), episodeNumber: 24),
        _episode(guid: 'ep23', publicationDate: DateTime(2025, 11, 10, 12, 0), played: true, episodeNumber: 23),
        _episode(guid: 'ep22', publicationDate: DateTime(2025, 11, 1, 12, 0), episodeNumber: 22),
        _episode(guid: 'nodate', publicationDate: null),
      ];

      final result = filterEpisodesPlayedUntil(
        episodes,
        MarkPlayedUntilCutoff.byDate(DateTime(2025, 11, 16)),
      );

      expect(result.map((e) => e.guid).toList(), ['ep25', 'ep24', 'ep22']);
    });

    test('marks target episode and all older unplayed episodes by episode cutoff', () {
      final target = _episode(
        guid: 'ep25',
        publicationDate: DateTime(2025, 11, 16, 12, 0),
        episodeNumber: 25,
      );
      final episodes = [
        _episode(guid: 'ep26', publicationDate: DateTime(2025, 11, 17, 12, 0), episodeNumber: 26),
        target,
        _episode(guid: 'ep24', publicationDate: DateTime(2025, 11, 15, 12, 0), episodeNumber: 24),
        _episode(guid: 'ep23', publicationDate: DateTime(2025, 11, 14, 12, 0), played: true, episodeNumber: 23),
        _episode(guid: 'ep22', publicationDate: DateTime(2025, 11, 13, 12, 0), episodeNumber: 22),
      ];

      final result = filterEpisodesPlayedUntil(
        episodes,
        MarkPlayedUntilCutoff.byEpisode(target),
      );

      expect(result.map((e) => e.guid).toList(), ['ep25', 'ep24', 'ep22']);
    });

    test('handles target episode without publicationDate by matching only target', () {
      final target = _episode(guid: 'ep-nodate', publicationDate: null);
      final episodes = [
        _episode(guid: 'ep2', publicationDate: DateTime(2025, 11, 17)),
        target,
        _episode(guid: 'ep1', publicationDate: DateTime(2025, 11, 10)),
      ];

      final result = filterEpisodesPlayedUntil(
        episodes,
        MarkPlayedUntilCutoff.byEpisode(target),
      );

      expect(result.map((e) => e.guid).toList(), ['ep-nodate']);
    });

    test('returns empty list when target episode is already played and no older unplayed episodes exist', () {
      final target = _episode(
        guid: 'ep25',
        publicationDate: DateTime(2025, 11, 16),
        played: true,
      );
      final episodes = [
        _episode(guid: 'ep26', publicationDate: DateTime(2025, 11, 17)),
        target,
        _episode(guid: 'ep24', publicationDate: DateTime(2025, 11, 15), played: true),
      ];

      final result = filterEpisodesPlayedUntil(
        episodes,
        MarkPlayedUntilCutoff.byEpisode(target),
      );

      expect(result, isEmpty);
    });
  });
}
