// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/persistable.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/repository/sembast/sembast_repository.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/audio/default_audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:anytime/state/persistent_state.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../mocks/mock_path_provider.dart';
import '../mocks/mock_settings_service.dart';

class _TestAudioHandler extends BaseAudioHandler {
  int playMediaItemCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;

  @override
  Future<void> updateQueue(List<MediaItem> queue) async {
    this.queue.add(queue);
  }

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    playMediaItemCalls++;
    this.mediaItem.add(mediaItem);
    playbackState.add(playbackState.value.copyWith(
      playing: true,
      processingState: AudioProcessingState.ready,
      updatePosition: Duration(milliseconds: mediaItem.extras?['position'] as int? ?? 0),
    ));
  }

  @override
  Future<void> play() async {
    playCalls++;
    playbackState.add(playbackState.value.copyWith(
      playing: true,
      processingState: AudioProcessingState.ready,
    ));
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.ready,
    ));
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.idle,
    ));
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    return null;
  }
}

class _FakeRepository implements Repository {
  final Map<String, Episode> episodesByGuid = <String, Episode>{};
  final Map<int, Episode> episodesById = <int, Episode>{};
  final Map<String, Podcast> podcastsByGuid = <String, Podcast>{};
  final List<Episode> downloads;
  final StreamController<EpisodeState> _episodeController = StreamController<EpisodeState>.broadcast(sync: true);
  final StreamController<Podcast> _podcastController = StreamController<Podcast>.broadcast(sync: true);

  _FakeRepository({
    List<Episode>? episodes,
    List<Episode>? downloads,
    List<Podcast>? podcasts,
  }) : downloads = downloads ?? <Episode>[] {
    for (final ep in episodes ?? const <Episode>[]) {
      _indexEpisode(ep);
    }
    for (final ep in this.downloads) {
      _indexEpisode(ep);
    }
    for (final pod in podcasts ?? const <Podcast>[]) {
      if (pod.guid != null) {
        podcastsByGuid[pod.guid!] = pod;
      }
    }
  }

  void _indexEpisode(Episode ep) {
    episodesByGuid[ep.guid] = ep;
    if (ep.id != null) {
      episodesById[ep.id!] = ep;
    }
  }

  @override
  Stream<EpisodeState> get episodeListener => _episodeController.stream;

  @override
  Stream<Podcast> get podcastListener => _podcastController.stream;

  @override
  Future<List<Podcast>> subscriptions() async => podcastsByGuid.values.toList();

  @override
  Future<Podcast> savePodcast(Podcast podcast, {bool withEpisodes = true}) async {
    if (podcast.guid != null) {
      podcastsByGuid[podcast.guid!] = podcast;
    }
    _podcastController.add(podcast);
    return podcast;
  }

  @override
  Future<List<Episode>> findDownloads() async => List<Episode>.from(downloads);

  @override
  Future<List<Episode>> findAllEpisodes() async => episodesByGuid.values.toList();

  @override
  Future<Episode?> findEpisodeById(int? id) async => id == null ? null : episodesById[id];

  @override
  Future<Podcast?> findPodcastByGuid(String guid, {bool withEpisodes = true}) async => podcastsByGuid[guid];

  @override
  Future<Episode?> findEpisodeByGuid(String guid) async => episodesByGuid[guid];

  @override
  Future<List<Episode>> findEpisodesByPodcastGuid(
    String pguid, {
    PodcastEpisodeFilter filter = PodcastEpisodeFilter.none,
    PodcastEpisodeSort sort = PodcastEpisodeSort.none,
  }) async {
    var list = episodesByGuid.values.where((e) => e.pguid == pguid).toList();
    if (filter == PodcastEpisodeFilter.notPlayed) {
      list = list.where((e) => !e.played).toList();
    } else if (filter == PodcastEpisodeFilter.played) {
      list = list.where((e) => e.played).toList();
    } else if (filter == PodcastEpisodeFilter.started) {
      list = list.where((e) => e.position > 0).toList();
    }

    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    list.sort((a, b) {
      final dateA = a.publicationDate ?? epoch;
      final dateB = b.publicationDate ?? epoch;
      switch (sort) {
        case PodcastEpisodeSort.earliestFirst:
          return dateA.compareTo(dateB);
        case PodcastEpisodeSort.alphabeticalAscending:
          return (a.title ?? '').compareTo(b.title ?? '');
        case PodcastEpisodeSort.alphabeticalDescending:
          return (b.title ?? '').compareTo(a.title ?? '');
        case PodcastEpisodeSort.latestFirst:
        case PodcastEpisodeSort.none:
          return dateB.compareTo(dateA);
      }
    });

    return list;
  }

  @override
  Future<Episode?> findNextUnplayedEpisode(Podcast podcast) async {
    if (podcast.guid == null) {
      return null;
    }
    final list = await findEpisodesByPodcastGuid(
      podcast.guid!,
      filter: PodcastEpisodeFilter.notPlayed,
      sort: PodcastEpisodeSort.earliestFirst,
    );
    return list.isEmpty ? null : list.first;
  }

  @override
  Future<Episode?> findLatestPlayableEpisode(Podcast podcast) async {
    if (podcast.guid == null) {
      return null;
    }
    final list = await findEpisodesByPodcastGuid(
      podcast.guid!,
      filter: PodcastEpisodeFilter.none,
      sort: PodcastEpisodeSort.latestFirst,
    );
    return list.isEmpty ? null : list.first;
  }

  @override
  Future<Episode> saveEpisode(Episode episode, [bool updateIfSame = false]) async {
    _indexEpisode(episode);
    _episodeController.add(EpisodeUpdateState(episode));
    return episode;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePodcastService implements PodcastService {
  @override
  final _FakeRepository repository;
  List<Episode> savedQueue;

  _FakePodcastService({
    required this.repository,
    List<Episode>? initialQueue,
  }) : savedQueue = List<Episode>.from(initialQueue ?? const <Episode>[]);

  @override
  Stream<EpisodeState> get episodeListener => repository.episodeListener;

  @override
  Future<List<Episode>> loadQueue() async => List<Episode>.from(savedQueue);

  @override
  Future<void> saveQueue(List<Episode> episodes) async {
    savedQueue = List<Episode>.from(episodes);
  }

  @override
  Future<void> deleteDownload(Episode episode) async {
    episode.downloadState = DownloadState.none;
    episode.downloadPercentage = 0;
    episode.queueAfterDownload = false;
    await repository.saveEpisode(episode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadService implements DownloadService {
  @override
  Future<bool> downloadEpisode(Episode episode) async => true;

  @override
  void dispose() {}
}

Episode _ep(
  String guid, {
  int? id,
  String? pguid = 'pod-1',
  String? podcast = 'Pod One',
  String? title,
  String? imageUrl = 'https://example.com/art.png',
  String? thumbImageUrl,
  DateTime? publicationDate,
  int duration = 600,
  int position = 0,
  bool played = false,
  DownloadState downloadState = DownloadState.none,
}) {
  return Episode(
    id: id,
    guid: guid,
    pguid: pguid,
    podcast: podcast,
    title: title ?? 'Episode $guid',
    description: 'Description for $guid',
    imageUrl: imageUrl,
    thumbImageUrl: thumbImageUrl,
    contentUrl: 'https://example.com/$guid.mp3',
    filepath: '/tmp',
    filename: '$guid.mp3',
    publicationDate: publicationDate ?? DateTime(2026, 1, 1),
    duration: duration,
    position: position,
    played: played,
    downloadState: downloadState,
    downloadPercentage: downloadState == DownloadState.downloaded ? 100 : 0,
  );
}

Podcast _pod(
  String? guid,
  String title, {
  bool favourite = false,
  PodcastEpisodeSort sort = PodcastEpisodeSort.none,
  String? imageUrl = 'https://example.com/pod.png',
}) {
  return Podcast(
    guid: guid,
    url: 'https://example.com/$guid/feed.xml',
    link: 'https://example.com/$guid',
    title: title,
    imageUrl: imageUrl,
    favourite: favourite,
    sort: sort,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void deleteStateFile() {
    final stateFile = File(p.join(Directory.systemTemp.path, 'state.json'));
    if (stateFile.existsSync()) {
      stateFile.deleteSync();
    }
  }

  setUp(() {
    PathProviderPlatform.instance = MockPathProvder();
    deleteStateFile();
  });

  tearDown(() {
    deleteStateFile();
  });

  group('Android Auto browse tree & playback in DefaultAudioPlayerService', () {
    test('root browse returns Queue and Subscriptions folders', () async {
      final repository = _FakeRepository();
      final podcastService = _FakePodcastService(repository: repository);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final items = await service.getBrowseChildren(AudioService.browsableRootId);
      expect(items.length, 2);
      expect(items[0].id, DefaultAudioPlayerService.browseQueueId);
      expect(items[0].title, 'Queue');
      expect(items[0].playable, isFalse);
      expect(items[1].id, DefaultAudioPlayerService.browseSubscriptionsId);
      expect(items[1].title, 'Subscriptions');
      expect(items[1].playable, isFalse);
    });

    test('queue browse returns current episode first, deduplicated queue, completion extras, and null art safety',
        () async {
      final epPlaying = _ep(
        'ep-playing',
        title: 'Currently Playing',
        imageUrl: null,
        duration: 1000,
        position: 250000,
      );
      final epQueued1 = _ep(
        'ep-q1',
        title: 'Queued Fresh',
        publicationDate: DateTime(2026, 2, 2),
        duration: 500,
        position: 0,
      );
      final epQueued2 = _ep(
        'ep-q2',
        title: 'Queued Partial',
        publicationDate: DateTime(2026, 2, 1),
        duration: 100,
        position: 50000,
      );

      final repository = _FakeRepository(episodes: [epPlaying, epQueued1, epQueued2]);
      final podcastService = _FakePodcastService(
        repository: repository,
        initialQueue: [epQueued1, epQueued2],
      );
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: epPlaying);

      final queueItems = await service.getBrowseChildren(DefaultAudioPlayerService.browseQueueId);
      expect(
        queueItems.map((e) => e.id).toList(),
        ['episode:ep-playing', 'episode:ep-q1', 'episode:ep-q2'],
      );
      expect(queueItems[0].artUri, isNull);
      expect(queueItems[0].extras?['android.media.extra.PLAYBACK_STATUS'], 1);
      expect(queueItems[0].extras?['androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE'], closeTo(0.25, 0.001));
      expect(queueItems[1].extras?['android.media.extra.PLAYBACK_STATUS'], 0);
      expect(queueItems[1].extras?.containsKey('androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE'), isFalse);
      expect(queueItems[2].extras?['android.media.extra.PLAYBACK_STATUS'], 1);
      expect(queueItems[2].extras?['androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE'], closeTo(0.5, 0.001));
    });

    test('subscriptions browse pins favourites first alphabetically and skips missing guids', () async {
      final pods = [
        _pod('z-nonfav', 'Zebra Pod'),
        _pod('b-fav', 'Beta Fav', favourite: true),
        _pod('a-nonfav', 'Alpha Pod'),
        _pod('a-fav', 'Alpha Fav', favourite: true),
        _pod(null, 'No Guid Pod'),
        _pod('', 'Empty Guid Pod'),
      ];
      final repository = _FakeRepository(podcasts: pods);
      final podcastService = _FakePodcastService(repository: repository);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final subItems = await service.getBrowseChildren(DefaultAudioPlayerService.browseSubscriptionsId);
      expect(
        subItems.map((e) => e.id).toList(),
        ['podcast:a-fav', 'podcast:b-fav', 'podcast:a-nonfav', 'podcast:z-nonfav'],
      );
      expect(subItems.every((e) => e.playable == false), isTrue);
    });

    test('podcast browse returns unplayed episodes sorted, falls back to played and podcast art, and caps at 50',
        () async {
      final podcast = _pod(
        'pod-sort',
        'Sorted Pod',
        sort: PodcastEpisodeSort.earliestFirst,
        imageUrl: 'https://example.com/pod-art.png',
      );
      final unplayedOld = _ep(
        'old',
        pguid: 'pod-sort',
        podcast: 'Sorted Pod',
        imageUrl: null,
        publicationDate: DateTime(2026, 1, 1),
      );
      final unplayedNew = _ep(
        'new',
        pguid: 'pod-sort',
        podcast: 'Sorted Pod',
        imageUrl: 'https://example.com/ep-new.png',
        publicationDate: DateTime(2026, 1, 10),
      );
      final playedEp = _ep(
        'played',
        pguid: 'pod-sort',
        podcast: 'Sorted Pod',
        played: true,
        publicationDate: DateTime(2026, 1, 5),
      );

      final playedOnlyPod = _pod('pod-played-only', 'All Played Pod');
      final allPlayedEp = _ep(
        'done',
        pguid: 'pod-played-only',
        podcast: 'All Played Pod',
        played: true,
      );

      final bigPod = _pod('pod-big', 'Big Pod');
      final bigEpisodes = List.generate(
        60,
        (i) => _ep(
          'big-$i',
          pguid: 'pod-big',
          podcast: 'Big Pod',
          publicationDate: DateTime(2026, 1, 1).add(Duration(days: i)),
        ),
      );

      final repository = _FakeRepository(
        podcasts: [podcast, playedOnlyPod, bigPod],
        episodes: [unplayedNew, unplayedOld, playedEp, allPlayedEp, ...bigEpisodes],
      );
      final podcastService = _FakePodcastService(repository: repository);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final sortedItems = await service.getBrowseChildren('podcast:pod-sort');
      expect(sortedItems.map((e) => e.id).toList(), ['episode:old', 'episode:new']);
      expect(sortedItems[0].artUri, Uri.parse('https://example.com/pod-art.png'));
      expect(sortedItems[1].artUri, Uri.parse('https://example.com/ep-new.png'));

      final fallbackItems = await service.getBrowseChildren('podcast:pod-played-only');
      expect(fallbackItems.map((e) => e.id).toList(), ['episode:done']);
      expect(fallbackItems[0].extras?['android.media.extra.PLAYBACK_STATUS'], 2);

      final cappedItems = await service.getBrowseChildren('podcast:pod-big');
      expect(cappedItems.length, DefaultAudioPlayerService.maxBrowseItems);
    });

    test('recent browse returns current episode, else first queued, else empty', () async {
      final ep1 = _ep('ep-1', publicationDate: DateTime(2026, 2, 1));
      final ep2 = _ep('ep-2', publicationDate: DateTime(2026, 1, 1));
      final repository = _FakeRepository(episodes: [ep1, ep2]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final fromQueue = await service.getBrowseChildren(AudioService.recentRootId);
      expect(fromQueue.map((e) => e.id).toList(), ['episode:ep-1']);

      await service.playEpisode(episode: ep2);
      final fromCurrent = await service.getBrowseChildren(AudioService.recentRootId);
      expect(fromCurrent.map((e) => e.id).toList(), ['episode:ep-2']);

      final emptyRepo = _FakeRepository();
      final emptyService = DefaultAudioPlayerService(
        repository: emptyRepo,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: emptyRepo),
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );
      expect(await emptyService.getBrowseChildren(AudioService.recentRootId), isEmpty);
    });

    test('playFromMediaId handles queued, paused current, playing current, unqueued, and podcast nodes', () async {
      final podcast = _pod('pod-1', 'Pod One');
      final ep1 = _ep('ep-1', pguid: 'pod-1', publicationDate: DateTime(2026, 3, 1));
      final ep2 = _ep('ep-2', pguid: 'pod-1', publicationDate: DateTime(2026, 2, 1));
      final epUnqueued = _ep('ep-unqueued', pguid: 'pod-1', publicationDate: DateTime(2026, 1, 1));

      final repository = _FakeRepository(
        podcasts: [podcast],
        episodes: [ep1, ep2, epUnqueued],
      );
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;

      // Play queued episode ep-2 (remains in place in queue; active index is 1)
      await service.playFromMediaId('episode:ep-2');
      expect(service.nowPlaying?.guid, 'ep-2');
      expect(audioHandler.playMediaItemCalls, 1);
      expect(audioHandler.mediaItem.value?.id, 'episode:ep-2');
      expect(audioHandler.queue.value.map((e) => e.id).toList(), ['episode:ep-1', 'episode:ep-2']);
      expect(service.currentBrowseQueueIndex, 1);

      // Tapping currently playing episode does not restart playback
      await service.playFromMediaId('episode:ep-2');
      expect(audioHandler.playMediaItemCalls, 1);
      expect(audioHandler.playCalls, 0);

      // Pause then tap current episode resumes without restarting
      await audioHandler.pause();
      await service.playFromMediaId('episode:ep-2');
      expect(audioHandler.playMediaItemCalls, 1);
      expect(audioHandler.playCalls, 1);

      // Play unqueued episode directly from repository (prepended at index 0)
      await service.playFromMediaId('episode:ep-unqueued');
      expect(service.nowPlaying?.guid, 'ep-unqueued');
      expect(audioHandler.playMediaItemCalls, 2);
      expect(service.currentBrowseQueueIndex, 0);
      expect(
        audioHandler.queue.value.map((e) => e.id).toList(),
        ['episode:ep-unqueued', 'episode:ep-1', 'episode:ep-2'],
      );

      // Play podcast mediaId selects next unplayed episode (earliest first -> ep-unqueued already active, or ep-1/ep-2)
      // Since ep-unqueued is current, mark ep-unqueued and ep-2 played so ep-1 is the next unplayed.
      epUnqueued.played = true;
      ep2.played = true;
      await service.playFromMediaId('podcast:pod-1');
      expect(service.nowPlaying?.guid, 'ep-1');
      expect(audioHandler.playMediaItemCalls, 3);
    });

    test('skipToQueueItem switches playback to tapped queue index and syncs handler queue', () async {
      final ep1 = _ep('ep-1', publicationDate: DateTime(2026, 2, 1));
      final ep2 = _ep('ep-2', publicationDate: DateTime(2026, 1, 1));
      final repository = _FakeRepository(episodes: [ep1, ep2]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.skipToQueueItem(1);

      expect(service.nowPlaying?.guid, 'ep-2');
      expect(audioHandler.queue.value.map((e) => e.id).toList(), ['episode:ep-1', 'episode:ep-2']);
      expect(service.currentBrowseQueueIndex, 1);
    });

    test('playFromIdle restores cold paused state from PersistentState or starts first queued episode', () async {
      final coldEp = _ep('ep-cold', id: 42, position: 1000);
      final queuedEp = _ep('ep-q', id: 43);

      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: 42,
        position: 95000,
        state: LastState.paused,
      ));

      final repoCold = _FakeRepository(episodes: [coldEp, queuedEp]);
      final handlerCold = _TestAudioHandler();
      final serviceCold = DefaultAudioPlayerService(
        repository: repoCold,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repoCold, initialQueue: [queuedEp]),
        downloadService: _FakeDownloadService(),
        audioHandler: handlerCold,
      );

      // Cold browse lists restored paused episode at front of queue without wiping state
      final browseQueue = await serviceCold.getBrowseChildren(DefaultAudioPlayerService.browseQueueId);
      expect(browseQueue.map((e) => e.id).toList(), ['episode:ep-cold', 'episode:ep-q']);

      await serviceCold.playFromIdle();
      expect(serviceCold.nowPlaying?.guid, 'ep-cold');
      expect(serviceCold.nowPlaying?.position, 95000);
      expect(handlerCold.playMediaItemCalls, 1);

      // Without persisted state, playFromIdle starts first queued episode
      deleteStateFile();
      final repoQueue = _FakeRepository(episodes: [queuedEp]);
      final handlerQueue = _TestAudioHandler();
      final serviceQueue = DefaultAudioPlayerService(
        repository: repoQueue,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repoQueue, initialQueue: [queuedEp]),
        downloadService: _FakeDownloadService(),
        audioHandler: handlerQueue,
      );

      await serviceQueue.playFromIdle();
      expect(serviceQueue.nowPlaying?.guid, 'ep-q');
      expect(handlerQueue.playMediaItemCalls, 1);
    });

    test('searchBrowseMediaItems and playFromSearch prioritize queue, deduplicate, and handle empty queries', () async {
      final podScience = _pod('pod-sci', 'Science Weekly');
      final podHistory = _pod('pod-hist', 'History Hour');
      final epQueued = _ep('q-sci', pguid: 'pod-hist', podcast: 'History Hour', title: 'Science in Rome');
      final epPodUnplayed = _ep(
        'sci-unplayed',
        pguid: 'pod-sci',
        podcast: 'Science Weekly',
        title: 'Quantum Update',
        publicationDate: DateTime(2026, 2, 1),
      );
      final epOtherUnplayed = _ep(
        'other-unplayed',
        pguid: 'pod-hist',
        podcast: 'History Hour',
        title: 'Deep Science Dive',
      );
      final epOtherPlayed = _ep(
        'other-played',
        pguid: 'pod-hist',
        podcast: 'History Hour',
        title: 'Old Science Special',
        played: true,
      );

      final repository = _FakeRepository(
        podcasts: [podScience, podHistory],
        episodes: [epQueued, epPodUnplayed, epOtherUnplayed, epOtherPlayed],
      );
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository, initialQueue: [epQueued]),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      final matches = await service.searchBrowseMediaItems('science');
      expect(
        matches.map((e) => e.id).toList(),
        [
          'episode:q-sci',
          'episode:sci-unplayed',
          'episode:other-unplayed',
          'episode:other-played',
        ],
      );

      // Empty query returns queue; playFromSearch('') falls back to playFromIdle()
      final emptyMatches = await service.searchBrowseMediaItems('   ');
      expect(emptyMatches.map((e) => e.id).toList(), ['episode:q-sci']);

      await service.playFromSearch('   ');
      expect(service.nowPlaying?.guid, 'q-sci');
      expect(audioHandler.playMediaItemCalls, 1);

      await service.playFromSearch('quantum');
      expect(service.nowPlaying?.guid, 'sci-unplayed');
      expect(audioHandler.playMediaItemCalls, 2);
    });

    test('subscribeToBrowseChildren emits non-null {} on queue, episode, and podcast updates without initial emission',
        () async {
      final podcast = _pod('pod-sub', 'Subscribed Pod');
      final ep = _ep('ep-sub', pguid: 'pod-sub', podcast: 'Subscribed Pod');
      final repository = _FakeRepository(podcasts: [podcast], episodes: [ep]);
      final podcastService = _FakePodcastService(repository: repository);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;

      final queueEvents = <Map<String, dynamic>>[];
      final recentEvents = <Map<String, dynamic>>[];
      final subsEvents = <Map<String, dynamic>>[];
      final podEvents = <Map<String, dynamic>>[];

      final s1 = service.subscribeToBrowseChildren(DefaultAudioPlayerService.browseQueueId).listen(queueEvents.add);
      final s2 = service.subscribeToBrowseChildren(AudioService.recentRootId).listen(recentEvents.add);
      final s3 =
          service.subscribeToBrowseChildren(DefaultAudioPlayerService.browseSubscriptionsId).listen(subsEvents.add);
      final s4 = service.subscribeToBrowseChildren('podcast:pod-sub').listen(podEvents.add);

      await Future<void>.delayed(Duration.zero);
      expect(queueEvents, isEmpty);
      expect(recentEvents, isEmpty);
      expect(subsEvents, isEmpty);
      expect(podEvents, isEmpty);

      await service.addUpNextEpisode(ep);
      await repository.savePodcast(podcast);
      await repository.saveEpisode(ep..played = true);
      await Future<void>.delayed(Duration.zero);

      expect(queueEvents, isNotEmpty);
      expect(recentEvents, isNotEmpty);
      expect(subsEvents, isNotEmpty);
      expect(podEvents, isNotEmpty);
      expect(queueEvents.every((e) => e.isEmpty), isTrue);
      expect(subsEvents.every((e) => e.isEmpty), isTrue);
      expect(podEvents.every((e) => e.isEmpty), isTrue);

      await s1.cancel();
      await s2.cancel();
      await s3.cancel();
      await s4.cancel();
    });

    test('getBrowseMediaItem resolves folders, podcasts, episodes with fallback art, and duration==0 partial status',
        () async {
      final podcast = _pod('pod-1', 'Pod One', imageUrl: 'https://example.com/pod-fallback.png');
      final ep = _ep(
        'ep-1',
        pguid: 'pod-1',
        podcast: 'Pod One',
        imageUrl: null,
        duration: 0,
        position: 30000,
      );
      final repository = _FakeRepository(podcasts: [podcast], episodes: [ep]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final qItem = await service.getBrowseMediaItem(DefaultAudioPlayerService.browseQueueId);
      final sItem = await service.getBrowseMediaItem(DefaultAudioPlayerService.browseSubscriptionsId);
      final pItem = await service.getBrowseMediaItem('podcast:pod-1');
      final eItem = await service.getBrowseMediaItem('episode:ep-1');
      final missingItem = await service.getBrowseMediaItem('episode:does-not-exist');

      expect(qItem?.title, 'Queue');
      expect(sItem?.title, 'Subscriptions');
      expect(pItem?.title, 'Pod One');
      expect(eItem?.title, 'Episode ep-1');
      expect(eItem?.artUri, Uri.parse('https://example.com/pod-fallback.png'));
      expect(eItem?.extras?['android.media.extra.PLAYBACK_STATUS'], 1);
      expect(eItem?.extras?.containsKey('androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE'), isFalse);
      expect(missingItem, isNull);
    });

    test('cold resume, suspend, and persistPausedState preserve saved position and ignore played cold episodes',
        () async {
      final coldEp = _ep('ep-cold', id: 77, position: 0);
      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: 77,
        position: 84000,
        state: LastState.paused,
      ));

      final repository = _FakeRepository(episodes: [coldEp]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      // Concurrent cold browse & resume() must preserve PersistentState and position
      final results = await Future.wait([
        service.getBrowseChildren(AudioService.recentRootId),
        service.getBrowseChildren(DefaultAudioPlayerService.browseQueueId),
      ]);
      expect(results[0].single.id, 'episode:ep-cold');
      expect(results[1].single.id, 'episode:ep-cold');

      final resumed = await service.resume();
      expect(resumed?.guid, 'ep-cold');
      expect(resumed?.position, 84000);

      await service.suspend();
      await service.persistPausedState();

      final persisted = await PersistentState.fetchState();
      expect(persisted.state, LastState.paused);
      expect(persisted.episodeId, 77);
      expect(persisted.position, 84000);

      // Played cold episode is skipped and clears stale state.json
      final playedEp = _ep('ep-played-cold', id: 78, played: true);
      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: 78,
        position: 50000,
        state: LastState.paused,
      ));
      final repoPlayed = _FakeRepository(episodes: [playedEp]);
      final servicePlayed = DefaultAudioPlayerService(
        repository: repoPlayed,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repoPlayed),
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      expect(await servicePlayed.getBrowseChildren(DefaultAudioPlayerService.browseQueueId), isEmpty);
      expect((await PersistentState.fetchState()).state, LastState.none);
    });

    test('suspend while playing persists position to repository and PersistentState unless played', () async {
      final ep = _ep('ep-suspend-play', id: 91, duration: 1000, position: 0);
      final repository = _FakeRepository(episodes: [ep]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      await service.playingState.firstWhere((s) => s == AudioState.playing);

      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.ready,
        speed: 0,
        updatePosition: const Duration(milliseconds: 540000),
      ));

      await service.suspend();

      expect((await repository.findEpisodeByGuid('ep-suspend-play'))?.position, 540000);
      expect(service.nowPlaying?.position, 540000);
      final persisted = await PersistentState.fetchState();
      expect(persisted.state, LastState.paused);
      expect(persisted.episodeId, 91);
      expect(persisted.position, 540000);

      // Played episodes must not have their reset position overwritten on suspend
      deleteStateFile();
      ep.played = true;
      ep.position = 0;
      await repository.saveEpisode(ep);

      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(milliseconds: 590000),
      ));

      await service.suspend();

      expect((await repository.findEpisodeByGuid('ep-suspend-play'))?.position, 0);
      expect((await PersistentState.fetchState()).state, LastState.none);
    });

    test('cold restore preserves non-zero repository position when PersistentState has position 0', () async {
      final coldEp = _ep('ep-zero-state', id: 92, position: 320000);
      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: 92,
        position: 0,
        state: LastState.paused,
      ));

      final repository = _FakeRepository(episodes: [coldEp]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      final resumed = await service.resume();
      expect(resumed?.guid, 'ep-zero-state');
      expect(resumed?.position, 320000);
    });

    test('stop() preserves played status and zero position when episode was already marked played', () async {
      final ep = _ep('ep-stop-played', id: 93, duration: 1000, position: 0);
      final repository = _FakeRepository(episodes: [ep]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(milliseconds: 180000),
      ));

      ep.played = true;
      ep.position = 0;
      await repository.saveEpisode(ep);

      await service.stop();

      final stored = await repository.findEpisodeByGuid('ep-stop-played');
      expect(stored?.played, isTrue);
      expect(stored?.position, 0);
    });

    test('persistPausedState writes explicit positionMs when unplayed and skips when played', () async {
      final ep = _ep('ep-persist-explicit', id: 94, duration: 1000, position: 0);
      final repository = _FakeRepository(episodes: [ep]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);

      await service.persistPausedState(positionMs: 245000);
      final persisted = await PersistentState.fetchState();
      expect(persisted.state, LastState.paused);
      expect(persisted.position, 245000);

      deleteStateFile();
      ep.played = true;
      await repository.saveEpisode(ep);

      await service.persistPausedState(positionMs: 250000);
      expect((await PersistentState.fetchState()).state, LastState.none);
    });

    test('syncSavedPosition, stop(), and error-state playFromMediaId keep position and playback consistent', () async {
      final ep = _ep(
        'ep-sync',
        id: 88,
        duration: 1000,
        position: 0,
        downloadState: DownloadState.downloaded,
      );
      final repository = _FakeRepository(episodes: [ep], downloads: [ep]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);

      final queueEvents = <Map<String, dynamic>>[];
      final sub = service.subscribeToBrowseChildren(DefaultAudioPlayerService.browseQueueId).listen(queueEvents.add);

      service.syncSavedPosition('ep-sync', 250000);
      await Future<void>.delayed(Duration.zero);

      expect(service.nowPlaying?.position, 250000);
      expect(queueEvents, isNotEmpty);
      expect(
        audioHandler.queue.value.single.extras?['androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE'],
        closeTo(0.25, 0.001),
      );

      // Error state triggers reload via playMediaItem instead of bare play()
      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: false,
        processingState: AudioProcessingState.error,
      ));
      await service.playFromMediaId('episode:ep-sync');
      expect(audioHandler.playMediaItemCalls, 2);

      // stop() persists active handler position while keeping downloaded episode in queue
      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.ready,
        speed: 0,
        updatePosition: const Duration(milliseconds: 420000),
      ));
      await service.stop();
      expect(podcastService.savedQueue.single.guid, 'ep-sync');
      expect(podcastService.savedQueue.single.position, 420000);

      await sub.cancel();
    });

    test('moveUpNextEpisode and sortUpNext update currentBrowseQueueIndex and audioHandler queue', () async {
      final podA = _pod('pod-a', 'Alpha Pod');
      final podB = _pod('pod-b', 'Beta Pod');
      final ep1 = _ep(
        'ep-1',
        pguid: 'pod-a',
        podcast: 'Alpha Pod',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
      );
      final ep2 = _ep(
        'ep-2',
        pguid: 'pod-b',
        podcast: 'Beta Pod',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
      );
      final ep3 = _ep(
        'ep-3',
        pguid: 'pod-a',
        podcast: 'Alpha Pod',
        publicationDate: DateTime(2026, 1, 1),
        downloadState: DownloadState.downloaded,
      );
      final repository = _FakeRepository(
        episodes: [ep1, ep2, ep3],
        downloads: [ep1, ep2, ep3],
        podcasts: [podA, podB],
      );
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2, ep3]);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep1);
      expect(service.currentBrowseQueueIndex, 0);

      await service.moveUpNextEpisode(ep1, 0, 2);
      expect(service.currentBrowseQueueIndex, 2);
      expect(
        audioHandler.queue.value.map((e) => e.id).toList(),
        ['episode:ep-2', 'episode:ep-3', 'episode:ep-1'],
      );

      // Sort byPodcast: Alpha Pod (oldest ep-3, then ep-1), then Beta Pod (ep-2) -> ep-1 is index 1
      await service.sortUpNext(QueueSortOrder.byPodcast);
      expect(service.currentBrowseQueueIndex, 1);
      expect(
        audioHandler.queue.value.map((e) => e.id).toList(),
        ['episode:ep-3', 'episode:ep-1', 'episode:ep-2'],
      );
    });
  });

  group('SembastRepository.findEpisodeById null-safety', () {
    late SembastRepository repository;
    const dbName = 'android_auto_test.db';

    setUp(() {
      PathProviderPlatform.instance = MockPathProvder();
      repository = SembastRepository(cleanup: false, databaseName: dbName);
    });

    tearDown(() async {
      await repository.close();
      final dbFile = File(p.join(Directory.systemTemp.path, dbName));
      if (dbFile.existsSync()) {
        dbFile.deleteSync();
      }
    });

    test('returns null for null or non-existent episode ID', () async {
      expect(await repository.findEpisodeById(null), isNull);
      expect(await repository.findEpisodeById(999999), isNull);
    });
  });
}
