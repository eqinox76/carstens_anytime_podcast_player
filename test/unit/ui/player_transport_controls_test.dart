// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/audio_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/bloc/settings/settings_bloc.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/entities/sleep.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/podcast/player_transport_controls.dart';
import 'package:anytime/ui/widgets/sleep_selector.dart';
import 'package:anytime/ui/widgets/speed_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import '../mocks/mock_notification_service.dart';
import '../mocks/mock_settings_service.dart';

class _FakeAudioPlayerService extends AudioPlayerService {
  final BehaviorSubject<AudioState> playingStateSubject =
      BehaviorSubject<AudioState>.seeded(AudioState.playing);
  final BehaviorSubject<QueueListState> queueStateSubject =
      BehaviorSubject<QueueListState>.seeded(QueueListState(playing: null, queue: const []));

  int nextEpisodeCalls = 0;

  @override
  Stream<AudioState>? get playingState => playingStateSubject.stream;

  @override
  Stream<QueueListState>? get queueState => queueStateSubject.stream;

  @override
  Future<void> nextEpisode() async {
    nextEpisodeCalls++;
  }

  @override
  Future<void> addUpNextEpisode(Episode episode) async {}

  @override
  Future<void> addUpNextLatestEpisode({required Podcast podcast}) async {}

  @override
  Future<void> addUpNextUnplayedEpisode({required Podcast podcast}) async {}

  @override
  Future<void> clearTranscript() async {}

  @override
  Future<void> clearUpNext() async {}

  @override
  Future<void> fastForward() async {}

  @override
  Future<bool> moveUpNextEpisode(Episode episode, int oldIndex, int newIndex) async => false;

  @override
  Episode? get nowPlaying => null;

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> playEpisode({required Episode episode, bool resume = true}) async {}

  @override
  Future<void> playLatestEpisode({required Podcast podcast, bool resume = true}) async {}

  @override
  Future<void> playNextUnplayedEpisode({required Podcast podcast, bool resume = true}) async {}

  @override
  ValueStream<PositionState>? get playPosition => null;

  @override
  Future<void> refreshQueueSort() async {}

  @override
  Future<void> removePodcastEpisodes(String pguid) async {}

  @override
  Future<bool> removeUpNextEpisode(Episode episode) async => false;

  @override
  Future<Episode?> resume() async => null;

  @override
  Future<void> rewind() async {}

  @override
  Future<void> searchTranscript(String search) async {}

  @override
  Future<void> seek({required int position}) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  void sleep(Sleep sleep) {}

  @override
  Future<void> sortUpNext(QueueSortOrder sortOrder) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> suspend() async {}

  @override
  Future<void> trimSilence(bool trim) async {}

  @override
  Future<void> volumeBoost(bool boost) async {}

  Future<void> dispose() async {
    await playingStateSubject.close();
    await queueStateSubject.close();
  }
}

Widget _buildTestWidget({
  required AudioBloc audioBloc,
  required QueueBloc queueBloc,
  required SettingsBloc settingsBloc,
}) {
  return MultiProvider(
    providers: [
      Provider<AudioBloc>.value(value: audioBloc),
      Provider<QueueBloc>.value(value: queueBloc),
      Provider<SettingsBloc>.value(value: settingsBloc),
    ],
    child: const MaterialApp(
      localizationsDelegates: [
        AnytimeLocalisationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: [Locale('en')],
      home: Scaffold(
        body: PlayerTransportControls(),
      ),
    ),
  );
}

void main() {
  group('PlayerTransportControls', () {
    late _FakeAudioPlayerService fakeService;
    late AudioBloc audioBloc;
    late QueueBloc queueBloc;
    late SettingsBloc settingsBloc;

    setUp(() {
      fakeService = _FakeAudioPlayerService();
      audioBloc = AudioBloc(audioPlayerService: fakeService);
      queueBloc = QueueBloc(audioPlayerService: fakeService);
      settingsBloc = SettingsBloc(
        settingsService: MockSettingsService(),
        notificationService: MockNotificationService(),
      );
    });

    tearDown(() async {
      audioBloc.dispose();
      queueBloc.dispose();
      settingsBloc.dispose();
      await fakeService.dispose();
    });

    testWidgets('shows speed selector instead of sleep timer and disables next when queue is empty',
        (tester) async {
      await tester.pumpWidget(_buildTestWidget(
        audioBloc: audioBloc,
        queueBloc: queueBloc,
        settingsBloc: settingsBloc,
      ));
      await tester.pump();

      expect(find.byType(SpeedSelectorWidget), findsOneWidget);
      expect(find.byType(SleepSelectorWidget), findsNothing);

      final nextFinder = find.widgetWithIcon(IconButton, Icons.skip_next);
      expect(nextFinder, findsOneWidget);

      final nextButton = tester.widget<IconButton>(nextFinder);
      expect(nextButton.onPressed, isNull);

      await tester.tap(nextFinder);
      await tester.pump();
      expect(fakeService.nextEpisodeCalls, 0);
    });

    testWidgets('enables next button when queue has another episode and triggers nextEpisode on tap',
        (tester) async {
      final ep1 = Episode(guid: 'ep-1', pguid: 'pod-1', podcast: 'Pod', title: 'Ep 1', description: '');
      final ep2 = Episode(guid: 'ep-2', pguid: 'pod-1', podcast: 'Pod', title: 'Ep 2', description: '');

      fakeService.queueStateSubject.add(QueueListState(playing: ep1, queue: [ep1, ep2]));

      await tester.pumpWidget(_buildTestWidget(
        audioBloc: audioBloc,
        queueBloc: queueBloc,
        settingsBloc: settingsBloc,
      ));
      await tester.pump();
      await tester.pump();

      final nextFinder = find.widgetWithIcon(IconButton, Icons.skip_next);
      final nextButton = tester.widget<IconButton>(nextFinder);
      expect(nextButton.onPressed, isNotNull);

      await tester.tap(nextFinder);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));

      expect(fakeService.nextEpisodeCalls, 1);
    });
  });
}
