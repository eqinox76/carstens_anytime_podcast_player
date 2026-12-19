// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:anytime/bloc/podcast/audio_bloc.dart';
import 'package:anytime/bloc/podcast/episode_bloc.dart';
import 'package:anytime/bloc/podcast/podcast_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/bloc/settings/settings_bloc.dart';
import 'package:anytime/bloc/ui/pager_bloc.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/entities/sleep.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:anytime/state/library_state.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/library/library.dart';
import 'package:anytime/ui/podcast/up_next_view.dart';
import 'package:anytime/ui/widgets/platform_progress_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import '../mocks/mock_notification_service.dart';
import '../mocks/mock_path_provider.dart';
import '../mocks/mock_settings_service.dart';

class _FakePodcastService implements PodcastService {
  final StreamController<EpisodeState> _episodeController = StreamController<EpisodeState>.broadcast();
  final StreamController<LibraryState> _libraryController = StreamController<LibraryState>.broadcast();

  Future<List<Podcast>> Function()? onSubscriptions;
  List<Podcast> currentSubscriptions;
  int subscriptionsCallCount = 0;

  _FakePodcastService({
    List<Podcast>? initialSubscriptions,
  }) : currentSubscriptions = List<Podcast>.from(initialSubscriptions ?? const <Podcast>[]);

  @override
  Stream<EpisodeState> get episodeListener => _episodeController.stream;

  @override
  Stream<LibraryState> get libraryListener => _libraryController.stream;

  @override
  Stream<bool> get autoDownloadRunning => Stream<bool>.value(false);

  @override
  Future<List<Podcast>> subscriptions() {
    subscriptionsCallCount++;
    if (onSubscriptions != null) {
      return onSubscriptions!();
    }
    return Future<List<Podcast>>.value(List<Podcast>.from(currentSubscriptions));
  }

  Future<void> dispose() async {
    await _episodeController.close();
    await _libraryController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioPlayerService extends AudioPlayerService {
  final BehaviorSubject<AudioState> playingStateSubject = BehaviorSubject<AudioState>.seeded(AudioState.stopped);
  final BehaviorSubject<QueueListState> queueStateSubject =
      BehaviorSubject<QueueListState>.seeded(QueueListState(playing: null, queue: const <Episode>[]));
  final BehaviorSubject<PositionState> playPositionSubject = BehaviorSubject<PositionState>();
  final BehaviorSubject<Episode?> nowPlayingSubject = BehaviorSubject<Episode?>.seeded(null);

  @override
  Stream<AudioState>? get playingState => playingStateSubject.stream;

  @override
  Stream<QueueListState>? get queueState => queueStateSubject.stream;

  @override
  ValueStream<PositionState>? get playPosition => playPositionSubject.stream;

  @override
  ValueStream<Episode?>? get episodeEvent => nowPlayingSubject.stream;

  @override
  Stream<int>? get playbackError => const Stream<int>.empty();

  @override
  Stream<Sleep>? get sleepStream => const Stream<Sleep>.empty();

  @override
  Episode? get nowPlaying => nowPlayingSubject.value;

  Future<void> dispose() async {
    await playingStateSubject.close();
    await queueStateSubject.close();
    await playPositionSubject.close();
    await nowPlayingSubject.close();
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

Podcast _podcast(String id, String title, {int episodeCount = 0}) {
  return Podcast(
    id: int.parse(id),
    guid: 'guid-$id',
    url: 'https://example.com/feed-$id.xml',
    link: 'https://example.com/$id',
    title: title,
    imageUrl: 'https://example.com/art-$id.png',
    episodeCount: episodeCount,
  );
}

Widget _buildTabHarness({
  required PagerBloc pagerBloc,
  required PodcastBloc podcastBloc,
  required SettingsBloc settingsBloc,
  required QueueBloc queueBloc,
  required AudioBloc audioBloc,
  required EpisodeBloc episodeBloc,
}) {
  return MultiProvider(
    providers: [
      Provider<PagerBloc>.value(value: pagerBloc),
      Provider<PodcastBloc>.value(value: podcastBloc),
      Provider<SettingsBloc>.value(value: settingsBloc),
      Provider<QueueBloc>.value(value: queueBloc),
      Provider<AudioBloc>.value(value: audioBloc),
      Provider<EpisodeBloc>.value(value: episodeBloc),
    ],
    child: MaterialApp(
      localizationsDelegates: const [
        AnytimeLocalisationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: StreamBuilder<int>(
          stream: pagerBloc.currentPage,
          initialData: pagerBloc.page.value,
          builder: (context, snapshot) {
            final index = snapshot.data ?? pagerBloc.page.value;

            if (index == 2) {
              return const Column(
                children: [
                  Expanded(
                    child: UpNextView(),
                  ),
                ],
              );
            }

            return const CustomScrollView(
              slivers: <Widget>[
                Library(),
              ],
            );
          },
        ),
        bottomNavigationBar: StreamBuilder<int>(
          stream: pagerBloc.currentPage,
          initialData: pagerBloc.page.value,
          builder: (context, snapshot) {
            final index = snapshot.data ?? pagerBloc.page.value;

            return BottomNavigationBar(
              currentIndex: index == 2 ? 1 : 0,
              onTap: (tapIndex) => pagerBloc.changePage(tapIndex == 1 ? 2 : 0),
              items: const <BottomNavigationBarItem>[
                BottomNavigationBarItem(
                  icon: Icon(Icons.library_music),
                  label: 'Library',
                ),
                BottomNavigationBarItem(
                  icon: Icon(Icons.queue_music),
                  label: 'Queue',
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PodcastBloc subscriptions stream', () {
    late _FakePodcastService podcastService;
    late _FakeAudioPlayerService audioPlayerService;
    late _FakeDownloadService downloadService;
    late MockSettingsService settingsService;
    late PodcastBloc podcastBloc;

    setUp(() {
      podcastService = _FakePodcastService(
        initialSubscriptions: [_podcast('1', 'Initial Podcast')],
      );
      audioPlayerService = _FakeAudioPlayerService();
      downloadService = _FakeDownloadService();
      settingsService = MockSettingsService();
      podcastBloc = PodcastBloc(
        podcastService: podcastService,
        audioPlayerService: audioPlayerService,
        downloadService: downloadService,
        notificationService: MockNotificationService(),
        settingsService: settingsService,
      );
    });

    tearDown(() async {
      podcastBloc.dispose();
      await podcastService.dispose();
      await audioPlayerService.dispose();
    });

    test('first listener loads subscriptions once from PodcastService', () async {
      final emitted = <List<Podcast>>[];
      final sub = podcastBloc.subscriptions.listen(emitted.add);

      await Future<void>.delayed(Duration.zero);

      expect(podcastService.subscriptionsCallCount, 1);
      expect(emitted, hasLength(1));
      expect(emitted.single.map((p) => p.title), ['Initial Podcast']);

      await sub.cancel();
    });

    test('overlapping listener handoff delivers cached subscriptions immediately without hanging', () async {
      final emitted1 = <List<Podcast>>[];
      final emitted2 = <List<Podcast>>[];
      final emitted3 = <List<Podcast>>[];

      final sub1 = podcastBloc.subscriptions.listen(emitted1.add);
      await Future<void>.delayed(Duration.zero);
      expect(emitted1, hasLength(1));

      // Simulate switching to Queue (UpNextView subscribes before Library disposes).
      final sub2 = podcastBloc.subscriptions.listen(emitted2.add);
      await Future<void>.delayed(Duration.zero);
      await sub1.cancel();

      expect(emitted2, hasLength(1));
      expect(emitted2.single.map((p) => p.title), ['Initial Podcast']);

      // Simulate switching back to Library (Library subscribes before UpNextView disposes).
      final sub3 = podcastBloc.subscriptions.listen(emitted3.add);
      await Future<void>.delayed(Duration.zero);
      await sub2.cancel();

      expect(emitted3, hasLength(1));
      expect(emitted3.single.map((p) => p.title), ['Initial Podcast']);
      expect(podcastService.subscriptionsCallCount, 1);

      await sub3.cancel();
    });

    test('subscriptions.first resolves immediately while another listener is active', () async {
      final sub = podcastBloc.subscriptions.listen((_) {});
      await Future<void>.delayed(Duration.zero);

      final result = await podcastBloc.subscriptions.first.timeout(
        const Duration(milliseconds: 200),
      );

      expect(result.map((p) => p.title), ['Initial Podcast']);

      await sub.cancel();
    });

    test('PodcastEvent.reloadSubscriptions refreshes from PodcastService and emits updated list', () async {
      final emitted = <List<Podcast>>[];
      final sub = podcastBloc.subscriptions.listen(emitted.add);
      await Future<void>.delayed(Duration.zero);

      podcastService.currentSubscriptions = [
        _podcast('1', 'Initial Podcast'),
        _podcast('2', 'Added Podcast'),
      ];

      podcastBloc.podcastEvent(PodcastEvent.reloadSubscriptions);
      await Future<void>.delayed(Duration.zero);

      expect(podcastService.subscriptionsCallCount, 2);
      expect(emitted, hasLength(2));
      expect(emitted.last.map((p) => p.title), ['Initial Podcast', 'Added Podcast']);

      await sub.cancel();
    });

    test('disposing PodcastBloc while subscriptions load is pending does not throw on completion', () async {
      final completer = Completer<List<Podcast>>();
      podcastService.onSubscriptions = () => completer.future;

      final sub = podcastBloc.subscriptions.listen((_) {});
      podcastBloc.dispose();

      completer.complete([_podcast('1', 'Late Podcast')]);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
    });
  });

  group('Library and Queue tab switching regression', () {
    testWidgets('switching Library -> Queue -> Library -> Queue -> Library never gets stuck loading', (tester) async {
      PathProviderPlatform.instance = MockPathProvder();
      final podcastService = _FakePodcastService(
        initialSubscriptions: [_podcast('1', 'Alpha Show', episodeCount: 2)],
      );
      final audioPlayerService = _FakeAudioPlayerService();
      final downloadService = _FakeDownloadService();
      final settingsService = MockSettingsService()..layoutMode = 0;

      final podcastBloc = PodcastBloc(
        podcastService: podcastService,
        audioPlayerService: audioPlayerService,
        downloadService: downloadService,
        notificationService: MockNotificationService(),
        settingsService: settingsService,
      );
      final settingsBloc = SettingsBloc(
        settingsService: settingsService,
        notificationService: MockNotificationService(),
      );
      final queueBloc = QueueBloc(audioPlayerService: audioPlayerService);
      final audioBloc = AudioBloc(audioPlayerService: audioPlayerService);
      final episodeBloc = EpisodeBloc(
        podcastService: podcastService,
        audioPlayerService: audioPlayerService,
      );
      final pagerBloc = PagerBloc();
      expect(pagerBloc.page.value, 2);
      pagerBloc.changePage(0);

      addTearDown(() async {
        pagerBloc.dispose();
        episodeBloc.dispose();
        audioBloc.dispose();
        queueBloc.dispose();
        settingsBloc.dispose();
        podcastBloc.dispose();
        await podcastService.dispose();
        await audioPlayerService.dispose();
      });

      final queuedEpisode = Episode(
        guid: 'ep-1',
        pguid: 'guid-1',
        podcast: 'Alpha Show',
        title: 'Queued Episode',
        description: '',
        imageUrl: 'https://example.com/ep-1.png',
        downloadState: DownloadState.downloaded,
      );
      audioPlayerService.queueStateSubject.add(
        QueueListState(playing: queuedEpisode, queue: [queuedEpisode]),
      );

      await tester.pumpWidget(
        _buildTabHarness(
          pagerBloc: pagerBloc,
          podcastBloc: podcastBloc,
          settingsBloc: settingsBloc,
          queueBloc: queueBloc,
          audioBloc: audioBloc,
          episodeBloc: episodeBloc,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.byType(PlatformProgressIndicator), findsNothing);
      expect(find.text('Alpha Show'), findsOneWidget);

      // Go to Queue tab.
      await tester.tap(find.text('Queue'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.byType(UpNextView), findsOneWidget);
      expect(find.text('Queued Episode'), findsOneWidget);

      // Hold the background reload open with a Completer to prove Library renders
      // immediately from cached BehaviorSubject data without showing a spinner.
      final reloadCompleter = Completer<List<Podcast>>();
      podcastService.onSubscriptions = () => reloadCompleter.future;

      // Return to Library tab.
      await tester.tap(find.text('Library'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.byType(Library), findsOneWidget);
      expect(find.byType(PlatformProgressIndicator), findsNothing);
      expect(find.text('Alpha Show'), findsOneWidget);
      expect(podcastService.subscriptionsCallCount, 2);

      // Complete the re-entry background reload with updated subscriptions.
      podcastService.onSubscriptions = null;
      podcastService.currentSubscriptions = [
        _podcast('1', 'Alpha Show', episodeCount: 2),
        _podcast('2', 'Beta Show', episodeCount: 1),
      ];
      reloadCompleter.complete(List<Podcast>.from(podcastService.currentSubscriptions));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.byType(PlatformProgressIndicator), findsNothing);
      expect(find.text('Beta Show'), findsOneWidget);

      // Switch to Queue and back to Library a second time.
      await tester.tap(find.text('Queue'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.byType(UpNextView), findsOneWidget);

      await tester.tap(find.text('Library'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.byType(Library), findsOneWidget);
      expect(find.byType(PlatformProgressIndicator), findsNothing);
      expect(find.text('Alpha Show'), findsOneWidget);
      expect(find.text('Beta Show'), findsOneWidget);
    });
  });
}
