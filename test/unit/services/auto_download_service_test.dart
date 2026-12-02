// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/services/download/auto_download_service.dart';
import 'package:anytime/services/download/download_manager.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/download/mobile_download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../mocks/mock_path_provider.dart';

class _FakeRepository implements Repository {
  final List<Podcast> _subscriptions;
  final Map<String, List<Episode>> _episodesByPodcast;
  final Map<String, Episode> _episodesByTaskId;
  final List<Episode> deletedEpisodes = <Episode>[];
  final List<Episode> savedEpisodes = <Episode>[];

  _FakeRepository({
    List<Podcast>? subscriptions,
    Map<String, List<Episode>>? episodesByPodcast,
    Map<String, Episode>? episodesByTaskId,
  })  : _subscriptions = subscriptions ?? <Podcast>[],
        _episodesByPodcast = episodesByPodcast ?? <String, List<Episode>>{},
        _episodesByTaskId = episodesByTaskId ?? <String, Episode>{};

  @override
  Future<List<Podcast>> subscriptions() async => _subscriptions;

  @override
  Future<List<Episode>> findEpisodesByPodcastGuid(
    String pguid, {
    PodcastEpisodeFilter filter = PodcastEpisodeFilter.none,
    PodcastEpisodeSort sort = PodcastEpisodeSort.none,
  }) async {
    return List<Episode>.from(_episodesByPodcast[pguid] ?? const <Episode>[]);
  }

  @override
  Future<Episode?> findEpisodeByTaskId(String taskId) async => _episodesByTaskId[taskId];

  @override
  Future<Episode> saveEpisode(Episode episode, [bool updateIfSame = false]) async {
    savedEpisodes.add(episode);
    if (episode.downloadTaskId != null) {
      _episodesByTaskId[episode.downloadTaskId!] = episode;
    }
    return episode;
  }

  @override
  Future<void> deleteEpisode(Episode episode) async {
    deletedEpisodes.add(episode);
  }

  @override
  Future<void> deleteEpisodes(List<Episode> episodes) async {
    deletedEpisodes.addAll(episodes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadService implements DownloadService {
  final List<Episode> downloaded = <Episode>[];
  final Set<String> failingGuids;
  final Set<String> rejectedGuids;

  _FakeDownloadService({
    this.failingGuids = const <String>{},
    this.rejectedGuids = const <String>{},
  });

  @override
  Future<bool> downloadEpisode(Episode episode) async {
    if (failingGuids.contains(episode.guid)) {
      throw Exception('download failed');
    }
    if (rejectedGuids.contains(episode.guid)) {
      return false;
    }
    downloaded.add(episode);
    return true;
  }

  @override
  void dispose() {}
}

class _FakeDownloadManager implements DownloadManager {
  final StreamController<DownloadProgress> controller = StreamController<DownloadProgress>.broadcast();

  @override
  Stream<DownloadProgress> get downloadProgress => controller.stream;

  @override
  Future<String?> enqueueTask(String url, String downloadPath, String fileName) async => 'task-1';

  @override
  void dispose() {
    controller.close();
  }
}

class _FakePodcastService implements PodcastService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Podcast _makePodcast(String guid, {int autoDownloadCount = Podcast.defaultAutoDownloadCount}) {
  return Podcast(
    guid: guid,
    url: 'https://example.com/$guid.rss',
    link: 'https://example.com/$guid',
    title: 'Podcast $guid',
    autoDownloadCount: autoDownloadCount,
  );
}

Episode _makeEpisode(
  String guid,
  String pguid, {
  DateTime? publicationDate,
  bool played = false,
  int position = 0,
  DownloadState downloadState = DownloadState.none,
  String? contentUrl = 'https://example.com/audio.mp3',
}) {
  return Episode(
    guid: guid,
    pguid: pguid,
    podcast: 'Podcast $pguid',
    title: 'Episode $guid',
    publicationDate: publicationDate,
    played: played,
    position: position,
    downloadState: downloadState,
    contentUrl: contentUrl,
  );
}

void main() {
  group('AutoDownloadService', () {
    test('skips when not on Wi-Fi', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 3)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1', 'p1', publicationDate: DateTime(2024, 1, 1)),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => false,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 0);
      expect(downloads.downloaded, isEmpty);
    });

    test('skips when in Battery Saver mode', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 3)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1', 'p1', publicationDate: DateTime(2024, 1, 1)),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => true,
      );

      final count = await service.run();

      expect(count, 0);
      expect(downloads.downloaded, isEmpty);
    });

    test('skips subscriptions with autoDownloadCount == 0', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 0)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1', 'p1', publicationDate: DateTime(2024, 1, 1)),
            _makeEpisode('e2', 'p1', publicationDate: DateTime(2024, 1, 2)),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 0);
      expect(downloads.downloaded, isEmpty);
    });

    test('downloads oldest X unplayed, unstarted episodes', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 2)],
        episodesByPodcast: {
          'p1': [
            // Intentionally unsorted, including a played episode and a null publicationDate
            _makeEpisode('e4', 'p1', publicationDate: DateTime(2024, 1, 4)),
            _makeEpisode('e_null', 'p1', publicationDate: null),
            _makeEpisode('e1_played', 'p1', publicationDate: DateTime(2024, 1, 1), played: true),
            _makeEpisode('e3', 'p1', publicationDate: DateTime(2024, 1, 3)),
            _makeEpisode('e2', 'p1', publicationDate: DateTime(2024, 1, 2)),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 2);
      expect(downloads.downloaded.map((e) => e.guid).toList(), ['e2', 'e3']);
    });

    test('partially played episodes (position > 0) do not count toward X and are not downloaded', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 2)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1_partial', 'p1', publicationDate: DateTime(2024, 1, 1), position: 15000),
            _makeEpisode('e2', 'p1', publicationDate: DateTime(2024, 1, 2)),
            _makeEpisode('e3_partial', 'p1', publicationDate: DateTime(2024, 1, 3), position: 500),
            _makeEpisode('e4', 'p1', publicationDate: DateTime(2024, 1, 4)),
            _makeEpisode('e5', 'p1', publicationDate: DateTime(2024, 1, 5)),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 2);
      expect(downloads.downloaded.map((e) => e.guid).toList(), ['e2', 'e4']);
    });

    test('already downloaded, downloading, and queued episodes count toward X and are not re-enqueued', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 4)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1', 'p1', publicationDate: DateTime(2024, 1, 1), downloadState: DownloadState.downloaded),
            _makeEpisode('e2', 'p1', publicationDate: DateTime(2024, 1, 2), downloadState: DownloadState.downloading),
            _makeEpisode('e3', 'p1', publicationDate: DateTime(2024, 1, 3), downloadState: DownloadState.queued),
            _makeEpisode('e4', 'p1', publicationDate: DateTime(2024, 1, 4), downloadState: DownloadState.none),
            _makeEpisode('e5', 'p1', publicationDate: DateTime(2024, 1, 5), downloadState: DownloadState.none),
          ],
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 1);
      expect(downloads.downloaded.map((e) => e.guid).toList(), ['e4']);
    });

    test('respects different autoDownloadCount per subscription', () async {
      final repo = _FakeRepository(
        subscriptions: [
          _makePodcast('p1', autoDownloadCount: 3),
          _makePodcast('p2', autoDownloadCount: 5),
        ],
        episodesByPodcast: {
          'p1': List.generate(
            6,
            (i) => _makeEpisode('p1_e${i + 1}', 'p1', publicationDate: DateTime(2024, 1, i + 1)),
          ),
          'p2': List.generate(
            7,
            (i) => _makeEpisode('p2_e${i + 1}', 'p2', publicationDate: DateTime(2024, 2, i + 1)),
          ),
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 8);
      expect(
        downloads.downloaded.map((e) => e.guid).toList(),
        ['p1_e1', 'p1_e2', 'p1_e3', 'p2_e1', 'p2_e2', 'p2_e3', 'p2_e4', 'p2_e5'],
      );
    });

    test('does not delete excess downloaded episodes when count is lowered', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 2)],
        episodesByPodcast: {
          'p1': List.generate(
            5,
            (i) => _makeEpisode(
              'e${i + 1}',
              'p1',
              publicationDate: DateTime(2024, 1, i + 1),
              downloadState: DownloadState.downloaded,
            ),
          ),
        },
      );
      final downloads = _FakeDownloadService();
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 0);
      expect(downloads.downloaded, isEmpty);
      expect(repo.deletedEpisodes, isEmpty);
    });

    test('skips episodes without contentUrl and continues after download errors', () async {
      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 3)],
        episodesByPodcast: {
          'p1': [
            _makeEpisode('e1_no_url', 'p1', publicationDate: DateTime(2024, 1, 1), contentUrl: ''),
            _makeEpisode('e2_fails', 'p1', publicationDate: DateTime(2024, 1, 2)),
            _makeEpisode('e3_ok', 'p1', publicationDate: DateTime(2024, 1, 3)),
          ],
        },
      );
      final downloads = _FakeDownloadService(failingGuids: {'e2_fails'});
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 1);
      expect(downloads.downloaded.map((e) => e.guid).toList(), ['e3_ok']);
    });

    test('sets queueAfterDownload on enqueued episodes and resets on rejection or error', () async {
      final epOk = _makeEpisode('e1_ok', 'p1', publicationDate: DateTime(2024, 1, 1));
      final epRejected = _makeEpisode('e2_rejected', 'p1', publicationDate: DateTime(2024, 1, 2));
      final epFails = _makeEpisode('e3_fails', 'p1', publicationDate: DateTime(2024, 1, 3));

      final repo = _FakeRepository(
        subscriptions: [_makePodcast('p1', autoDownloadCount: 3)],
        episodesByPodcast: {
          'p1': [epOk, epRejected, epFails],
        },
      );
      final downloads = _FakeDownloadService(
        failingGuids: {'e3_fails'},
        rejectedGuids: {'e2_rejected'},
      );
      final service = AutoDownloadService(
        repository: repo,
        downloadService: downloads,
        isOnWifi: () async => true,
        isPowerSaveMode: () async => false,
      );

      final count = await service.run();

      expect(count, 1);
      expect(epOk.queueAfterDownload, true);
      expect(epRejected.queueAfterDownload, false);
      expect(epFails.queueAfterDownload, false);
    });

    test('running stream emits true while running and false when finished', () async {
      final gate = Completer<bool>();
      final service = AutoDownloadService(
        repository: _FakeRepository(),
        downloadService: _FakeDownloadService(),
        isOnWifi: () => gate.future,
        isPowerSaveMode: () async => false,
      );

      final states = <bool>[];
      final sub = service.running.listen(states.add);
      await Future<void>.delayed(Duration.zero);

      final runFuture = service.run();
      await Future<void>.delayed(Duration.zero);

      // Concurrent run while already running returns 0 immediately
      expect(await service.run(), 0);
      expect(states, [false, true]);

      gate.complete(false);
      await runFuture;
      await Future<void>.delayed(Duration.zero);

      expect(states, [false, true, false]);

      await sub.cancel();
      service.dispose();
    });
  });

  group('MobileDownloadService auto-queue on download completion', () {
    setUp(() {
      PathProviderPlatform.instance = MockPathProvder();
    });

    test('queues auto-downloaded episode once download completes and clears flag', () async {
      final ep = _makeEpisode(
        'e1',
        'p1',
        downloadState: DownloadState.downloading,
      )
        ..downloadTaskId = 'task-1'
        ..filepath = 'Podcast_p1'
        ..filename = 'ep1.mp3'
        ..queueAfterDownload = true;

      final repo = _FakeRepository(episodesByTaskId: {'task-1': ep});
      final manager = _FakeDownloadManager();
      final queued = <Episode>[];
      final completer = Completer<void>();

      final downloadService = MobileDownloadService(
        repository: repo,
        downloadManager: manager,
        podcastService: _FakePodcastService(),
        onAutoDownloadComplete: (episode) async {
          queued.add(episode);
          completer.complete();
        },
      );

      manager.controller.add(DownloadProgress('task-1', 50, DownloadState.downloading));
      await Future<void>.delayed(Duration.zero);
      expect(queued, isEmpty);
      expect(ep.queueAfterDownload, true);

      manager.controller.add(DownloadProgress('task-1', 100, DownloadState.downloaded));
      await completer.future.timeout(const Duration(seconds: 2));

      expect(queued.map((e) => e.guid).toList(), ['e1']);
      expect(ep.downloadState, DownloadState.downloaded);
      expect(ep.queueAfterDownload, false);

      downloadService.dispose();
    });

    test('does not queue manually downloaded episodes', () async {
      final ep = _makeEpisode(
        'e_manual',
        'p1',
        downloadState: DownloadState.downloading,
      )
        ..downloadTaskId = 'task-manual'
        ..filepath = 'Podcast_p1'
        ..filename = 'manual.mp3'
        ..queueAfterDownload = false;

      final repo = _FakeRepository(episodesByTaskId: {'task-manual': ep});
      final manager = _FakeDownloadManager();
      final queued = <Episode>[];

      final downloadService = MobileDownloadService(
        repository: repo,
        downloadManager: manager,
        podcastService: _FakePodcastService(),
        onAutoDownloadComplete: (episode) async {
          queued.add(episode);
        },
      );

      manager.controller.add(DownloadProgress('task-manual', 100, DownloadState.downloaded));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queued, isEmpty);
      expect(ep.downloadState, DownloadState.downloaded);

      downloadService.dispose();
    });

    test('does not queue played episodes and clears flag on failure or cancellation', () async {
      final epPlayed = _makeEpisode(
        'e_played',
        'p1',
        played: true,
        downloadState: DownloadState.downloading,
      )
        ..downloadTaskId = 'task-played'
        ..filepath = 'Podcast_p1'
        ..filename = 'played.mp3'
        ..queueAfterDownload = true;

      final epFailed = _makeEpisode(
        'e_failed',
        'p1',
        downloadState: DownloadState.downloading,
      )
        ..downloadTaskId = 'task-failed'
        ..queueAfterDownload = true;

      final epCancelled = _makeEpisode(
        'e_cancelled',
        'p1',
        downloadState: DownloadState.downloading,
      )
        ..downloadTaskId = 'task-cancelled'
        ..queueAfterDownload = true;

      final repo = _FakeRepository(
        episodesByTaskId: {
          'task-played': epPlayed,
          'task-failed': epFailed,
          'task-cancelled': epCancelled,
        },
      );
      final manager = _FakeDownloadManager();
      final queued = <Episode>[];

      final downloadService = MobileDownloadService(
        repository: repo,
        downloadManager: manager,
        podcastService: _FakePodcastService(),
        onAutoDownloadComplete: (episode) async {
          queued.add(episode);
        },
      );

      manager.controller.add(DownloadProgress('task-played', 100, DownloadState.downloaded));
      manager.controller.add(DownloadProgress('task-failed', 0, DownloadState.failed));
      manager.controller.add(DownloadProgress('task-cancelled', 0, DownloadState.cancelled));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queued, isEmpty);
      expect(epPlayed.queueAfterDownload, false);
      expect(epFailed.queueAfterDownload, false);
      expect(epCancelled.queueAfterDownload, false);

      downloadService.dispose();
    });
  });
}
