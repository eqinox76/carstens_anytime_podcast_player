// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:anytime/bloc/podcast/episode_bloc.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/entities/sleep.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/audio/default_audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../mocks/mock_path_provider.dart';
import '../mocks/mock_settings_service.dart';

class _TestAudioHandler extends BaseAudioHandler {
  final List<String> customActions = <String>[];

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    this.mediaItem.add(mediaItem);
    playbackState.add(playbackState.value.copyWith(
      playing: true,
      processingState: AudioProcessingState.ready,
    ));
  }

  @override
  Future<void> play() async {
    playbackState.add(playbackState.value.copyWith(
      playing: true,
      processingState: AudioProcessingState.ready,
    ));
  }

  @override
  Future<void> stop() async {
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.idle,
    ));
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    customActions.add(name);
    if (name == 'sleep') {
      playbackState.add(playbackState.value.copyWith(
        playing: false,
        processingState: AudioProcessingState.ready,
      ));
    }
    return null;
  }

  void completePlayback() {
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.completed,
    ));
  }
}

class _FakeRepository implements Repository {
  final Map<String, Episode> episodesByGuid = <String, Episode>{};
  final Map<String, Podcast> podcastsByGuid = <String, Podcast>{};
  final List<Episode> downloads;
  final StreamController<EpisodeState> _episodeController = StreamController<EpisodeState>.broadcast(sync: true);

  _FakeRepository({
    List<Episode>? episodes,
    List<Episode>? downloads,
    List<Podcast>? podcasts,
  }) : downloads = downloads ?? <Episode>[] {
    for (final ep in episodes ?? const <Episode>[]) {
      episodesByGuid[ep.guid] = ep;
    }
    for (final ep in this.downloads) {
      episodesByGuid[ep.guid] = ep;
    }
    for (final pod in podcasts ?? const <Podcast>[]) {
      podcastsByGuid[pod.guid!] = pod;
    }
  }

  @override
  Stream<EpisodeState> get episodeListener => _episodeController.stream;

  @override
  Future<List<Episode>> findDownloads() async => List<Episode>.from(downloads);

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
    return episodesByGuid.values.where((e) => e.pguid == pguid).toList();
  }

  @override
  Future<Episode> saveEpisode(Episode episode, [bool updateIfSame = false]) async {
    episodesByGuid[episode.guid] = episode;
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
  final List<Episode> deletedDownloads = <Episode>[];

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
    deletedDownloads.add(episode);
    episode.downloadState = DownloadState.none;
    episode.downloadPercentage = 0;
    episode.queueAfterDownload = false;
    await repository.saveEpisode(episode);
  }

  @override
  Future<void> toggleEpisodePlayed(Episode episode) async {
    episode.played = !episode.played;
    episode.position = 0;
    await repository.saveEpisode(episode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadService implements DownloadService {
  final List<Episode> downloadedCalls = <Episode>[];
  bool shouldSucceed;

  _FakeDownloadService({this.shouldSucceed = true});

  @override
  Future<bool> downloadEpisode(Episode episode) async {
    downloadedCalls.add(episode);
    if (shouldSucceed) {
      episode.downloadState = DownloadState.downloading;
    }
    return shouldSucceed;
  }

  @override
  void dispose() {}
}

Episode _ep(
  String guid, {
  String podcast = 'Test Pod',
  DateTime? publicationDate,
  DownloadState downloadState = DownloadState.none,
  int downloadPercentage = 0,
  bool played = false,
  bool queueAfterDownload = false,
}) {
  return Episode(
    guid: guid,
    pguid: 'p-$podcast',
    podcast: podcast,
    title: 'Episode $guid',
    description: '',
    imageUrl: 'https://example.com/art.png',
    contentUrl: 'https://example.com/$guid.mp3',
    filepath: '/tmp',
    filename: '$guid.mp3',
    publicationDate: publicationDate ?? DateTime(2026, 1, 1),
    downloadState: downloadState,
    downloadPercentage: downloadPercentage,
    played: played,
    queueAfterDownload: queueAfterDownload,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PathProviderPlatform.instance = MockPathProvder();
  });

  group('Unified Queue & Downloads in DefaultAudioPlayerService', () {
    test('startup reconciliation adopts unplayed downloads into queue and deletes played downloads', () async {
      final unplayedDownload = _ep(
        'dl-unplayed',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final playedDownload = _ep(
        'dl-played',
        publicationDate: DateTime(2026, 1, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
        played: true,
      );
      final alreadyQueued = _ep(
        'queued-1',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );

      final repository = _FakeRepository(
        episodes: [alreadyQueued],
        downloads: [unplayedDownload, playedDownload, alreadyQueued],
      );
      final podcastService = _FakePodcastService(
        repository: repository,
        initialQueue: [alreadyQueued],
      );
      final downloadService = _FakeDownloadService();
      final audioHandler = _TestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: downloadService,
        audioHandler: audioHandler,
      );

      final state = await service.queueState.first;
      expect(state.queue.map((e) => e.guid).toList(), ['queued-1', 'dl-unplayed']);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['queued-1', 'dl-unplayed']);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['dl-played']);
    });

    test('addUpNextEpisode immediately queues and starts download for undownloaded episode, skipping already downloaded',
        () async {
      final undownloaded = _ep('ep-1', publicationDate: DateTime(2026, 2, 1));
      final alreadyDownloaded = _ep(
        'ep-2',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );

      final repository = _FakeRepository(episodes: [undownloaded, alreadyDownloaded]);
      final podcastService = _FakePodcastService(repository: repository);
      final downloadService = _FakeDownloadService();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: downloadService,
        audioHandler: _TestAudioHandler(),
      );

      await service.addUpNextEpisode(undownloaded);
      await service.addUpNextEpisode(alreadyDownloaded);

      expect(downloadService.downloadedCalls.map((e) => e.guid).toList(), ['ep-1']);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-2', 'ep-1']);

      // When download enqueue returns false, downloadState resets to DownloadState.none
      final failingDownloadService = _FakeDownloadService(shouldSucceed: false);
      service.downloadService = failingDownloadService;
      final rejectedEp = _ep('ep-rejected', publicationDate: DateTime(2026, 1, 1));
      await service.addUpNextEpisode(rejectedEp);
      expect(rejectedEp.downloadState, DownloadState.none);
    });

    test('removeUpNextEpisode and clearUpNext delete local downloads and persist queue immediately', () async {
      final ep1 = _ep(
        'ep-1',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep2 = _ep(
        'ep-2',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloading,
        downloadPercentage: 45,
      );

      final repository = _FakeRepository(episodes: [ep1, ep2], downloads: [ep1]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;

      await service.removeUpNextEpisode(ep1);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-2']);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-1']);

      await service.clearUpNext();
      expect(podcastService.savedQueue, isEmpty);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-1', 'ep-2']);
    });

    test('live download progress updates propagate to queueState via repository.episodeListener', () async {
      final ep = _ep('ep-progress');
      final repository = _FakeRepository(episodes: [ep]);
      final podcastService = _FakePodcastService(repository: repository);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.addUpNextEpisode(ep);

      final progressed = _ep(
        'ep-progress',
        downloadState: DownloadState.downloading,
        downloadPercentage: 65,
      );
      await repository.saveEpisode(progressed);

      final state = await service.queueState.first;
      expect(state.queue.single.downloadPercentage, 65);
      expect(state.queue.single.downloadState, DownloadState.downloading);
    });

    test('playing queued episode keeps it in queue while unqueued streams stay outside queue', () async {
      final downloadedEp = _ep(
        'dl-now',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final streamEp = _ep('stream-now', publicationDate: DateTime(2026, 3, 1));
      final thirdEp = _ep('third', publicationDate: DateTime(2026, 4, 1));

      final repository = _FakeRepository(
        episodes: [downloadedEp, streamEp, thirdEp],
        downloads: [downloadedEp],
      );
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [downloadedEp]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;

      await service.playEpisode(episode: downloadedEp);
      expect(service.nowPlaying?.guid, 'dl-now');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['dl-now']);

      // Switching to streamEp leaves downloadedEp in place in queue without adding streamEp
      await service.playEpisode(episode: streamEp);
      expect(service.nowPlaying?.guid, 'stream-now');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['dl-now']);

      // Switching from unqueued streamEp to thirdEp does NOT put streamEp into queue
      await service.playEpisode(episode: thirdEp);
      expect(service.nowPlaying?.guid, 'third');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['dl-now']);
    });

    test('completing playback unconditionally deletes downloaded episode file and clears queue', () async {
      final ep = _ep(
        'ep-complete',
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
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

      audioHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-complete']);
      expect(podcastService.savedQueue, isEmpty);
      expect(service.nowPlaying, isNull);
    });

    test('completing mid-queue episode advances to next item, wraps to index 0 when last, and stops when empty',
        () async {
      final ep1 = _ep(
        'ep-1',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep2 = _ep(
        'ep-2',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep3 = _ep(
        'ep-3',
        publicationDate: DateTime(2026, 1, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final repository = _FakeRepository(episodes: [ep1, ep2, ep3], downloads: [ep1, ep2, ep3]);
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

      // Play middle episode ep-2; queue keeps all 3 episodes
      await service.playEpisode(episode: ep2);
      expect(service.nowPlaying?.guid, 'ep-2');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-1', 'ep-2', 'ep-3']);

      // Completing ep-2 advances to ep-3 (the item after it)
      audioHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.nowPlaying?.guid, 'ep-3');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-1', 'ep-3']);

      // Completing ep-3 (last item) wraps to index 0 -> ep-1
      audioHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.nowPlaying?.guid, 'ep-1');
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-1']);

      // Completing ep-1 leaves queue empty and stops playback
      audioHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.nowPlaying, isNull);
      expect(podcastService.savedQueue, isEmpty);
      expect(await service.playingState.first, AudioState.stopped);
    });

    test('removeUpNextEpisode on currently playing episode stops playback, removes from queue, and deletes download',
        () async {
      final ep1 = _ep(
        'ep-1',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep2 = _ep(
        'ep-2',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final repository = _FakeRepository(episodes: [ep1, ep2], downloads: [ep1, ep2]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep1);

      final states = <AudioState>[];
      final sub = service.playingState.listen(states.add);

      final removed = await service.removeUpNextEpisode(ep1);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(removed, isTrue);
      expect(service.nowPlaying, isNull);
      expect(states, contains(AudioState.stopped));
      expect(await service.playingState.first, AudioState.none);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-2']);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-1']);
    });

    test('addUpNextEpisode on currently streaming episode queues and downloads it', () async {
      final streamEp = _ep('ep-stream');
      final repository = _FakeRepository(episodes: [streamEp]);
      final podcastService = _FakePodcastService(repository: repository);
      final downloadService = _FakeDownloadService();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: downloadService,
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;
      await service.playEpisode(episode: streamEp);
      await service.addUpNextEpisode(streamEp);

      expect(downloadService.downloadedCalls.map((e) => e.guid).toList(), ['ep-stream']);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['ep-stream']);
    });

    test('end-of-episode sleep timer stops and deletes when only playing episode is queued, sleeps and resumes when others remain',
        () async {
      // Only playing episode in queue -> resets sleep timer, stops, and deletes download
      final soloEp = _ep(
        'ep-solo',
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final soloRepo = _FakeRepository(episodes: [soloEp], downloads: [soloEp]);
      final soloPodcastService = _FakePodcastService(repository: soloRepo, initialQueue: [soloEp]);
      final soloHandler = _TestAudioHandler();
      final soloService = DefaultAudioPlayerService(
        repository: soloRepo,
        settingsService: MockSettingsService(),
        podcastService: soloPodcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: soloHandler,
      );

      await soloService.queueState.first;
      await soloService.playEpisode(episode: soloEp);
      soloService.sleep(Sleep(type: SleepType.episode));

      soloHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(soloPodcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-solo']);
      expect(soloService.nowPlaying, isNull);
      expect((await soloService.sleepStream.first).type, SleepType.none);
      expect(soloHandler.customActions, contains('queueend'));
      expect(soloHandler.customActions, isNot(contains('sleep')));

      // Mid-queue episode [ep1, ep2, ep3] -> sleeps unplayed in queue, then resumes into ep3
      final ep1 = _ep(
        'ep-1',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep2 = _ep(
        'ep-2',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final ep3 = _ep(
        'ep-3',
        publicationDate: DateTime(2026, 1, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final multiRepo = _FakeRepository(episodes: [ep1, ep2, ep3], downloads: [ep1, ep2, ep3]);
      final multiPodcastService = _FakePodcastService(repository: multiRepo, initialQueue: [ep1, ep2, ep3]);
      final multiHandler = _TestAudioHandler();
      final multiService = DefaultAudioPlayerService(
        repository: multiRepo,
        settingsService: MockSettingsService(),
        podcastService: multiPodcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: multiHandler,
      );

      await multiService.queueState.first;
      await multiService.playEpisode(episode: ep2);
      multiService.sleep(Sleep(type: SleepType.episode));

      multiHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(multiPodcastService.deletedDownloads, isEmpty);
      expect(multiHandler.customActions, contains('sleep'));
      expect(await multiService.playingState.first, AudioState.pausing);
      expect((await multiService.sleepStream.first).type, SleepType.none);
      expect(multiService.nowPlaying?.guid, 'ep-2');
      expect((await multiRepo.findEpisodeByGuid('ep-2'))?.played, isFalse);
      expect(multiPodcastService.savedQueue.map((e) => e.guid).toList(), ['ep-1', 'ep-2', 'ep-3']);

      // Resuming and finishing ep-2 marks it played, deletes download, and advances to ep-3
      await multiService.play();
      multiHandler.completePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect((await multiRepo.findEpisodeByGuid('ep-2'))?.played, isTrue);
      expect(multiPodcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-2']);
      expect(multiPodcastService.savedQueue.map((e) => e.guid).toList(), ['ep-1', 'ep-3']);
      expect(multiService.nowPlaying?.guid, 'ep-3');
    });

    test('EpisodeBloc.togglePlayed removes played episode from queue and deletes download', () async {
      final ep = _ep(
        'ep-toggle',
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final repository = _FakeRepository(episodes: [ep], downloads: [ep]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep]);
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;

      final episodeBloc = EpisodeBloc(
        podcastService: podcastService,
        audioPlayerService: service,
      );

      episodeBloc.togglePlayed(ep);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(ep.played, isTrue);
      expect(podcastService.savedQueue, isEmpty);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toList(), ['ep-toggle']);

      episodeBloc.dispose();
    });

    test('EpisodeBloc.togglePlayed on currently playing streamed episode stops playback and preserves played status and zero position',
        () async {
      final streamEp = _ep('ep-stream-played');
      final repository = _FakeRepository(episodes: [streamEp]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: streamEp);
      audioHandler.playbackState.add(audioHandler.playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(milliseconds: 125000),
      ));

      final episodeBloc = EpisodeBloc(
        podcastService: podcastService,
        audioPlayerService: service,
      );

      episodeBloc.togglePlayed(streamEp);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final stored = await repository.findEpisodeByGuid('ep-stream-played');
      expect(stored?.played, isTrue);
      expect(stored?.position, 0);
      expect(service.nowPlaying, isNull);

      episodeBloc.dispose();
    });

    test('clearUpNext stops playback for queued episode but keeps unqueued streaming episode playing', () async {
      final queuedEp = _ep(
        'ep-queued',
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final repo1 = _FakeRepository(episodes: [queuedEp], downloads: [queuedEp]);
      final podcastService1 = _FakePodcastService(repository: repo1, initialQueue: [queuedEp]);
      final service1 = DefaultAudioPlayerService(
        repository: repo1,
        settingsService: MockSettingsService(),
        podcastService: podcastService1,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service1.queueState.first;
      await service1.playEpisode(episode: queuedEp);

      final states = <AudioState>[];
      final sub = service1.playingState.listen(states.add);
      await service1.clearUpNext();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(service1.nowPlaying, isNull);
      expect(states, contains(AudioState.stopped));
      expect(podcastService1.savedQueue, isEmpty);
      expect(podcastService1.deletedDownloads.map((e) => e.guid).toList(), ['ep-queued']);

      final epInQueue = _ep(
        'ep-q2',
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final streamEp = _ep('ep-stream-active');
      final repo2 = _FakeRepository(episodes: [epInQueue, streamEp], downloads: [epInQueue]);
      final podcastService2 = _FakePodcastService(repository: repo2, initialQueue: [epInQueue]);
      final service2 = DefaultAudioPlayerService(
        repository: repo2,
        settingsService: MockSettingsService(),
        podcastService: podcastService2,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service2.queueState.first;
      await service2.playEpisode(episode: streamEp);
      await service2.clearUpNext();

      expect(service2.nowPlaying?.guid, 'ep-stream-active');
      expect(podcastService2.savedQueue, isEmpty);
      expect(podcastService2.deletedDownloads.map((e) => e.guid).toList(), ['ep-q2']);
    });

    test('removePodcastEpisodes stops active podcast episode, clears it from queue, and cleans up all podcast downloads',
        () async {
      final podAEp1 = _ep(
        'a-1',
        podcast: 'PodA',
        publicationDate: DateTime(2026, 3, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );
      final podAEp2 = _ep(
        'a-2',
        podcast: 'PodA',
        publicationDate: DateTime(2026, 2, 1),
        downloadState: DownloadState.downloading,
        downloadPercentage: 30,
      );
      final podBEp1 = _ep(
        'b-1',
        podcast: 'PodB',
        publicationDate: DateTime(2026, 4, 1),
        downloadState: DownloadState.downloaded,
        downloadPercentage: 100,
      );

      final repository = _FakeRepository(
        episodes: [podAEp1, podAEp2, podBEp1],
        downloads: [podAEp1, podBEp1],
      );
      final podcastService = _FakePodcastService(
        repository: repository,
        initialQueue: [podAEp1, podAEp2, podBEp1],
      );
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: _TestAudioHandler(),
      );

      await service.queueState.first;
      await service.playEpisode(episode: podAEp1);
      expect(service.nowPlaying?.guid, 'a-1');

      await service.removePodcastEpisodes('p-PodA');

      expect(service.nowPlaying, isNull);
      expect(podcastService.savedQueue.map((e) => e.guid).toList(), ['b-1']);
      expect(podcastService.deletedDownloads.map((e) => e.guid).toSet(), {'a-1', 'a-2'});
    });

    test('playEpisode applies skipBeginningSeconds only when episode position is 0', () async {
      final podcast = Podcast(
        guid: 'p-skip',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Skip Pod',
        skipBeginningSeconds: 40,
      );
      final freshEpisode = _ep('fresh', podcast: 'Skip Pod')..pguid = 'p-skip';
      final resumedEpisode = _ep('resumed', podcast: 'Skip Pod')
        ..pguid = 'p-skip'
        ..position = 12000;

      final repository = _FakeRepository(
        episodes: [freshEpisode, resumedEpisode],
        podcasts: [podcast],
      );
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _TestAudioHandler();
      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );

      await service.queueState.first;
      await service.playEpisode(episode: freshEpisode);

      expect(freshEpisode.position, 40000);
      expect(audioHandler.mediaItem.value?.extras?['position'], 40000);

      await service.playEpisode(episode: resumedEpisode);

      expect(resumedEpisode.position, 12000);
      expect(audioHandler.mediaItem.value?.extras?['position'], 12000);
    });
  });
}
