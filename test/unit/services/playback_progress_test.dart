// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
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

class _ProgressTestAudioHandler extends BaseAudioHandler {
  bool publishMediaItem = true;
  bool failLoad = false;
  Duration? overrideMediaDuration;
  Completer<void>? playMediaItemGate;
  int playMediaItemCalls = 0;

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    playMediaItemCalls++;
    if (playMediaItemGate != null) {
      await playMediaItemGate!.future;
    }

    if (failLoad) {
      await stop();
      return;
    }

    if (publishMediaItem) {
      final resolved = overrideMediaDuration != null
          ? mediaItem.copyWith(duration: overrideMediaDuration)
          : mediaItem;
      this.mediaItem.add(resolved);
    }

    final startPos = mediaItem.extras?['position'] as int? ?? 0;
    playbackState.add(playbackState.value.copyWith(
      playing: true,
      processingState: AudioProcessingState.ready,
      updatePosition: Duration(milliseconds: startPos),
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
  Future<void> pause() async {
    playbackState.add(playbackState.value.copyWith(
      playing: false,
      processingState: AudioProcessingState.ready,
      updatePosition: playbackState.value.position,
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
  Future<void> seek(Duration position) async {
    playbackState.add(playbackState.value.copyWith(
      updatePosition: position,
    ));
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == 'queueend') {
      await stop();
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
  final Map<int, Episode> episodesById = <int, Episode>{};
  final Map<String, Podcast> podcastsByGuid = <String, Podcast>{};
  final List<Episode> downloads;
  final StreamController<EpisodeState> _episodeController = StreamController<EpisodeState>.broadcast(sync: true);

  _FakeRepository({
    List<Episode>? episodes,
    List<Episode>? downloads,
  }) : downloads = downloads ?? <Episode>[] {
    for (final ep in episodes ?? const <Episode>[]) {
      _index(ep);
    }
    for (final ep in this.downloads) {
      _index(ep);
    }
  }

  void _index(Episode ep) {
    episodesByGuid[ep.guid] = ep;
    if (ep.id != null) {
      episodesById[ep.id!] = ep;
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
  Future<Episode?> findEpisodeById(int? id) async => id == null ? null : episodesById[id];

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
    _index(episode);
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
  int duration = 600,
  int position = 0,
  DateTime? publicationDate,
}) {
  return Episode(
    id: id,
    guid: guid,
    pguid: 'p-test',
    podcast: 'Test Pod',
    title: 'Episode $guid',
    description: '',
    imageUrl: 'https://example.com/art.png',
    contentUrl: 'https://example.com/$guid.mp3',
    filepath: Directory.systemTemp.path,
    filename: '$guid.mp3',
    duration: duration,
    position: position,
    publicationDate: publicationDate ?? DateTime(2026, 1, 1),
    downloadState: DownloadState.downloaded,
    downloadPercentage: 100,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PathProviderPlatform.instance = MockPathProvder();
  });

  group('Playback progress and duration resilience', () {
    test('falls back to episode duration when mediaItem is null or has Duration.zero', () async {
      final ep1 = _ep('ep-null-media', id: 1, duration: 900);
      final ep2 = _ep('ep-zero-media', id: 2, duration: 1200);
      final repository = _FakeRepository(episodes: [ep1, ep2]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler()..publishMediaItem = false;

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;
      await service.resume();

      await service.playEpisode(episode: ep1, resume: true);
      expect(ep1.duration, 900);
      expect(repository.episodesByGuid['ep-null-media']?.duration, 900);
      expect(service.playPosition.value.length, const Duration(seconds: 900));

      audioHandler.publishMediaItem = true;
      audioHandler.overrideMediaDuration = Duration.zero;
      await service.playEpisode(episode: ep2, resume: true);
      expect(ep2.duration, 1200);
      expect(repository.episodesByGuid['ep-zero-media']?.duration, 1200);
      expect(service.playPosition.value.length, const Duration(seconds: 1200));
    });

    test('uses new episode duration and position when previous mediaItem is still active during transition',
        () async {
      final ep1 = _ep('ep-1', id: 1, duration: 300, position: 15000);
      final ep2 = _ep('ep-2', id: 2, duration: 1500, position: 42000);
      final repository = _FakeRepository(episodes: [ep1, ep2]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;
      await service.resume();
      await service.playEpisode(episode: ep1, resume: true);
      expect(service.playPosition.value.length, const Duration(seconds: 300));

      final gate = Completer<void>();
      audioHandler.playMediaItemGate = gate;

      final emitted = <PositionState>[];
      final sub = service.playPosition.listen(emitted.add);
      addTearDown(sub.cancel);

      final playFuture = service.playEpisode(episode: ep2, resume: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        emitted.where((s) => s.episode?.guid == 'ep-2').every(
              (s) => s.length == const Duration(seconds: 1500) && s.position == const Duration(seconds: 42),
            ),
        isTrue,
      );

      gate.complete();
      await playFuture;
      expect(service.playPosition.value.episode?.guid, 'ep-2');
      expect(service.playPosition.value.length, const Duration(seconds: 1500));
    });

    test('resume() restores active playback, syncs playingState, and starts 1Hz position ticker', () async {
      final ep = _ep('ep-active', id: 10, duration: 600, position: 45000);
      final repository = _FakeRepository(episodes: [ep]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler();

      audioHandler.mediaItem.add(MediaItem(
        id: DefaultAudioPlayerService.episodeMediaId(ep.guid),
        title: ep.title!,
        duration: const Duration(seconds: 600),
        extras: <String, dynamic>{'eid': ep.guid},
      ));
      audioHandler.playbackState.add(PlaybackState(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(seconds: 45),
        updateTime: DateTime.now(),
        speed: 1.0,
      ));

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;

      final restored = await service.resume();
      expect(restored?.guid, 'ep-active');
      expect(await service.playingState.first, AudioState.playing);
      expect(service.playPosition.value.length, const Duration(seconds: 600));
      expect(service.playPosition.value.position, greaterThanOrEqualTo(const Duration(seconds: 45)));

      final ticked = await service.playPosition
          .where((state) => state.position >= const Duration(seconds: 46))
          .first
          .timeout(const Duration(seconds: 4));
      expect(ticked.length, const Duration(seconds: 600));
    });

    test('resume() into paused active playback updates position immediately without starting ticker', () async {
      final ep = _ep('ep-paused', id: 11, duration: 800, position: 10000);
      final repository = _FakeRepository(episodes: [ep]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler();

      audioHandler.mediaItem.add(MediaItem(
        id: DefaultAudioPlayerService.episodeMediaId(ep.guid),
        title: ep.title!,
        duration: const Duration(seconds: 800),
        extras: <String, dynamic>{'eid': ep.guid},
      ));
      audioHandler.playbackState.add(PlaybackState(
        playing: false,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(seconds: 120),
        updateTime: DateTime.now(),
        speed: 1.0,
      ));

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;

      final restored = await service.resume();
      expect(restored?.guid, 'ep-paused');
      expect(await service.playingState.first, AudioState.pausing);
      expect(service.playPosition.value.position, const Duration(seconds: 120));
      expect(service.playPosition.value.length, const Duration(seconds: 800));

      var emissionsAfterResume = 0;
      final sub = service.playPosition.skip(1).listen((_) => emissionsAfterResume++);
      addTearDown(sub.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(emissionsAfterResume, 0);
    });

    test('auto-advance across multiple episodes keeps progress ticking for each episode', () async {
      final ep1 = _ep('ep-1', id: 1, duration: 100, publicationDate: DateTime(2026, 3, 1));
      final ep2 = _ep('ep-2', id: 2, duration: 200, publicationDate: DateTime(2026, 2, 1));
      final ep3 = _ep('ep-3', id: 3, duration: 300, publicationDate: DateTime(2026, 1, 1));
      final repository = _FakeRepository(episodes: [ep1, ep2, ep3]);
      final podcastService = _FakePodcastService(repository: repository, initialQueue: [ep1, ep2, ep3]);
      final audioHandler = _ProgressTestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;
      await service.resume();
      await service.playEpisode(episode: ep1, resume: true);

      final ep1Tick = await service.playPosition
          .where((s) => s.episode?.guid == 'ep-1' && s.position >= const Duration(seconds: 1))
          .first
          .timeout(const Duration(seconds: 4));
      expect(ep1Tick.length, const Duration(seconds: 100));

      audioHandler.completePlayback();
      final ep2Tick = await service.playPosition
          .where((s) => s.episode?.guid == 'ep-2' && s.position >= const Duration(seconds: 1))
          .first
          .timeout(const Duration(seconds: 4));
      expect(ep2Tick.length, const Duration(seconds: 200));

      audioHandler.completePlayback();
      final ep3Tick = await service.playPosition
          .where((s) => s.episode?.guid == 'ep-3' && s.position >= const Duration(seconds: 1))
          .first
          .timeout(const Duration(seconds: 4));
      expect(ep3Tick.length, const Duration(seconds: 300));
    });

    test('paused seek updates position and clears buffering flag', () async {
      final ep = _ep('ep-seek', id: 1, duration: 600, position: 0);
      final repository = _FakeRepository(episodes: [ep]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;
      await service.resume();
      await service.playEpisode(episode: ep, resume: true);
      await service.pause();
      await service.playingState.firstWhere((s) => s == AudioState.pausing);

      await service.seek(position: 90);
      expect(service.playPosition.value.position, const Duration(seconds: 90));
      expect(service.playPosition.value.buffering, isFalse);
      expect(service.playPosition.value.length, const Duration(seconds: 600));
    });

    test('failed playMediaItem does not leak previous mediaItem duration onto next episode', () async {
      final ep1 = _ep('ep-ok', id: 1, duration: 300);
      final ep2 = _ep('ep-fail-known', id: 2, duration: 1500);
      final ep3 = _ep('ep-fail-zero', id: 3, duration: 0);
      final repository = _FakeRepository(episodes: [ep1, ep2, ep3]);
      final podcastService = _FakePodcastService(repository: repository);
      final audioHandler = _ProgressTestAudioHandler();

      final service = DefaultAudioPlayerService(
        repository: repository,
        settingsService: MockSettingsService(),
        podcastService: podcastService,
        downloadService: _FakeDownloadService(),
        audioHandler: audioHandler,
      );
      addTearDown(() async => service.suspend());

      await service.queueState.first;
      await service.resume();
      await service.playEpisode(episode: ep1, resume: true);

      audioHandler.failLoad = true;
      await service.playEpisode(episode: ep2, resume: true);
      expect(ep2.duration, 1500);
      expect(repository.episodesByGuid['ep-fail-known']?.duration, 1500);
      expect(service.playPosition.value.length, const Duration(seconds: 1500));

      await service.playEpisode(episode: ep3, resume: true);
      expect(ep3.duration, 0);
      expect(service.playPosition.value.length, const Duration(seconds: 1));
    });
  });

  group('shouldBroadcastPlaybackState', () {
    PlaybackState baseState({
      bool playing = true,
      AudioProcessingState processingState = AudioProcessingState.ready,
      Duration updatePosition = const Duration(seconds: 10),
      double speed = 1.0,
      int? queueIndex = 0,
      List<MediaControl> controls = const [MediaControl.pause],
      Set<MediaAction> systemActions = const {MediaAction.seek},
    }) {
      return PlaybackState(
        playing: playing,
        processingState: processingState,
        updatePosition: updatePosition,
        updateTime: DateTime.now(),
        speed: speed,
        queueIndex: queueIndex,
        controls: controls,
        systemActions: systemActions,
      );
    }

    test('drops playing updates with less than 1500ms drift and broadcasts meaningful changes', () {
      final previous = baseState(playing: true, updatePosition: const Duration(seconds: 10));

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(playing: true, updatePosition: const Duration(seconds: 11)),
        ),
        isFalse,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(playing: true, updatePosition: const Duration(seconds: 12)),
        ),
        isTrue,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(playing: false, updatePosition: const Duration(seconds: 10)),
        ),
        isTrue,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(processingState: AudioProcessingState.buffering),
        ),
        isTrue,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(speed: 1.5),
        ),
        isTrue,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(controls: const [MediaControl.play]),
        ),
        isTrue,
      );
    });

    test('broadcasts any updatePosition change when paused', () {
      final previous = baseState(playing: false, updatePosition: const Duration(seconds: 10));

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(playing: false, updatePosition: const Duration(seconds: 10)),
        ),
        isFalse,
      );

      expect(
        shouldBroadcastPlaybackState(
          previous,
          baseState(playing: false, updatePosition: const Duration(milliseconds: 10200)),
        ),
        isTrue,
      );
    });
  });
}
