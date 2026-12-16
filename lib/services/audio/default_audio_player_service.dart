// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:anytime/core/environment.dart';
import 'package:anytime/core/utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:anytime/entities/chapter.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/persistable.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/entities/sleep.dart';
import 'package:anytime/entities/transcript.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/services/settings/settings_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:anytime/state/persistent_state.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/state/transcript_state_event.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:collection/collection.dart';
import 'package:just_audio/just_audio.dart';
import 'package:logging/logging.dart';
import 'package:mp3_info/mp3_info.dart';
import 'package:rxdart/rxdart.dart';

const MethodChannel _audioServiceGuardChannel = MethodChannel(
  'uk.me.amugofjava.anytime_podcast_player/audio_service_guard',
);

Future<bool> _defaultEnsureAndroidAudioServiceListener() async {
  try {
    return await _audioServiceGuardChannel.invokeMethod<bool>('ensureListenerAttached') ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// This is the default implementation of [AudioPlayerService].
///
/// This implementation uses the [audio_service](https://pub.dev/packages/audio_service)
/// package to run the audio layer as a service to allow background play, and playback
/// is handled by the [just_audio](https://pub.dev/packages/just_audio) package.
class DefaultAudioPlayerService extends AudioPlayerService {
  static const String browseQueueId = 'queue';
  static const String browseSubscriptionsId = 'subscriptions';
  static const String podcastMediaIdPrefix = 'podcast:';
  static const String episodeMediaIdPrefix = 'episode:';
  static const int maxBrowseItems = 50;
  static const int maxSubscriptionBrowseItems = 200;
  static const int maxSearchItems = 30;
  static const String _extraSearchSupported = 'android.media.browse.SEARCH_SUPPORTED';
  static const String _extraCompletionStatus = 'android.media.extra.PLAYBACK_STATUS';
  static const String _extraCompletionPercentage = 'androidx.media.MediaItem.Extras.COMPLETION_PERCENTAGE';

  static String episodeMediaId(String guid) => '$episodeMediaIdPrefix$guid';
  static String podcastMediaId(String guid) => '$podcastMediaIdPrefix$guid';

  final zeroDuration = const Duration(seconds: 0);
  final log = Logger('DefaultAudioPlayerService');
  final Repository repository;
  final SettingsService settingsService;
  final PodcastService podcastService;
  DownloadService? downloadService;

  late AudioHandler _audioHandler;
  var _initialised = false;
  var _cold = false;
  var _playbackSpeed = 1.0;
  var _trimSilence = false;
  var _volumeBoost = false;
  var _queue = <Episode>[];
  var _queueSortOrder = QueueSortOrder.newestFirst;
  var _sleep = Sleep(type: SleepType.none);
  var _advancingEpisode = false;
  var _uiResumed = false;
  Future<bool> Function()? _ensureAudioServiceListenerCallback;
  StreamSubscription<Object>? _audioServiceAsyncErrorSubscription;

  /// The currently playing episode
  Episode? _currentEpisode;

  /// The currently 'processed' transcript;
  Transcript? _currentTranscript;

  /// Subscription to the position ticker.
  StreamSubscription<int>? _positionSubscription;

  /// Subscription to the sleep ticker.
  StreamSubscription<int>? _sleepSubscription;

  /// Lazy subscription to podcast changes for Android Auto subscriptions browse updates.
  StreamSubscription<Podcast>? _podcastBrowseSubscription;

  /// Stream showing our current playing state.
  final BehaviorSubject<AudioState> _playingState = BehaviorSubject<AudioState>.seeded(AudioState.none);

  /// Ticks whilst playing. Updates our current position within an episode.
  final _durationTicker = Stream<int>.periodic(
    const Duration(milliseconds: 1000),
    (count) => count,
  ).asBroadcastStream();

  /// Ticks twice every second if a time-based sleep has been started.
  final _sleepTicker = Stream<int>.periodic(
    const Duration(milliseconds: 1000),
    (count) => count,
  ).asBroadcastStream();

  /// Stream for the current position of the playing track.
  final _playPosition = BehaviorSubject<PositionState>();

  /// Stream the current playing episode
  final _episodeEvent = BehaviorSubject<Episode?>(sync: true);

  /// Stream transcript events such as search filters and updates.
  final _transcriptEvent = BehaviorSubject<TranscriptState>(sync: true);

  /// Stream for the last audio error as an integer code.
  final _playbackError = PublishSubject<int>();

  final _queueState = BehaviorSubject<QueueListState>();
  final _queueLoaded = Completer<void>();

  final _sleepState = BehaviorSubject<Sleep>();
  final Map<String, BehaviorSubject<Map<String, dynamic>>> _browseChildrenSubjects =
      <String, BehaviorSubject<Map<String, dynamic>>>{};
  Future<void>? _coldRestoreFuture;

  DefaultAudioPlayerService({
    required this.repository,
    required this.settingsService,
    required this.podcastService,
    this.downloadService,
    AudioHandler? audioHandler,
    Future<bool> Function()? ensureAudioServiceListener,
    Stream<Object>? audioServiceAsyncErrors,
  }) {
    _listenRepositoryEpisodeEvents();

    if (audioHandler != null) {
      _audioHandler = audioHandler;
      _initialised = true;
      _ensureAudioServiceListenerCallback = ensureAudioServiceListener;
      if (audioServiceAsyncErrors != null) {
        _listenAudioServiceAsyncErrors(audioServiceAsyncErrors);
      }
      _handleAudioServiceTransitions();
      _loadQueue();
      return;
    }

    _ensureAudioServiceListenerCallback = ensureAudioServiceListener ?? _defaultEnsureAndroidAudioServiceListener;

    AudioService.init(
      builder: () => _DefaultAudioPlayerHandler(
        service: this,
        repository: repository,
        settings: settingsService,
        podcastService: podcastService,
      ),
      config: const AudioServiceConfig(
        androidResumeOnClick: true,
        androidNotificationChannelName: 'Anytime Podcast Player',
        androidNotificationIcon: 'drawable/ic_stat_name',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: true,
        rewindInterval: Duration(seconds: 10),
        fastForwardInterval: Duration(seconds: 30),
        androidBrowsableRootExtras: <String, dynamic>{
          AndroidContentStyle.supportedKey: true,
          AndroidContentStyle.playableHintKey: AndroidContentStyle.listItemHintValue,
          AndroidContentStyle.browsableHintKey: AndroidContentStyle.listItemHintValue,
          _extraSearchSupported: true,
        },
      ),
    ).then((value) {
      _audioHandler = value;
      _initialised = true;
      _listenAudioServiceAsyncErrors(audioServiceAsyncErrors ?? AudioService.asyncError);
      _handleAudioServiceTransitions();
      _loadQueue();
    }).catchError((Object e, StackTrace s) {
      log.warning('Failed to initialise audio service', e, s);
      if (!_queueLoaded.isCompleted) {
        _queueLoaded.complete();
      }
    });
  }

  void _listenAudioServiceAsyncErrors(Stream<Object> errors) {
    _audioServiceAsyncErrorSubscription?.cancel();
    _audioServiceAsyncErrorSubscription = errors.listen((error) {
      log.warning('AudioService async error: $error');
      unawaited(_ensureAudioServiceListener());
    });
  }

  Future<bool> _ensureAudioServiceListener({
    bool resyncMediaItem = true,
    bool resyncPlaybackState = true,
  }) async {
    final callback = _ensureAudioServiceListenerCallback;
    if (callback == null) {
      return false;
    }

    var reattached = false;
    try {
      reattached = await callback();
    } catch (e, s) {
      log.warning('Failed to verify Android AudioService listener state', e, s);
      return false;
    }

    if (reattached) {
      log.warning('Reattached detached Android AudioService listener');
      _resyncAudioServiceState(
        resyncMediaItem: resyncMediaItem,
        resyncPlaybackState: resyncPlaybackState,
      );
    }

    return reattached;
  }

  void _resyncAudioServiceState({
    required bool resyncMediaItem,
    required bool resyncPlaybackState,
  }) {
    if (!_initialised) {
      return;
    }

    final handler = _audioHandler;
    if (handler is! BaseAudioHandler) {
      return;
    }

    final currentState = handler.playbackState.valueOrNull;
    final processingState = currentState?.processingState;
    final isActiveState = processingState == AudioProcessingState.ready ||
        processingState == AudioProcessingState.buffering ||
        processingState == AudioProcessingState.loading;
    if (!isActiveState) {
      return;
    }

    if (resyncMediaItem) {
      final currentItem = handler.mediaItem.valueOrNull;
      if (currentItem != null && !handler.mediaItem.isClosed) {
        handler.mediaItem.add(currentItem);
      }
    }

    if (resyncPlaybackState && !handler.playbackState.isClosed) {
      if (handler is _DefaultAudioPlayerHandler) {
        handler._broadcastPlaybackState();
      } else if (currentState != null) {
        handler.playbackState.add(currentState);
      }
    }
  }

  void _listenRepositoryEpisodeEvents() {
    repository.episodeListener.listen((event) async {
      if (event is EpisodeUpdateState) {
        final updated = event.episode;
        var changed = false;
        var removedFromQueue = false;

        final index = _queue.indexWhere((e) => e.guid == updated.guid);
        if (index >= 0) {
          if (updated.played) {
            _queue.removeAt(index);
            removedFromQueue = true;
          } else {
            _queue[index] = updated;
          }
          changed = true;
        }

        if (_currentEpisode?.guid == updated.guid) {
          _currentEpisode!.downloadState = updated.downloadState;
          _currentEpisode!.downloadPercentage = updated.downloadPercentage;
          _currentEpisode!.downloadTaskId = updated.downloadTaskId;
          _currentEpisode!.filepath = updated.filepath;
          _currentEpisode!.filename = updated.filename;
          _currentEpisode!.played = updated.played;
          changed = true;
        }

        if (changed) {
          _updateQueueState();
          if (removedFromQueue) {
            await podcastService.saveQueue(_queue);
          }
        }

        final pguid = updated.pguid;
        if (pguid != null && pguid.isNotEmpty) {
          _notifyBrowseChildrenChanged([podcastMediaId(pguid)]);
        }
      } else if (event is EpisodeDeleteState) {
        final before = _queue.length;
        _queue.removeWhere((e) => e.guid == event.episode.guid);
        if (_queue.length != before) {
          _updateQueueState();
          await podcastService.saveQueue(_queue);
        }

        final pguid = event.episode.pguid;
        if (pguid != null && pguid.isNotEmpty) {
          _notifyBrowseChildrenChanged([podcastMediaId(pguid)]);
        }
      }
    });
  }

  @override
  Future<void> pause() async {
    await _ensureAudioServiceListener(resyncPlaybackState: false);
    await _audioHandler.pause();
  }

  @override
  Future<void> play() async {
    if (_cold && _currentEpisode != null) {
      _cold = false;

      log.fine('Playing episode from cold ${_currentEpisode?.title}');

      return playEpisode(episode: _currentEpisode!, resume: true);
    } else {
      log.fine('Resuming play ${_currentEpisode?.title}');

      await _ensureAudioServiceListener(resyncPlaybackState: false);
      return _audioHandler.play();
    }
  }

  @override
  Future<void> playEpisode({required Episode episode, bool? resume}) async {
    return _playNextEpisode(episode: episode, resume: resume);
  }

  @override
  Future<void> playLatestEpisode({required Podcast podcast, bool? resume}) async {
    final latestEpisode = await repository.findLatestPlayableEpisode(podcast);

    if (latestEpisode != null) {
      return _playNextEpisode(episode: latestEpisode, resume: resume);
    }
  }

  @override
  Future<void> playNextUnplayedEpisode({required Podcast podcast, bool? resume}) async {
    final nextEpisode = await repository.findNextUnplayedEpisode(podcast);

    if (nextEpisode != null) {
      return _playNextEpisode(episode: nextEpisode, resume: resume);
    }
  }

  @override
  Future<void> addUpNextLatestEpisode({required Podcast podcast}) async {
    final latestEpisode = await repository.findLatestPlayableEpisode(podcast);

    if (latestEpisode != null && !_queue.any((e) => e.guid == latestEpisode.guid)) {
      return addUpNextEpisode(latestEpisode);
    }
  }

  @override
  Future<void> addUpNextUnplayedEpisode({required Podcast podcast, bool? resume}) async {
    final nextEpisode = await repository.findNextUnplayedEpisode(podcast);

    if (nextEpisode != null && !_queue.any((e) => e.guid == nextEpisode.guid)) {
      return addUpNextEpisode(nextEpisode);
    }
  }

  /// Called by the client (UI), or when we move to a different episode within the queue, to play an episode.
  ///
  /// If we have a downloaded copy of the requested episode we will use that; otherwise we will stream the
  /// episode directly.
  Future<void> _playNextEpisode({required Episode episode, bool? resume, bool autoAdvance = false}) async {
    if (episode.guid != '' && _initialised) {
      final uri = await _generateEpisodeUri(episode);
      if (uri == null || uri.isEmpty) {
        log.fine('ERROR: Attempting to play an episode with no URI');
        return;
      }

      log.info('Playing new episode ${episode.id} - ${episode.title} from position ${episode.position}');
      log.fine(' - $uri');

      _cold = false;
      _playingState.add(AudioState.buffering);
      _playbackSpeed = settingsService.playbackSpeed;
      _trimSilence = settingsService.trimSilence;
      _volumeBoost = settingsService.volumeBoost;

      // If we are currently playing a track - save the position of the current
      // track before switching to the next.
      var currentState = _audioHandler.playbackState.value.processingState;

      log.fine(
          'Current playback state is $currentState. Speed = $_playbackSpeed. Trim = $_trimSilence. Volume Boost = $_volumeBoost}');

      if (currentState == AudioProcessingState.ready) {
        await _saveCurrentEpisodePosition();
      } else if (currentState == AudioProcessingState.loading) {
        _audioHandler.stop();
      }

      // Current episode is saved. Now we re-point the current episode to the new one passed in.
      _currentEpisode = episode;
      _currentEpisode!.played = false;

      if (_currentEpisode!.position == 0 &&
          _currentEpisode!.pguid != null &&
          _currentEpisode!.pguid!.isNotEmpty) {
        final podcast = await repository.findPodcastByGuid(_currentEpisode!.pguid!, withEpisodes: false);
        if (podcast != null && podcast.skipBeginningSeconds > 0) {
          _currentEpisode!.position = podcast.skipBeginningSeconds * 1000;
        }
      }

      await _clearPersistentState();

      /// Update the state of the queue.
      _updateQueueState();
      _updateEpisodeState();

      /// And the position of our current episode.
      _broadcastEpisodePosition(_currentEpisode!);

      try {
        // Load ancillary items
        _loadEpisodeAncillaryItems();

        await _ensureAudioServiceListener(resyncMediaItem: false, resyncPlaybackState: false);
        await _audioHandler.playMediaItem(_episodeToMediaItem(_currentEpisode!, uri, autoAdvance: autoAdvance));

        final mediaItem = _audioHandler.mediaItem.value;
        final mediaDuration = mediaItem?.duration?.inSeconds ?? 0;
        if (mediaDuration > 0 && _mediaMatchesCurrent(mediaItem)) {
          _currentEpisode!.duration = mediaDuration;
        }

        await repository.saveEpisode(_currentEpisode!);
        _onUpdatePosition();
      } catch (e) {
        log.fine('Error during playback');
        log.fine(e.toString());

        _playingState.add(AudioState.error);
        _playingState.add(AudioState.stopped);

        await _audioHandler.stop();
      }
    } else {
      log.fine('ERROR: Attempting to play an empty episode');
    }
  }

  @override
  Future<void> rewind() => _audioHandler.rewind();

  @override
  Future<void> fastForward() => _audioHandler.fastForward();

  @override
  Future<void> nextEpisode() async {
    if (!_initialised || _currentEpisode == null || _advancingEpisode) {
      return;
    }

    final hasMoreEpisodes = _queue.any((e) => e.guid != _currentEpisode?.guid);
    if (!hasMoreEpisodes) {
      return;
    }

    _advancingEpisode = true;
    try {
      _stopPositionTicker();
      if (_sleep.type == SleepType.episode) {
        _stopSleepTicker();
      }

      await _completeAndAdvance(stopIfEmpty: false);
    } finally {
      _advancingEpisode = false;
    }
  }

  @override
  Future<void> seek({required int position}) async {
    if (!_initialised) {
      return;
    }

    final duration = _resolveCurrentDuration();
    var p = Duration(seconds: position);
    var complete = p.inSeconds > 0 ? (duration.inSeconds / p.inSeconds) * 100 : 0;

    // Pause the ticker whilst we seek to prevent jumpy UI.
    _positionSubscription?.pause();

    _updateChapter(p.inSeconds, duration.inSeconds);

    _playPosition.add(PositionState(
      position: p,
      length: duration,
      percentage: complete.toInt(),
      episode: _currentEpisode,
      buffering: true,
    ));

    await _audioHandler.seek(Duration(seconds: position));

    _onUpdatePosition();
    _positionSubscription?.resume();
  }

  @override
  Future<void> setPlaybackSpeed(double speed) => _audioHandler.setSpeed(speed);

  @override
  Future<void> addUpNextEpisode(Episode episode) async {
    log.fine('addUpNextEpisode Adding ${episode.title} - ${episode.guid}');

    await _queueLoaded.future;

    if (!_queue.any((element) => element.guid == episode.guid)) {
      final needsDownload = episode.downloadState != DownloadState.downloaded &&
          episode.downloadState != DownloadState.downloading &&
          episode.downloadState != DownloadState.queued &&
          downloadService != null;

      var needsSave = false;
      if (episode.played) {
        episode.played = false;
        needsSave = true;
      }

      if (needsDownload) {
        episode.downloadState = DownloadState.queued;
        episode.downloadPercentage = 0;
        needsSave = true;
      }

      if (needsSave) {
        episode = await repository.saveEpisode(episode);
      }

      _queue.add(episode);
      final favouriteGuids = await _loadFavouritePodcastGuids();
      sortQueueEpisodes(_queue, _queueSortOrder, favouritePodcastGuids: favouriteGuids);
      _updateQueueState();
      await podcastService.saveQueue(_queue);

      if (needsDownload) {
        final ok = await downloadService!.downloadEpisode(episode);
        final stillQueued = _queue.any((e) => e.guid == episode.guid);

        if (!stillQueued) {
          final stored = (await repository.findEpisodeByGuid(episode.guid)) ?? episode;
          if (stored.downloadState != DownloadState.none || stored.queueAfterDownload) {
            await podcastService.deleteDownload(stored);
          }
        } else if (!ok) {
          episode.downloadState = DownloadState.none;
          await repository.saveEpisode(episode);
          _updateQueueState();
        }
      }
    }
  }

  @override
  Future<bool> removeUpNextEpisode(Episode episode) async {
    var removed = false;
    log.fine('removeUpNextEpisode Removing ${episode.title} - ${episode.guid}');

    await _queueLoaded.future;

    final isCurrent = _currentEpisode?.guid == episode.guid;
    final i = _queue.indexWhere((element) => element.guid == episode.guid);

    if (i >= 0) {
      removed = true;
      _queue.removeAt(i);
    }

    if (isCurrent) {
      _currentEpisode = null;
      _cold = false;
      _playingState.add(AudioState.stopped);
      _updateEpisodeState();
    }

    if (removed || isCurrent) {
      _updateQueueState();
    }

    if (isCurrent) {
      await _clearPersistentState();
      await _audioHandler.stop();
    }

    if (removed) {
      await podcastService.saveQueue(_queue);
    }

    final stored = (await repository.findEpisodeByGuid(episode.guid)) ?? episode;
    if (stored.downloadState != DownloadState.none || stored.queueAfterDownload) {
      await podcastService.deleteDownload(stored);
    }

    return removed;
  }

  @override
  Future<bool> moveUpNextEpisode(Episode episode, int oldIndex, int newIndex) async {
    var moved = false;
    log.fine('moveUpNextEpisode Moving ${episode.title} - ${episode.guid} from $oldIndex to $newIndex');

    var oldEpisode = _queue.removeAt(oldIndex);

    _queue.insert(newIndex, oldEpisode);
    _updateQueueState();
    await podcastService.saveQueue(_queue);

    return moved;
  }

  @override
  Future<void> clearUpNext() async {
    await _queueLoaded.future;

    final episodesToRemove = List<Episode>.from(_queue);
    final removesCurrent =
        _currentEpisode != null && episodesToRemove.any((e) => e.guid == _currentEpisode!.guid);

    _queue.clear();
    if (removesCurrent) {
      _currentEpisode = null;
      _cold = false;
      _playingState.add(AudioState.stopped);
      _updateEpisodeState();
    }
    _updateQueueState();
    if (removesCurrent) {
      await _clearPersistentState();
      await _audioHandler.stop();
    }
    await podcastService.saveQueue(_queue);

    for (final ep in episodesToRemove) {
      final stored = (await repository.findEpisodeByGuid(ep.guid)) ?? ep;
      if (stored.downloadState != DownloadState.none || stored.queueAfterDownload) {
        await podcastService.deleteDownload(stored);
      }
    }
  }

  @override
  Future<void> removePodcastEpisodes(String pguid) async {
    await _queueLoaded.future;

    final isCurrent = _currentEpisode?.pguid == pguid;
    if (isCurrent) {
      _currentEpisode = null;
      _cold = false;
      _playingState.add(AudioState.stopped);
      _updateEpisodeState();
    }

    final beforeLength = _queue.length;
    _queue.removeWhere((e) => e.pguid == pguid);
    final removed = _queue.length != beforeLength;
    if (removed || isCurrent) {
      _updateQueueState();
    }

    if (isCurrent) {
      await _clearPersistentState();
      await _audioHandler.stop();
    }

    if (removed) {
      await podcastService.saveQueue(_queue);
    }

    final podcastEpisodes = await repository.findEpisodesByPodcastGuid(pguid);
    for (final ep in podcastEpisodes) {
      if (ep.downloadState != DownloadState.none || ep.queueAfterDownload) {
        await podcastService.deleteDownload(ep);
      }
    }
  }

  @override
  Future<void> sortUpNext(QueueSortOrder sortOrder) async {
    _queueSortOrder = sortOrder;
    settingsService.queueSortOrder = sortOrder.name;
    final favouriteGuids = await _loadFavouritePodcastGuids();
    sortQueueEpisodes(_queue, sortOrder, favouritePodcastGuids: favouriteGuids);
    _updateQueueState();
    await podcastService.saveQueue(_queue);
  }

  @override
  Future<void> refreshQueueSort() async {
    await _queueLoaded.future;

    if (_queueSortOrder != QueueSortOrder.byPodcast || _queue.isEmpty) {
      return;
    }

    final favouriteGuids = await _loadFavouritePodcastGuids();
    sortQueueEpisodes(_queue, _queueSortOrder, favouritePodcastGuids: favouriteGuids);
    _updateQueueState();
    await podcastService.saveQueue(_queue);
  }

  Future<Set<String>> _loadFavouritePodcastGuids() async {
    if (_queueSortOrder != QueueSortOrder.byPodcast) {
      return const <String>{};
    }

    final subs = await repository.subscriptions();
    return subs.where((p) => p.favourite && p.guid != null).map((p) => p.guid!).toSet();
  }

  @override
  Future<void> stop() async {
    if (_initialised &&
        !_cold &&
        _currentEpisode != null &&
        _audioHandler.playbackState.value.processingState == AudioProcessingState.ready) {
      await _saveCurrentEpisodePosition();
    }
    _currentEpisode = null;
    _cold = false;
    _playingState.add(AudioState.stopped);
    await _clearPersistentState();
    _updateQueueState();
    _updateEpisodeState();
    await _ensureAudioServiceListener(resyncMediaItem: false, resyncPlaybackState: false);
    await _audioHandler.stop();
  }

  @override
  void sleep(Sleep sleep) {
    switch (sleep.type) {
      case SleepType.none:
      case SleepType.episode:
        _stopSleepTicker();
        break;
      case SleepType.time:
        _startSleepTicker();
        break;
    }

    _sleep = sleep;
    _sleepState.sink.add(_sleep);
  }

  void updateCurrentPosition(Episode? e) {
    if (e != null) {
      var duration = Duration(seconds: e.duration);
      var complete = e.position > 0 ? (duration.inSeconds / e.position) * 100 : 0;

      _playPosition.add(PositionState(
        position: Duration(milliseconds: e.position),
        length: duration,
        percentage: complete.toInt(),
        episode: e,
        buffering: false,
      ));
    }
  }

  @override
  Future<void> suspend() async {
    _uiResumed = false;
    _stopPositionTicker();
    await _persistState();
  }

  @override
  Future<Episode?> resume() async {
    _uiResumed = true;

    await _ensureAudioServiceListener();

    /// If _episode is null, we must have stopped whilst still active or we were killed.
    if (_currentEpisode == null) {
      if (_initialised &&
          _audioHandler.mediaItem.value != null &&
          _audioHandler.playbackState.value.processingState != AudioProcessingState.idle) {
        final extras = _audioHandler.mediaItem.value?.extras;

        if (extras != null && extras['eid'] != null) {
          _currentEpisode = await repository.findEpisodeByGuid(extras['eid'] as String);

          if (_currentEpisode != null) {
            _currentEpisode!.position = _audioHandler.playbackState.value.position.inMilliseconds;
          }
        }
      } else {
        await _ensureColdEpisodeRestored();
      }
    }

    if (_currentEpisode != null && _initialised) {
      final playbackState = _audioHandler.playbackState.value;
      final basicState = playbackState.processingState;

      // If we have no state we'll have to assume we stopped whilst suspended.
      if (basicState == AudioProcessingState.idle) {
        /// We will have to assume we have stopped unless restored from cold pause.
        if (_cold) {
          _playingState.add(AudioState.pausing);
          updateCurrentPosition(_currentEpisode);
        } else {
          _playingState.add(AudioState.stopped);
        }
      } else if (basicState == AudioProcessingState.ready) {
        _onUpdatePosition();
        if (playbackState.playing) {
          _playingState.add(AudioState.playing);
          _startPositionTicker();
        } else {
          _playingState.add(AudioState.pausing);
        }
      } else if (basicState == AudioProcessingState.buffering || basicState == AudioProcessingState.loading) {
        _onUpdatePosition();
      }
    }

    _updateQueueState();
    _updateEpisodeState();

    return Future.value(_currentEpisode);
  }

  void _updateEpisodeState() {
    _episodeEvent.sink.add(_currentEpisode);
  }

  void _updateTranscriptState({TranscriptState? state}) {
    if (state == null) {
      if (_currentTranscript != null) {
        _transcriptEvent.sink.add(TranscriptUpdateState(transcript: _currentTranscript!));
      }
    } else {
      _transcriptEvent.sink.add(state);
    }
  }

  void _updateQueueState() {
    _queueState.add(QueueListState(playing: _currentEpisode, queue: _queue, sortOrder: _queueSortOrder));
    _syncAudioHandlerQueue();
    _notifyBrowseChildrenChanged(const [browseQueueId, AudioService.recentRootId]);
  }

  Future<String?> _generateEpisodeUri(Episode episode) async {
    var uri = episode.contentUrl;

    if (episode.downloadState == DownloadState.downloaded) {
      uri = await resolvePath(episode);

      episode.streaming = false;
    }

    return uri;
  }

  int _currentPersistablePositionMs() {
    return _cold ? (_currentEpisode?.position ?? 0) : _audioHandler.playbackState.value.position.inMilliseconds;
  }

  Future<void> _persistState() async {
    if (!_initialised || _currentEpisode == null) {
      return;
    }

    final state = _playingState.value;
    if (state != AudioState.pausing && state != AudioState.playing) {
      return;
    }

    final episode = _currentEpisode!;
    final currentPosition = _currentPersistablePositionMs();

    if (!_cold && _audioHandler.playbackState.value.processingState == AudioProcessingState.ready) {
      final stored = await repository.findEpisodeByGuid(episode.guid);
      if (stored != null && stored.played) {
        return;
      }

      if (stored != null) {
        if (currentPosition != stored.position) {
          stored.position = currentPosition;
          await repository.saveEpisode(stored);
        }
        syncSavedPosition(stored.guid, currentPosition);
      }
    }

    if (_currentEpisode?.guid == episode.guid && !_currentEpisode!.played && episode.id != null) {
      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: episode.id!,
        position: currentPosition,
        state: LastState.paused,
      ));
    }
  }

  Future<void> persistPausedState({int? positionMs}) async {
    if (!_initialised || _currentEpisode == null || _currentEpisode!.played || _currentEpisode!.id == null) {
      return;
    }

    try {
      final currentPosition = positionMs ?? _currentPersistablePositionMs();
      await PersistentState.persistState(Persistable(
        pguid: '',
        episodeId: _currentEpisode!.id!,
        position: currentPosition,
        state: LastState.paused,
      ));
    } catch (e, s) {
      log.warning('Failed to persist paused state', e, s);
    }
  }

  void syncSavedPosition(String guid, int positionMs) {
    var changed = false;
    if (_currentEpisode?.guid == guid && _currentEpisode!.position != positionMs) {
      _currentEpisode!.position = positionMs;
      changed = true;
    }
    final index = _queue.indexWhere((e) => e.guid == guid);
    if (index >= 0 && _queue[index].position != positionMs) {
      _queue[index].position = positionMs;
      changed = true;
    }
    if (changed) {
      _updateQueueState();
      if (_currentEpisode?.guid == guid) {
        updateCurrentPosition(_currentEpisode);
      }
    }
  }

  Future<void> _clearPersistentState() async {
    try {
      await PersistentState.clearState();
    } catch (_) {}
  }

  Future<void> _ensureColdEpisodeRestored() {
    if (_currentEpisode != null) {
      return Future<void>.value();
    }
    return _coldRestoreFuture ??= _restoreColdEpisode().whenComplete(() {
      _coldRestoreFuture = null;
    });
  }

  Future<void> _restoreColdEpisode() async {
    try {
      final ps = await PersistentState.fetchState();
      if (ps.state != LastState.paused) {
        return;
      }

      final episode = await repository.findEpisodeById(ps.episodeId);
      if (episode == null || episode.played) {
        await _clearPersistentState();
        return;
      }

      if (ps.position > 0) {
        episode.position = ps.position;
      }
      _currentEpisode = episode;
      _cold = true;
      _playingState.add(AudioState.pausing);
      updateCurrentPosition(_currentEpisode);

      final idx = _queue.indexWhere((e) => e.guid == episode.guid);
      if (idx >= 0) {
        _queue[idx] = episode;
      }
      _updateQueueState();
      _updateEpisodeState();
    } catch (e, s) {
      log.warning('Failed to restore cold episode state', e, s);
    }
  }

  String? _firstNonEmpty(String? a, [String? b, String? c]) {
    if (a != null && a.isNotEmpty) return a;
    if (b != null && b.isNotEmpty) return b;
    if (c != null && c.isNotEmpty) return c;
    return null;
  }

  Uri? _parseArtUri(String? url) {
    if (url == null || url.isEmpty) {
      return null;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null || !parsed.hasScheme) {
      return null;
    }
    return parsed;
  }

  List<Episode> _browseQueueEpisodes() {
    if (_currentEpisode != null && !_queue.any((e) => e.guid == _currentEpisode!.guid)) {
      return <Episode>[_currentEpisode!, ..._queue];
    }
    return List<Episode>.from(_queue);
  }

  int? get currentBrowseQueueIndex {
    final current = _currentEpisode;
    if (current == null) {
      return null;
    }
    final idx = _browseQueueEpisodes().take(maxBrowseItems).toList().indexWhere((e) => e.guid == current.guid);
    return idx >= 0 ? idx : null;
  }

  void _notifyBrowseChildrenChanged(Iterable<String> parentIds) {
    for (final parentId in parentIds) {
      final subject = _browseChildrenSubjects[parentId];
      if (subject != null && !subject.isClosed) {
        subject.add(const <String, dynamic>{});
      }
    }
  }

  void _syncAudioHandlerQueue() {
    if (!_initialised) {
      return;
    }

    final items = _browseQueueEpisodes().take(maxBrowseItems).map((e) => _episodeToBrowseMediaItem(e)).toList();
    _audioHandler.updateQueue(items);
  }

  MediaItem _episodeToBrowseMediaItem(Episode episode, {String? fallbackArtUrl}) {
    final artUrl = _firstNonEmpty(episode.imageUrl, episode.thumbImageUrl, fallbackArtUrl);

    final int completionStatus;
    double? completionPercentage;
    if (episode.played) {
      completionStatus = 2;
    } else if (episode.position > 0) {
      completionStatus = 1;
      if (episode.duration > 0) {
        completionPercentage = (episode.position / (episode.duration * 1000.0)).clamp(0.0, 1.0);
      }
    } else {
      completionStatus = 0;
    }

    return MediaItem(
      id: episodeMediaId(episode.guid),
      title: episode.title ?? 'Unknown Title',
      album: episode.podcast,
      artist: episode.podcast ?? episode.author,
      duration: episode.duration > 0 ? Duration(seconds: episode.duration) : null,
      artUri: _parseArtUri(artUrl),
      playable: true,
      extras: <String, dynamic>{
        _extraCompletionStatus: completionStatus,
        if (completionPercentage != null) _extraCompletionPercentage: completionPercentage,
      },
    );
  }

  Future<List<MediaItem>> getBrowseChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    if (parentMediaId == AudioService.browsableRootId) {
      return const <MediaItem>[
        MediaItem(
          id: browseQueueId,
          title: 'Queue',
          playable: false,
        ),
        MediaItem(
          id: browseSubscriptionsId,
          title: 'Subscriptions',
          playable: false,
        ),
      ];
    }

    if (parentMediaId == AudioService.recentRootId) {
      await _queueLoaded.future;
      await _ensureColdEpisodeRestored();
      final recent = _currentEpisode ?? (_queue.isNotEmpty ? _queue.first : null);
      if (recent == null) {
        return const <MediaItem>[];
      }
      return <MediaItem>[_episodeToBrowseMediaItem(recent)];
    }

    if (parentMediaId == browseQueueId) {
      await _queueLoaded.future;
      await _ensureColdEpisodeRestored();
      return _browseQueueEpisodes().take(maxBrowseItems).map((e) => _episodeToBrowseMediaItem(e)).toList();
    }

    if (parentMediaId == browseSubscriptionsId) {
      final subs = await repository.subscriptions();
      final sorted = subs.where((p) => p.guid != null && p.guid!.isNotEmpty).toList()
        ..sort((a, b) {
          if (a.favourite != b.favourite) {
            return a.favourite ? -1 : 1;
          }
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });

      return sorted.take(maxSubscriptionBrowseItems).map((p) {
        final artUrl = _firstNonEmpty(p.imageUrl, p.thumbImageUrl);
        return MediaItem(
          id: podcastMediaId(p.guid!),
          title: p.title,
          artUri: _parseArtUri(artUrl),
          playable: false,
        );
      }).toList();
    }

    if (parentMediaId.startsWith(podcastMediaIdPrefix)) {
      final pguid = parentMediaId.substring(podcastMediaIdPrefix.length);
      if (pguid.isEmpty) {
        return const <MediaItem>[];
      }

      final podcast = await repository.findPodcastByGuid(pguid, withEpisodes: false);
      var episodes = await repository.findEpisodesByPodcastGuid(
        pguid,
        filter: PodcastEpisodeFilter.notPlayed,
        sort: podcast?.sort ?? PodcastEpisodeSort.none,
      );

      if (episodes.isEmpty) {
        episodes = await repository.findEpisodesByPodcastGuid(
          pguid,
          filter: PodcastEpisodeFilter.none,
          sort: podcast?.sort ?? PodcastEpisodeSort.none,
        );
      }

      final fallbackArtUrl = _firstNonEmpty(podcast?.imageUrl, podcast?.thumbImageUrl);

      return episodes
          .take(maxBrowseItems)
          .map((e) => _episodeToBrowseMediaItem(e, fallbackArtUrl: fallbackArtUrl))
          .toList();
    }

    return const <MediaItem>[];
  }

  ValueStream<Map<String, dynamic>> subscribeToBrowseChildren(String parentMediaId) {
    final subject = _browseChildrenSubjects.putIfAbsent(
      parentMediaId,
      () => BehaviorSubject<Map<String, dynamic>>(),
    );

    if (parentMediaId == browseSubscriptionsId && _podcastBrowseSubscription == null) {
      final stream = repository.podcastListener;
      final listenStream = (stream is ValueStream<Podcast> && stream.hasValue) ? stream.skip(1) : stream;
      _podcastBrowseSubscription = listenStream.listen((podcast) {
        _notifyBrowseChildrenChanged([
          browseSubscriptionsId,
          if (podcast.guid != null && podcast.guid!.isNotEmpty) podcastMediaId(podcast.guid!),
        ]);
      });
    }

    return subject.stream;
  }

  Future<MediaItem?> getBrowseMediaItem(String mediaId) async {
    if (mediaId == browseQueueId) {
      return const MediaItem(
        id: browseQueueId,
        title: 'Queue',
        playable: false,
      );
    }

    if (mediaId == browseSubscriptionsId) {
      return const MediaItem(
        id: browseSubscriptionsId,
        title: 'Subscriptions',
        playable: false,
      );
    }

    if (mediaId.startsWith(podcastMediaIdPrefix)) {
      final pguid = mediaId.substring(podcastMediaIdPrefix.length);
      if (pguid.isEmpty) {
        return null;
      }
      final podcast = await repository.findPodcastByGuid(pguid, withEpisodes: false);
      if (podcast == null) {
        return null;
      }
      final artUrl = _firstNonEmpty(podcast.imageUrl, podcast.thumbImageUrl);
      return MediaItem(
        id: podcastMediaId(pguid),
        title: podcast.title,
        artUri: _parseArtUri(artUrl),
        playable: false,
      );
    }

    if (mediaId.startsWith(episodeMediaIdPrefix)) {
      final guid = mediaId.substring(episodeMediaIdPrefix.length);
      if (guid.isEmpty) {
        return null;
      }
      await _queueLoaded.future;
      await _ensureColdEpisodeRestored();
      Episode? episode;
      if (_currentEpisode?.guid == guid) {
        episode = _currentEpisode;
      } else {
        episode = _queue.firstWhereOrNull((e) => e.guid == guid) ?? await repository.findEpisodeByGuid(guid);
      }
      if (episode == null) {
        return null;
      }

      String? fallbackArtUrl;
      if (_firstNonEmpty(episode.imageUrl, episode.thumbImageUrl) == null &&
          episode.pguid != null &&
          episode.pguid!.isNotEmpty) {
        final podcast = await repository.findPodcastByGuid(episode.pguid!, withEpisodes: false);
        fallbackArtUrl = _firstNonEmpty(podcast?.imageUrl, podcast?.thumbImageUrl);
      }
      return _episodeToBrowseMediaItem(episode, fallbackArtUrl: fallbackArtUrl);
    }

    return null;
  }

  Future<void> playFromMediaId(String mediaId, [Map<String, dynamic>? extras]) async {
    await _queueLoaded.future;
    await _ensureColdEpisodeRestored();

    if (mediaId.startsWith(episodeMediaIdPrefix)) {
      final guid = mediaId.substring(episodeMediaIdPrefix.length);
      if (guid.isEmpty) {
        return;
      }

      if (_currentEpisode?.guid == guid) {
        final processingState =
            _initialised ? _audioHandler.playbackState.value.processingState : AudioProcessingState.idle;
        final isLoadedInPlayer = processingState == AudioProcessingState.ready ||
            processingState == AudioProcessingState.loading ||
            processingState == AudioProcessingState.buffering;
        if (isLoadedInPlayer) {
          if (!_audioHandler.playbackState.value.playing) {
            await _audioHandler.play();
          }
          return;
        }
        _cold = false;
        await playEpisode(episode: _currentEpisode!, resume: true);
        return;
      }

      final episode = _queue.firstWhereOrNull((e) => e.guid == guid) ?? await repository.findEpisodeByGuid(guid);
      if (episode != null) {
        await playEpisode(episode: episode, resume: true);
      }
      return;
    }

    if (mediaId.startsWith(podcastMediaIdPrefix)) {
      final pguid = mediaId.substring(podcastMediaIdPrefix.length);
      if (pguid.isEmpty) {
        return;
      }
      final podcast = await repository.findPodcastByGuid(pguid, withEpisodes: false);
      if (podcast != null) {
        final episode =
            await repository.findNextUnplayedEpisode(podcast) ?? await repository.findLatestPlayableEpisode(podcast);
        if (episode != null) {
          await playEpisode(episode: episode, resume: true);
        }
      }
    }
  }

  Future<void> skipToQueueItem(int index) async {
    await _queueLoaded.future;
    await _ensureColdEpisodeRestored();

    final items = _browseQueueEpisodes();
    if (index >= 0 && index < items.length) {
      await playFromMediaId(episodeMediaId(items[index].guid));
    }
  }

  Future<void> playFromIdle() async {
    await _queueLoaded.future;
    await _ensureColdEpisodeRestored();

    if (_currentEpisode != null) {
      _cold = false;
      await playEpisode(episode: _currentEpisode!, resume: true);
    } else if (_queue.isNotEmpty) {
      await playEpisode(episode: _queue.first, resume: true);
    }
  }

  Future<List<MediaItem>> searchBrowseMediaItems(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    await _queueLoaded.future;
    await _ensureColdEpisodeRestored();

    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) {
      return _browseQueueEpisodes().take(maxSearchItems).map((e) => _episodeToBrowseMediaItem(e)).toList();
    }

    final results = <MediaItem>[];
    final seenGuids = <String>{};

    void addMatch(Episode episode, {String? fallbackArtUrl}) {
      if (results.length >= maxSearchItems || episode.guid.isEmpty) {
        return;
      }
      if (seenGuids.add(episode.guid)) {
        results.add(_episodeToBrowseMediaItem(episode, fallbackArtUrl: fallbackArtUrl));
      }
    }

    for (final episode in _browseQueueEpisodes()) {
      final title = (episode.title ?? '').toLowerCase();
      final podcast = (episode.podcast ?? '').toLowerCase();
      if (title.contains(normalized) || podcast.contains(normalized)) {
        addMatch(episode);
      }
    }

    if (results.length >= maxSearchItems) {
      return results;
    }

    final subs = await repository.subscriptions();
    final podcastArtByGuid = <String, String?>{};
    for (final podcast in subs) {
      final pguid = podcast.guid;
      if (pguid == null || pguid.isEmpty) {
        continue;
      }
      final artUrl = _firstNonEmpty(podcast.imageUrl, podcast.thumbImageUrl);
      podcastArtByGuid[pguid] = artUrl;

      if (podcast.title.toLowerCase().contains(normalized)) {
        var episodes = await repository.findEpisodesByPodcastGuid(
          pguid,
          filter: PodcastEpisodeFilter.notPlayed,
          sort: podcast.sort,
        );
        if (episodes.isEmpty) {
          episodes = await repository.findEpisodesByPodcastGuid(
            pguid,
            filter: PodcastEpisodeFilter.none,
            sort: podcast.sort,
          );
        }
        for (final episode in episodes) {
          addMatch(episode, fallbackArtUrl: artUrl);
          if (results.length >= maxSearchItems) {
            return results;
          }
        }
      }
    }

    final allEpisodes = await repository.findAllEpisodes();
    final matchingUnplayed = <Episode>[];
    final matchingPlayed = <Episode>[];
    for (final episode in allEpisodes) {
      if (seenGuids.contains(episode.guid)) {
        continue;
      }
      final title = (episode.title ?? '').toLowerCase();
      final podcast = (episode.podcast ?? '').toLowerCase();
      if (title.contains(normalized) || podcast.contains(normalized)) {
        if (episode.played) {
          matchingPlayed.add(episode);
        } else {
          matchingUnplayed.add(episode);
        }
      }
    }

    for (final episode in matchingUnplayed) {
      addMatch(episode, fallbackArtUrl: podcastArtByGuid[episode.pguid]);
      if (results.length >= maxSearchItems) {
        return results;
      }
    }
    for (final episode in matchingPlayed) {
      addMatch(episode, fallbackArtUrl: podcastArtByGuid[episode.pguid]);
      if (results.length >= maxSearchItems) {
        return results;
      }
    }

    return results;
  }

  Future<void> playFromSearch(String query, [Map<String, dynamic>? extras]) async {
    if (query.trim().isEmpty) {
      await playFromIdle();
      return;
    }

    final results = await searchBrowseMediaItems(query, extras);
    if (results.isNotEmpty) {
      await playFromMediaId(results.first.id);
    }
  }

  @override
  Future<void> trimSilence(bool trim) {
    return _audioHandler.customAction('trim', <String, dynamic>{
      'value': trim,
    });
  }

  @override
  Future<void> volumeBoost(bool boost) {
    return _audioHandler.customAction('boost', <String, dynamic>{
      'value': boost,
    });
  }

  @override
  Future<void> searchTranscript(String search) async {
    search = search.trim();

    final subtitles = _currentEpisode!.transcript!.subtitles.where((subtitle) {
      return subtitle.data!.toLowerCase().contains(search.toLowerCase());
    }).toList();

    _currentTranscript = Transcript(
      id: _currentEpisode!.transcript!.id,
      guid: _currentEpisode!.transcript!.guid,
      filtered: true,
      subtitles: subtitles,
    );

    _updateTranscriptState();
  }

  @override
  Future<void> clearTranscript() async {
    _currentTranscript = _currentEpisode!.transcript;
    _currentTranscript!.filtered = false;

    _updateTranscriptState();
  }

  MediaItem _episodeToMediaItem(Episode episode, String uri, {bool autoAdvance = false}) {
    final artUrl = _firstNonEmpty(episode.imageUrl, episode.thumbImageUrl);

    return MediaItem(
      id: episodeMediaId(episode.guid),
      title: episode.title ?? 'Unknown Title',
      album: episode.podcast,
      artist: episode.author ?? episode.podcast ?? 'Unknown Title',
      artUri: _parseArtUri(artUrl),
      duration: Duration(seconds: episode.duration),
      extras: <String, dynamic>{
        'uri': uri,
        'position': episode.position,
        'downloaded': episode.downloaded,
        'speed': _playbackSpeed,
        'trim': _trimSilence,
        'boost': _volumeBoost,
        'eid': episode.guid,
        'autoAdvance': autoAdvance,
      },
    );
  }

  void _handleAudioServiceTransitions() {
    _audioHandler.playbackState.distinct((previousState, currentState) {
      return previousState.playing == currentState.playing &&
          previousState.processingState == currentState.processingState;
    }).listen((PlaybackState state) {
      switch (state.processingState) {
        case AudioProcessingState.idle:
          _playingState.add(AudioState.none);
          _stopPositionTicker();
          break;
        case AudioProcessingState.loading:
          _playingState.add(AudioState.buffering);
          break;
        case AudioProcessingState.buffering:
          _playingState.add(AudioState.buffering);
          break;
        case AudioProcessingState.ready:
          if (state.playing) {
            _startPositionTicker();
            _playingState.add(AudioState.playing);
          } else {
            _stopPositionTicker();
            _playingState.add(AudioState.pausing);
          }
          break;
        case AudioProcessingState.completed:
          _completed();
          break;
        case AudioProcessingState.error:
          _playingState.add(AudioState.error);
          break;
      }
    });
  }

  Future<void> _loadQueue() async {
    try {
      _queueSortOrder = QueueSortOrder.values.firstWhere(
        (e) => e.name == settingsService.queueSortOrder,
        orElse: () => QueueSortOrder.newestFirst,
      );
      final loadedQueue = await podcastService.loadQueue();
      _queue = loadedQueue.where((e) => !e.played).toList();

      final downloads = await repository.findDownloads();
      for (final downloaded in downloads) {
        if (downloaded.played) {
          await podcastService.deleteDownload(downloaded);
        } else if (!_queue.any((e) => e.guid == downloaded.guid)) {
          _queue.add(downloaded);
        }
      }

      final favouriteGuids = await _loadFavouritePodcastGuids();
      sortQueueEpisodes(_queue, _queueSortOrder, favouritePodcastGuids: favouriteGuids);
      if (_currentEpisode != null) {
        final idx = _queue.indexWhere((e) => e.guid == _currentEpisode!.guid);
        if (idx >= 0) {
          _queue[idx] = _currentEpisode!;
        }
      }
      _updateQueueState();
      await podcastService.saveQueue(_queue);
    } finally {
      if (!_queueLoaded.isCompleted) {
        _queueLoaded.complete();
      }
    }
  }

  Future<void> _completed() async {
    final completedGuid = _currentEpisode?.guid;
    final hasMoreEpisodes = _queue.any((e) => e.guid != completedGuid);

    /// If we have sleep at end of episode enabled and we have more items in the
    /// queue, we do not want to potentially delete the episode when we reach
    /// the end. When the user continues playback, we'll complete fully and
    /// can delete the episode.
    final sleepy = _sleep.type == SleepType.episode && hasMoreEpisodes;

    _stopPositionTicker();

    if (sleepy) {
      log.fine('Sleeping at end of episode ${_currentEpisode?.title}');

      await _audioHandler.customAction('sleep');
      _playingState.add(AudioState.pausing);
      _stopSleepTicker();
      return;
    }

    if (_sleep.type == SleepType.episode) {
      _stopSleepTicker();
    }

    await _completeAndAdvance(stopIfEmpty: true);
  }

  Future<void> _completeAndAdvance({required bool stopIfEmpty}) async {
    final completedGuid = _currentEpisode?.guid;
    final completedIndex = completedGuid == null ? -1 : _queue.indexWhere((e) => e.guid == completedGuid);
    final hasMoreEpisodes = _queue.any((e) => e.guid != completedGuid);

    if (!stopIfEmpty && !hasMoreEpisodes) {
      return;
    }

    await _saveCurrentEpisodePosition(complete: true);

    log.fine('We have completed episode ${_currentEpisode?.title}');

    if (_currentEpisode != null && _currentEpisode!.downloadState != DownloadState.none) {
      await podcastService.deleteDownload(_currentEpisode!);
    }

    var queueChanged = false;
    if (completedGuid != null) {
      final before = _queue.length;
      _queue.removeWhere((e) => e.guid == completedGuid);
      queueChanged = _queue.length != before;
    }

    if (_queue.isEmpty) {
      log.fine('Queue is empty so we will stop');

      _queue = <Episode>[];
      _currentEpisode = null;
      _cold = false;
      _playingState.add(AudioState.stopped);
      await _clearPersistentState();

      _updateQueueState();
      _updateEpisodeState();
      await podcastService.saveQueue(_queue);

      await _audioHandler.customAction('queueend');
    } else {
      log.fine('Queue has ${_queue.length} episodes left');
      if (queueChanged) {
        await podcastService.saveQueue(_queue);
      }
      final nextIndex = (completedIndex >= 0 && completedIndex < _queue.length) ? completedIndex : 0;
      final ep = _queue[nextIndex];
      _currentEpisode = null;

      await _playNextEpisode(episode: ep, autoAdvance: true);

      _updateQueueState();
    }
  }

  /// This method is called when audio_service sends a [AudioProcessingState.loading] event.
  void _loadEpisodeAncillaryItems() async {
    final loadingEpisode = _currentEpisode;
    if (loadingEpisode == null) {
      log.fine('_onLoadEpisode: _episode is null - cannot load!');
      return;
    }

    _updateEpisodeState();

    // Chapters
    if (loadingEpisode.streaming) {
      if (loadingEpisode.chaptersUrl != null && loadingEpisode.chaptersUrl!.isNotEmpty) {
        loadingEpisode.chaptersLoading = true;
        loadingEpisode.chapters = <Chapter>[];

        _updateEpisodeState();

        _onUpdatePosition();

        log.fine('Loading chapters from ${loadingEpisode.chaptersUrl}');

        final chapters = await podcastService.loadChaptersByUrl(url: loadingEpisode.chaptersUrl!);
        if (_currentEpisode?.guid != loadingEpisode.guid) {
          return;
        }
        loadingEpisode.chapters = chapters;
        loadingEpisode.chaptersLoading = false;
      } else if (loadingEpisode.contentUrl != null) {
        try {
          var mp3Info = await MP3Processor.fromUri(loadingEpisode.contentUrl!);
          if (_currentEpisode?.guid != loadingEpisode.guid) {
            return;
          }

          if (mp3Info.id3?.chapters != null) {
            final chapters = <Chapter>[];

            for (var chapter in mp3Info.id3!.chapters) {
              double startSeconds = chapter.startTime / 1000.0;
              double endSeconds = 0.0;

              if (chapter.endTime != null) {
                endSeconds = chapter.endTime! / 1000.0;
              }

              chapters.add(Chapter(
                title: chapter.title ?? '',
                imageUrl: null,
                startTime: startSeconds,
                endTime: endSeconds,
              ));
            }

            loadingEpisode.chapters = chapters;
          }
        } catch (e) {
          log.fine('Could not read ID3 chapters from stream: $e');
        }
      }

      if (_currentEpisode?.guid != loadingEpisode.guid) {
        return;
      }

      _updateEpisodeState();

      log.fine('We have ${loadingEpisode.chapters.length} chapters');

      final saved = await repository.saveEpisode(loadingEpisode);
      if (_currentEpisode?.guid != loadingEpisode.guid) {
        return;
      }
      _currentEpisode = saved;
    }

    if (_currentEpisode?.guid != loadingEpisode.guid) {
      return;
    }

    if (_currentEpisode!.hasTranscripts) {
      Transcript? transcript;

      if (_currentEpisode!.streaming) {
        var sub = _currentEpisode!.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.vtt);
        sub ??= _currentEpisode!.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.json);
        sub ??= _currentEpisode!.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.subrip);

        if (sub != null) {
          _updateTranscriptState(state: TranscriptLoadingState());

          log.fine('Loading transcript from ${sub.url}');

          transcript = await podcastService.loadTranscriptByUrl(transcriptUrl: sub);

          log.fine('We have ${transcript.subtitles.length} transcript lines');
        }
      } else {
        transcript = await repository.findTranscriptById(_currentEpisode!.transcriptId!);
      }

      if (_currentEpisode?.guid != loadingEpisode.guid) {
        return;
      }

      if (transcript != null) {
        _currentEpisode!.transcript = transcript;
        _currentTranscript = transcript;
        _updateTranscriptState();
      }
    } else {
      _updateTranscriptState(state: TranscriptUnavailableState());
    }

    /// Update the state of the current episode & transcript.
    _updateEpisodeState();

    _onUpdatePosition();
  }

  void _broadcastEpisodePosition(Episode? e) {
    if (e != null) {
      var duration = Duration(seconds: e.duration);
      var complete = e.position > 0 ? (duration.inSeconds / e.position) * 100 : 0;

      _playPosition.add(PositionState(
        position: Duration(milliseconds: e.position),
        length: duration,
        percentage: complete.toInt(),
        episode: e,
        buffering: false,
      ));
    }
  }

  /// Saves the current play position to persistent storage. This enables a
  /// podcast to continue playing where it left off if played at a later
  /// time.
  Future<void> _saveCurrentEpisodePosition({bool complete = false}) async {
    if (_currentEpisode != null) {
      // The episode may have been updated elsewhere - re-fetch it.
      var currentPosition = _audioHandler.playbackState.value.position.inMilliseconds;

      final stored = await repository.findEpisodeByGuid(_currentEpisode!.guid);
      if (stored != null) {
        _currentEpisode = stored;
      }

      if (!complete && _currentEpisode!.played) {
        return;
      }

      log.fine(
          '_saveCurrentEpisodePosition(): Current position is $currentPosition - stored position is ${_currentEpisode!.position} complete is $complete');

      if (complete || currentPosition != _currentEpisode!.position) {
        _currentEpisode!.position = complete ? 0 : currentPosition;
        _currentEpisode!.played = complete;

        _currentEpisode = await repository.saveEpisode(_currentEpisode!);
      }
    } else {
      log.fine(' - Cannot save position as episode is null');
    }
  }

  /// Called when play starts. Each time we receive an event in the stream
  /// we check the current position of the episode from the audio service
  /// and then push that information out via the [_playPosition] stream
  /// to inform our listeners.
  void _startPositionTicker() {
    if (!_uiResumed) {
      return;
    }

    if (_positionSubscription == null) {
      _positionSubscription = _durationTicker.listen((_) {
        _onUpdatePosition();
      });
    } else if (_positionSubscription!.isPaused) {
      _positionSubscription!.resume();
    }
  }

  void _stopPositionTicker() {
    final subscription = _positionSubscription;
    _positionSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
  }

  /// We only want to start the sleep timer ticker when the user has requested a sleep.
  void _startSleepTicker() async {
    _sleepSubscription ??= _sleepTicker.listen((int period) async {
      if (_sleep.type == SleepType.time && DateTime.now().isAfter(_sleep.endTime)) {
        await pause();
        _sleep = Sleep(type: SleepType.none);
        _sleepState.sink.add(_sleep);
        _sleepSubscription?.cancel();
        _sleepSubscription = null;
      } else {
        _sleepState.sink.add(_sleep);
      }
    });
  }

  /// Once we have stopped sleeping we call this method to tidy up the ticker subscription.
  void _stopSleepTicker() async {
    _sleep = Sleep(type: SleepType.none);
    _sleepState.sink.add(_sleep);

    if (_sleepSubscription != null) {
      await _sleepSubscription!.cancel();
      _sleepSubscription = null;
    }
  }

  bool _mediaMatchesCurrent(MediaItem? currentMediaItem) {
    final mediaEid = currentMediaItem?.extras?['eid'] as String?;
    return _currentEpisode == null || mediaEid == null || mediaEid == _currentEpisode!.guid;
  }

  Duration _resolveCurrentDuration([MediaItem? mediaItem]) {
    final currentMediaItem = mediaItem ?? _audioHandler.mediaItem.value;

    if (_mediaMatchesCurrent(currentMediaItem) &&
        currentMediaItem?.duration != null &&
        currentMediaItem!.duration! > Duration.zero) {
      return currentMediaItem.duration!;
    }
    if (_currentEpisode != null && _currentEpisode!.duration > 0) {
      return Duration(seconds: _currentEpisode!.duration);
    }
    return const Duration(seconds: 1);
  }

  void _onUpdatePosition() {
    if (!_initialised) {
      return;
    }

    final playbackState = _audioHandler.playbackState.value;
    final currentMediaItem = _audioHandler.mediaItem.value;
    final mediaMatches = _mediaMatchesCurrent(currentMediaItem);

    final duration = _resolveCurrentDuration(currentMediaItem);
    final position = mediaMatches
        ? playbackState.position
        : Duration(milliseconds: _currentEpisode!.position);
    final complete = position.inSeconds > 0 ? (duration.inSeconds / position.inSeconds) * 100 : 0;
    final buffering = playbackState.processingState == AudioProcessingState.buffering;

    _updateChapter(position.inSeconds, duration.inSeconds);

    _playPosition.add(PositionState(
      position: position,
      length: duration,
      percentage: complete.toInt(),
      episode: _currentEpisode,
      buffering: buffering,
    ));
  }

  /// Calculate our current chapter based on playback position, and if it's different to
  /// the currently stored chapter - update.
  void _updateChapter(int seconds, int duration) {
    if (_currentEpisode == null) {
      log.fine('Warning. Attempting to update chapter information on a null _episode');
    } else if (_currentEpisode!.hasChapters && _currentEpisode!.chaptersAreLoaded) {
      final chapters = _currentEpisode!.chapters.where((element) => element.toc).toList(growable: false);
      var matchedChapter = false;

      for (var chapterPtr = 0; chapterPtr < chapters.length; chapterPtr++) {
        final startTime = chapters[chapterPtr].startTime;
        final endTime = chapterPtr == (chapters.length - 1) ? duration : chapters[chapterPtr + 1].startTime;

        if (seconds >= startTime && seconds < endTime) {
          matchedChapter = true;
          if (chapters[chapterPtr] != _currentEpisode!.currentChapter) {
            _currentEpisode!.currentChapter = chapters[chapterPtr];
            _episodeEvent.sink.add(_currentEpisode);
            break;
          }
        }
      }

      /// If we didn't match a chapter, the time may have been moved outside any chapters. This can often happen
      /// if the first chapter does not start at the start of the episode. Clear the chapter to ensure the chapter
      /// selector reflects this.
      if (!matchedChapter && _currentEpisode!.currentChapter != null) {
        _currentEpisode!.currentChapter = null;
        _episodeEvent.sink.add(_currentEpisode);
      }
    }
  }

  @override
  Episode? get nowPlaying => _currentEpisode;

  /// Get the current playing state
  @override
  Stream<AudioState> get playingState => _playingState.stream;

  Stream<EpisodeState>? get episodeListener => repository.episodeListener;

  @override
  ValueStream<PositionState> get playPosition => _playPosition.stream;

  @override
  ValueStream<Episode?> get episodeEvent => _episodeEvent.stream;

  @override
  Stream<TranscriptState> get transcriptEvent => _transcriptEvent.stream;

  @override
  Stream<int> get playbackError => _playbackError.stream;

  @override
  Stream<QueueListState> get queueState => _queueState.stream;

  @override
  Stream<Sleep> get sleepStream => _sleepState.stream;
}

/// This is the default audio handler used by the [DefaultAudioPlayerService] service.
/// This handles the interaction between the service (via the audio service package) and
/// the underlying player.
class _DefaultAudioPlayerHandler extends BaseAudioHandler with SeekHandler {
  final log = Logger('DefaultAudioPlayerHandler');
  final DefaultAudioPlayerService service;
  final Repository repository;
  final SettingsService settings;
  final PodcastService podcastService;

  static const rewindMillis = 10001;
  static const fastForwardMillis = 30000;
  static const audioGain = 0.8;
  bool _trimSilence = false;

  late AndroidLoudnessEnhancer _androidLoudnessEnhancer;
  AudioPipeline? _audioPipeline;
  late AudioPlayer _player;
  MediaItem? _currentItem;
  bool _itemLoaded = false;
  late final AudioInterruptionController _interruptionController;
  late final Future<void> _audioSessionConfigured;

  static const MediaControl rewindControl = MediaControl(
    androidIcon: 'drawable/ic_action_rewind_10',
    label: 'Rewind',
    action: MediaAction.rewind,
  );

  static const MediaControl fastforwardControl = MediaControl(
    androidIcon: 'drawable/ic_action_fastforward_30',
    label: 'Fastforward',
    action: MediaAction.fastForward,
  );

  static final MediaControl nextEpisodeControl = MediaControl.custom(
    androidIcon: 'drawable/ic_action_skip_next',
    label: 'Next Episode',
    name: 'nextEpisode',
  );

  _DefaultAudioPlayerHandler({
    required this.service,
    required this.repository,
    required this.settings,
    required this.podcastService,
  }) {
    queueTitle.add('Up Next');
    _initPlayer();
  }

  void _initPlayer() {
    _androidLoudnessEnhancer = AndroidLoudnessEnhancer();
    _audioPipeline = AudioPipeline(androidAudioEffects: [_androidLoudnessEnhancer]);
    _player = AudioPlayer(
      audioPipeline: _audioPipeline,
      userAgent: Environment.userAgent(),
      handleInterruptions: false,
      useProxyForRequestHeaders: false,
      audioLoadConfiguration: const AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          backBufferDuration: Duration(seconds: 45),
        ),
      ),
    );

    _interruptionController = AudioInterruptionController(
      isPlayerPlaying: () => _player.playing,
      pausePlayer: () => unawaited(
        _player.pause().catchError((Object e, StackTrace s) {
          log.warning('Failed to pause on audio interruption', e, s);
        }),
      ),
      resumePlayer: () => unawaited(
        _player.play().catchError((Object e, StackTrace s) {
          log.warning('Failed to resume after audio interruption', e, s);
        }),
      ),
      pauseSession: () => unawaited(
        pause().catchError((Object e, StackTrace s) {
          log.warning('Failed to pause playback', e, s);
        }),
      ),
      broadcastState: _broadcastPlaybackState,
    );
    _audioSessionConfigured = _configureAudioSession();

    /// Listen to events from the player itself, transform the player event to an audio service one
    /// and hand it off to the playback state stream only when meaningful state changes.
    _player.playbackEventStream.map((event) => _transformEvent(event)).listen((data) {
      if (playbackState.isClosed) {
        log.warning('WARN: Playback state is already closed.');
      } else {
        final previous = playbackState.valueOrNull;
        if (previous == null || shouldBroadcastPlaybackState(previous, data)) {
          playbackState.add(data);
        }
      }
    }).onError((error) {
      log.fine('Playback error received');
      log.fine(error.toString());

      _interruptionController.clearTransientInterruption();
      _itemLoaded = false;
      _player.stop();
    });
  }

  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(podcastAudioSessionConfiguration);
      session.becomingNoisyEventStream.listen((_) {
        _interruptionController.handleBecomingNoisy();
      });
      session.interruptionEventStream.listen(_interruptionController.handleInterruption);
    } catch (e, s) {
      log.warning('Failed to configure audio session', e, s);
    }
  }

  void _broadcastPlaybackState() {
    if (playbackState.isClosed) {
      log.warning('WARN: Playback state is already closed.');
    } else {
      playbackState.add(_transformEvent(_player.playbackEvent));
    }
  }

  @override
  Future<void> updateQueue(List<MediaItem> queue) async {
    this.queue.add(queue);
    if (_currentItem != null &&
        _player.processingState != ProcessingState.idle &&
        playbackState.valueOrNull?.queueIndex != service.currentBrowseQueueIndex) {
      _broadcastPlaybackState();
    }
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) =>
      service.getBrowseChildren(parentMediaId, options);

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) =>
      service.subscribeToBrowseChildren(parentMediaId);

  @override
  Future<MediaItem?> getMediaItem(String mediaId) => service.getBrowseMediaItem(mediaId);

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) =>
      service.searchBrowseMediaItems(query, extras);

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) =>
      service.playFromMediaId(mediaId, extras);

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) =>
      service.playFromSearch(query, extras);

  @override
  Future<void> skipToQueueItem(int index) => service.skipToQueueItem(index);

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    final autoAdvance = mediaItem.extras?['autoAdvance'] as bool? ?? false;
    if (!autoAdvance) {
      _interruptionController.clearTransientInterruption();
    }
    _itemLoaded = false;
    _currentItem = mediaItem;

    final uri = mediaItem.extras?['uri'] as String? ?? mediaItem.id;
    var downloaded = mediaItem.extras?['downloaded'] as bool? ?? false;
    var startPosition = mediaItem.extras?['position'] as int? ?? 0;
    var playbackSpeed = mediaItem.extras?['speed'] as double? ?? 1.0;
    var start = startPosition > 0 ? Duration(milliseconds: startPosition) : Duration.zero;
    var boost = mediaItem.extras?['boost'] as bool? ?? true;
    // Commented out until just audio position bug is fixed
    // var trim = mediaItem.extras['trim'] as bool ?? true;

    log.fine('loading new track ${mediaItem.id} ($uri) - from position ${start.inSeconds} (${start.inMilliseconds})');

    var source = downloaded
        ? AudioSource.uri(
            Uri.parse("file://$uri"),
            tag: mediaItem.id,
          )
        : AudioSource.uri(Uri.parse(uri), tag: mediaItem.id);

    try {
      await _audioSessionConfigured;
      var duration = await _player.setAudioSource(source, initialPosition: start);

      /// As duration returned from the player library can be different from the duration in the feed - usually
      /// because of DAI - if we have a duration from the player, use that.
      if (duration != null) {
        _currentItem = _currentItem!.copyWith(duration: duration);
      }

      if (_player.processingState != ProcessingState.idle) {
        _itemLoaded = true;
        super.mediaItem.add(_currentItem);

        try {
          if (_player.speed != playbackSpeed) {
            await _player.setSpeed(playbackSpeed);
          }

          if (_player.skipSilenceEnabled != _trimSilence) {
            await _player.setSkipSilenceEnabled(_trimSilence);
          }
        } catch (e, s) {
          log.warning('Failed to apply playback parameters', e, s);
        }

        await volumeBoost(boost);

        if (!_interruptionController.transientlyInterrupted) {
          unawaited(
            _player.play().catchError((Object e, StackTrace s) {
              log.warning('Failed to start playback', e, s);
            }),
          );
        }
      }
    } on PlayerException catch (e) {
      log.fine('PlayerException');
      log.fine(' - Error code ${e.code}');
      log.fine('  - ${e.message}');
      await stop();
      log.fine(e);
    } on PlayerInterruptedException catch (e) {
      log.fine('PlayerInterruptedException');
      await stop();
      log.fine(e);
    } catch (e) {
      log.fine('General playback exception');
      await stop();
      log.fine(e);
    }
  }

  @override
  Future<void> play() async {
    log.fine('play() triggered');

    _interruptionController.clearTransientInterruption();

    if (_player.processingState == ProcessingState.idle) {
      await service.playFromIdle();
      return;
    }

    await _audioSessionConfigured;
    await _player.play();
  }

  @override
  Future<void> pause() async {
    log.fine('pause() triggered - saving position');
    final wasTransientlyInterrupted = _interruptionController.clearTransientInterruption();
    await _player.pause();
    if (wasTransientlyInterrupted) {
      _broadcastPlaybackState();
    }
    final savedPosition = await _savePosition();
    if (savedPosition != null) {
      await service.persistPausedState(positionMs: savedPosition);
    }
  }

  @override
  Future<void> stop() async {
    log.fine('stop() triggered - saving position');

    _interruptionController.clearTransientInterruption();
    if (_itemLoaded &&
        (_player.processingState == ProcessingState.ready || _player.processingState == ProcessingState.buffering)) {
      final savedPosition = await _savePosition();
      if (savedPosition != null) {
        await service.persistPausedState(positionMs: savedPosition);
      }
    }
    _itemLoaded = false;
    await _player.stop();

    await super.stop();
  }

  @override
  Future<void> fastForward() async {
    var forwardPosition = _player.position.inMilliseconds;

    await _player.seek(Duration(milliseconds: forwardPosition + fastForwardMillis));
  }

  @override
  Future<void> skipToNext() => fastForward();

  @override
  Future<void> skipToPrevious() => rewind();

  @override
  Future<void> seek(Duration position) async {
    await _player.seek(position);
    _broadcastPlaybackState();
  }

  @override
  Future<void> rewind() async {
    var rewindPosition = _player.position.inMilliseconds;

    if (rewindPosition > 0) {
      rewindPosition -= rewindMillis;

      if (rewindPosition < 0) {
        rewindPosition = 0;
      }

      await _player.seek(Duration(milliseconds: rewindPosition));
    }
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    switch (name) {
      case 'trim':
        var t = extras!['value'] as bool;
        return trimSilence(t);
      case 'boost':
        var t = extras!['value'] as bool?;
        return volumeBoost(t);
      case 'nextEpisode':
        return service.nextEpisode();
      case 'queueend':
        log.fine('Received custom action: queue end');
        _interruptionController.clearTransientInterruption();
        _itemLoaded = false;
        await _player.stop();
        await super.stop();
        break;
      case 'sleep':
        log.fine('Received custom action: sleep end of episode');
        final wasTransientlyInterrupted = _interruptionController.clearTransientInterruption();
        // We need to wind back a several milliseconds to stop just_audio
        // from sending more complete events on iOS when we pause.
        var position = _player.position.inMilliseconds - 200;

        if (position < 0) {
          position = 0;
        }

        await _player.seek(Duration(milliseconds: position));
        await _player.pause();
        if (wasTransientlyInterrupted) {
          _broadcastPlaybackState();
        }
        final savedPosition = await _savePosition();
        if (savedPosition != null) {
          await service.persistPausedState(positionMs: savedPosition);
        }
        break;
    }
  }

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  Future<void> trimSilence(bool trim) async {
    _trimSilence = trim;
    await _player.setSkipSilenceEnabled(trim);
  }

  Future<void> volumeBoost(bool? boost) async {
    final enabled = boost ?? false;
    final e = _audioPipeline?.androidAudioEffects.firstOrNull;

    if (e is AndroidLoudnessEnhancer) {
      try {
        if (enabled) {
          if (e.targetGain != audioGain) {
            await e.setTargetGain(audioGain);
          }
          if (!e.enabled) {
            await e.setEnabled(true);
          }
        } else {
          if (e.enabled) {
            await e.setEnabled(false);
          }
          if (e.targetGain != 0.0) {
            await e.setTargetGain(0.0);
          }
        }
      } catch (err, st) {
        log.warning('Failed to update volume boost ($enabled)', err, st);
      }
    }
  }

  PlaybackState _transformEvent(PlaybackEvent event) {
    // Omit skipToNext from Android systemActions so headphone skip-next
    // continues to fast-forward while the notification uses a custom nextEpisode action.
    const systemActions = {
      MediaAction.seek,
      MediaAction.seekForward,
      MediaAction.seekBackward,
    };

    final isPlaying = _interruptionController.effectivePlaying;

    return PlaybackState(
      controls: [
        rewindControl,
        if (isPlaying) MediaControl.pause else MediaControl.play,
        fastforwardControl,
        nextEpisodeControl,
      ],
      systemActions: systemActions,
      androidCompactActionIndices: const [0, 1, 3],
      processingState: {
        ProcessingState.idle: isPlaying ? AudioProcessingState.ready : AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[_player.processingState]!,
      playing: isPlaying,
      updatePosition: _player.position,
      bufferedPosition: _player.bufferedPosition,
      speed: _interruptionController.effectiveSpeed(_player.speed),
      queueIndex: (_currentItem != null && _player.processingState != ProcessingState.idle)
          ? service.currentBrowseQueueIndex
          : null,
    );
  }

  Future<int?> _savePosition() async {
    final eid = _currentItem?.extras?['eid'] as String?;
    if (_itemLoaded && _currentItem != null && eid != null) {
      // The episode may have been updated elsewhere - re-fetch it.
      var currentPosition = _player.position.inMilliseconds;
      var storedEpisode = await repository.findEpisodeByGuid(eid);

      if (storedEpisode != null && !storedEpisode.played) {
        log.fine(
            '_savePosition(): Current position is $currentPosition - stored position is ${storedEpisode.position} on episode ${storedEpisode.title}');

        if (currentPosition != storedEpisode.position) {
          storedEpisode.position = currentPosition;

          await repository.saveEpisode(storedEpisode);
        }
        service.syncSavedPosition(storedEpisode.guid, currentPosition);
        return currentPosition;
      }
    } else {
      log.fine(' - Cannot save position as episode is null');
    }
    return null;
  }
}

void sortQueueEpisodes(
  List<Episode> episodes,
  QueueSortOrder sortOrder, {
  Set<String> favouritePodcastGuids = const <String>{},
}) {
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);

  episodes.sort((a, b) {
    final dateA = a.publicationDate ?? epoch;
    final dateB = b.publicationDate ?? epoch;

    switch (sortOrder) {
      case QueueSortOrder.newestFirst:
        return dateB.compareTo(dateA);
      case QueueSortOrder.byPodcast:
        final favA = favouritePodcastGuids.contains(a.pguid);
        final favB = favouritePodcastGuids.contains(b.pguid);
        if (favA != favB) {
          return favA ? -1 : 1;
        }
        final podcastA = (a.podcast ?? '').toLowerCase();
        final podcastB = (b.podcast ?? '').toLowerCase();
        final podcastComparison = podcastA.compareTo(podcastB);
        if (podcastComparison != 0) {
          return podcastComparison;
        }
        return dateA.compareTo(dateB);
    }
  });
}

const AudioSessionConfiguration podcastAudioSessionConfiguration = AudioSessionConfiguration.speech();

/// Coordinates audio interruptions so transient focus losses (such as navigation
/// prompts) pause the underlying player while keeping the foreground media
/// session alive until playback resumes or is explicitly paused.
class AudioInterruptionController {
  final bool Function() isPlayerPlaying;
  final void Function() pausePlayer;
  final void Function() resumePlayer;
  final void Function() pauseSession;
  final void Function() broadcastState;

  bool _transientlyInterrupted = false;

  AudioInterruptionController({
    required this.isPlayerPlaying,
    required this.pausePlayer,
    required this.resumePlayer,
    required this.pauseSession,
    required this.broadcastState,
  });

  bool get transientlyInterrupted => _transientlyInterrupted;

  bool get effectivePlaying => isPlayerPlaying() || _transientlyInterrupted;

  double effectiveSpeed(double playerSpeed) => _transientlyInterrupted ? 0.0 : playerSpeed;

  void handleBecomingNoisy() {
    if (isPlayerPlaying() || _transientlyInterrupted) {
      pauseSession();
    }
  }

  void handleInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.pause:
        case AudioInterruptionType.duck:
          if (isPlayerPlaying()) {
            _transientlyInterrupted = true;
            pausePlayer();
          }
          break;
        case AudioInterruptionType.unknown:
          if (isPlayerPlaying() || _transientlyInterrupted) {
            pauseSession();
          }
          break;
      }
    } else {
      switch (event.type) {
        case AudioInterruptionType.pause:
        case AudioInterruptionType.duck:
          if (_transientlyInterrupted) {
            _transientlyInterrupted = false;
            resumePlayer();
          }
          break;
        case AudioInterruptionType.unknown:
          if (_transientlyInterrupted) {
            _transientlyInterrupted = false;
            broadcastState();
          }
          break;
      }
    }
  }

  bool clearTransientInterruption() {
    final wasInterrupted = _transientlyInterrupted;
    _transientlyInterrupted = false;
    return wasInterrupted;
  }
}

@visibleForTesting
bool shouldBroadcastPlaybackState(PlaybackState previous, PlaybackState next) {
  if (previous.processingState != next.processingState ||
      previous.playing != next.playing ||
      previous.speed != next.speed ||
      previous.queueIndex != next.queueIndex ||
      !listEquals(previous.controls, next.controls) ||
      !setEquals(previous.systemActions, next.systemActions)) {
    return true;
  }

  if (!next.playing && next.updatePosition != previous.updatePosition) {
    return true;
  }

  return (next.updatePosition - previous.position).abs() >= const Duration(milliseconds: 1500);
}
