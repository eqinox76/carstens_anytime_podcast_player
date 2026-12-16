// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/services/audio/default_audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../mocks/mock_path_provider.dart';
import '../mocks/mock_settings_service.dart';

class _TempPathProvider extends MockPathProvder {
  final Directory directory;

  _TempPathProvider(this.directory);

  @override
  Future<Directory> getApplicationDocumentsDirectory() async => directory;

  @override
  Future<String> getApplicationDocumentsPath() async => directory.path;

  @override
  Future<String> getApplicationSupportPath() async => directory.path;

  @override
  Future<String> getTemporaryPath() async => directory.path;
}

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
}

class _FakeRepository implements Repository {
  final Map<String, Episode> episodesByGuid = <String, Episode>{};
  final Map<String, Podcast> podcastsByGuid = <String, Podcast>{};
  final StreamController<EpisodeState> _episodeController = StreamController<EpisodeState>.broadcast(sync: true);
  final StreamController<Podcast> _podcastController = StreamController<Podcast>.broadcast(sync: true);

  _FakeRepository({List<Episode>? episodes}) {
    for (final ep in episodes ?? const <Episode>[]) {
      episodesByGuid[ep.guid] = ep;
    }
  }

  @override
  Stream<EpisodeState> get episodeListener => _episodeController.stream;

  @override
  Stream<Podcast> get podcastListener => _podcastController.stream;

  @override
  Future<List<Podcast>> subscriptions() async => podcastsByGuid.values.toList();

  @override
  Future<List<Episode>> findDownloads() async => const <Episode>[];

  @override
  Future<Podcast?> findPodcastByGuid(String guid, {bool withEpisodes = true}) async => podcastsByGuid[guid];

  @override
  Future<Episode?> findEpisodeByGuid(String guid) async => episodesByGuid[guid];

  @override
  Future<Episode> saveEpisode(Episode episode, [bool updateIfSame = false]) async {
    episodesByGuid[episode.guid] = episode;
    _episodeController.add(EpisodeUpdateState(episode));
    return episode;
  }

  @override
  Future<void> close() async {
    await _episodeController.close();
    await _podcastController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePodcastService implements PodcastService {
  @override
  final _FakeRepository repository;
  List<Episode> savedQueue = <Episode>[];

  _FakePodcastService({required this.repository});

  @override
  Stream<EpisodeState> get episodeListener => repository.episodeListener;

  @override
  Future<List<Episode>> loadQueue() async => List<Episode>.from(savedQueue);

  @override
  Future<void> saveQueue(List<Episode> episodes) async {
    savedQueue = List<Episode>.from(episodes);
  }

  @override
  Future<void> deleteDownload(Episode episode) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadService implements DownloadService {
  @override
  Future<bool> downloadEpisode(Episode episode) async => true;

  @override
  void dispose() {}
}

Episode _episode(String guid, {int id = 1}) {
  return Episode(
    id: id,
    guid: guid,
    pguid: 'pod-1',
    podcast: 'Pod One',
    title: 'Episode $guid',
    description: 'Description',
    imageUrl: 'https://example.com/art.png',
    contentUrl: 'https://example.com/$guid.mp3',
    filepath: '/tmp',
    filename: '$guid.mp3',
    publicationDate: DateTime(2026, 1, 1),
    duration: 600,
    position: 1000,
    played: false,
    downloadState: DownloadState.none,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('audio_service_recovery_test_');
    PathProviderPlatform.instance = _TempPathProvider(tempDir);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('AudioService detached-listener recovery', () {
    test('playEpisode, pause, play, stop, and resume invoke ensureAudioServiceListener', () async {
      final ep = _episode('ep-1');
      final repository = _FakeRepository(episodes: [ep]);
      addTearDown(repository.close);
      final audioHandler = _TestAudioHandler();
      var ensureCalls = 0;

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
        ensureAudioServiceListener: () async {
          ensureCalls++;
          return false;
        },
      );

      await service.queueState.first;

      await service.playEpisode(episode: ep);
      expect(ensureCalls, 1);
      expect(audioHandler.playMediaItemCalls, 1);

      await service.pause();
      expect(ensureCalls, 2);
      expect(audioHandler.pauseCalls, 1);

      await service.play();
      expect(ensureCalls, 3);
      expect(audioHandler.playCalls, 1);

      await service.resume();
      expect(ensureCalls, 4);

      await service.stop();
      expect(ensureCalls, 5);
      expect(audioHandler.stopCalls, 1);
    });

    test('resume re-emits mediaItem and active playbackState when listener was reattached', () async {
      final ep = _episode('ep-2');
      final repository = _FakeRepository(episodes: [ep]);
      addTearDown(repository.close);
      final audioHandler = _TestAudioHandler();
      var shouldReturnReattached = false;

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
        ensureAudioServiceListener: () async => shouldReturnReattached,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      await service.pause();

      final emittedItems = <MediaItem?>[];
      final emittedStates = <PlaybackState>[];
      final itemSub = audioHandler.mediaItem.skip(1).listen(emittedItems.add);
      final stateSub = audioHandler.playbackState.skip(1).listen(emittedStates.add);
      addTearDown(() async {
        await itemSub.cancel();
        await stateSub.cancel();
      });

      // Returning false should not resync.
      await service.resume();
      expect(emittedItems, isEmpty);
      expect(emittedStates, isEmpty);

      // Returning true while paused (ready state) should re-emit both mediaItem and playbackState once.
      shouldReturnReattached = true;
      await service.resume();
      expect(emittedItems, hasLength(1));
      expect(emittedItems.single?.id, DefaultAudioPlayerService.episodeMediaId(ep.guid));
      expect(emittedStates, hasLength(1));
      expect(emittedStates.single.processingState, AudioProcessingState.ready);
      expect(emittedStates.single.playing, isFalse);

      // Returning true while playing (ready state) should also resync.
      await service.play();
      emittedItems.clear();
      emittedStates.clear();

      await service.resume();
      expect(emittedItems, hasLength(1));
      expect(emittedStates, hasLength(1));
      expect(emittedStates.single.processingState, AudioProcessingState.ready);
      expect(emittedStates.single.playing, isTrue);
    });

    test('reattached listener does not re-emit mediaItem or playbackState when idle or completed', () async {
      final ep = _episode('ep-3');
      final repository = _FakeRepository(episodes: [ep]);
      addTearDown(repository.close);
      final audioHandler = _TestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
        ensureAudioServiceListener: () async => true,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      await service.stop();

      final emittedItems = <MediaItem?>[];
      final emittedStates = <PlaybackState>[];
      final itemSub = audioHandler.mediaItem.skip(1).listen(emittedItems.add);
      final stateSub = audioHandler.playbackState.skip(1).listen(emittedStates.add);
      addTearDown(() async {
        await itemSub.cancel();
        await stateSub.cancel();
      });

      expect(audioHandler.playbackState.value.processingState, AudioProcessingState.idle);
      await service.resume();
      expect(emittedItems, isEmpty);
      expect(emittedStates, isEmpty);

      audioHandler.playbackState.add(
        audioHandler.playbackState.value.copyWith(
          processingState: AudioProcessingState.completed,
          playing: false,
        ),
      );
      await pumpEventQueue();
      emittedItems.clear();
      emittedStates.clear();

      await service.resume();
      expect(emittedItems, isEmpty);
      expect(emittedStates, isEmpty);
    });

    test('audioServiceAsyncErrors triggers recovery resync only when reattached and never loops', () async {
      final ep = _episode('ep-4');
      final repository = _FakeRepository(episodes: [ep]);
      addTearDown(repository.close);
      final audioHandler = _TestAudioHandler();
      final asyncErrors = StreamController<Object>.broadcast();
      addTearDown(asyncErrors.close);

      var reattachedQueue = <bool>[];
      var ensureCalls = 0;

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
        ensureAudioServiceListener: () async {
          ensureCalls++;
          return reattachedQueue.isNotEmpty ? reattachedQueue.removeAt(0) : false;
        },
        audioServiceAsyncErrors: asyncErrors.stream,
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      ensureCalls = 0;
      reattachedQueue = <bool>[true, false];

      final emittedItems = <MediaItem?>[];
      final emittedStates = <PlaybackState>[];
      final itemSub = audioHandler.mediaItem.skip(1).listen(emittedItems.add);
      final stateSub = audioHandler.playbackState.skip(1).listen(emittedStates.add);
      addTearDown(() async {
        await itemSub.cancel();
        await stateSub.cancel();
      });

      // Simulate an async error while listener was detached -> reattaches and resyncs once.
      asyncErrors.add(Exception('AudioService.instance was null'));
      await pumpEventQueue();
      expect(ensureCalls, 1);
      expect(emittedItems, hasLength(1));
      expect(emittedStates, hasLength(1));

      // Simulate a subsequent async error when listener is already attached -> no resync, no loop.
      asyncErrors.add(Exception('ForegroundServiceStartNotAllowedException'));
      await pumpEventQueue();
      expect(ensureCalls, 2);
      expect(emittedItems, hasLength(1));
      expect(emittedStates, hasLength(1));
    });

    test('playback controls still succeed if ensureAudioServiceListener throws', () async {
      final ep = _episode('ep-5');
      final repository = _FakeRepository(episodes: [ep]);
      addTearDown(repository.close);
      final audioHandler = _TestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: _FakePodcastService(repository: repository),
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
        ensureAudioServiceListener: () async => throw StateError('channel failure'),
      );

      await service.queueState.first;
      await service.playEpisode(episode: ep);
      expect(audioHandler.playMediaItemCalls, 1);
      expect(audioHandler.playbackState.value.playing, isTrue);

      await service.pause();
      expect(audioHandler.pauseCalls, 1);
      expect(audioHandler.playbackState.value.playing, isFalse);

      await service.play();
      expect(audioHandler.playCalls, 1);
      expect(audioHandler.playbackState.value.playing, isTrue);

      final resumed = await service.resume();
      expect(resumed?.guid, ep.guid);
    });
  });
}
