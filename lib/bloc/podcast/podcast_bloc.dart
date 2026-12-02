// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/bloc.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/feed.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/notifications/notification_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/services/settings/settings_service.dart';
import 'package:anytime/state/bloc_state.dart';
import 'package:anytime/state/library_state.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

enum PodcastEvent {
  subscribe,
  unsubscribe,
  markAllPlayed,
  clearAllPlayed,
  reloadSubscriptions,
  refreshSubscriptions,
  autoDownload,
  refresh,
  // Filter
  episodeFilterNone,
  episodeFilterStarted,
  episodeFilterNotFinished,
  episodeFilterFinished,
  // Sort
  episodeSortDefault,
  episodeSortLatest,
  episodeSortEarliest,
  episodeSortAlphabeticalAscending,
  episodeSortAlphabeticalDescending,
}

/// Defines a cutoff for marking episodes as played up to and including a date or episode.
class MarkPlayedUntilCutoff {
  final DateTime? date;
  final Episode? episode;

  const MarkPlayedUntilCutoff.byDate(DateTime this.date) : episode = null;

  const MarkPlayedUntilCutoff.byEpisode(Episode this.episode) : date = null;
}

/// Returns the subset of [episodes] that are unplayed and fall on or before [cutoff].
List<Episode> filterEpisodesPlayedUntil(
  List<Episode> episodes,
  MarkPlayedUntilCutoff cutoff,
) {
  if (cutoff.episode != null) {
    final target = cutoff.episode!;
    final targetDate = target.publicationDate;

    return episodes.where((e) {
      if (e.played) return false;
      if (e.guid == target.guid) return true;
      if (targetDate != null && e.publicationDate != null) {
        return !e.publicationDate!.isAfter(targetDate);
      }
      return false;
    }).toList();
  }

  if (cutoff.date != null) {
    final d = cutoff.date!;
    final endOfDay = DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

    return episodes.where((e) {
      if (e.played) return false;
      final pub = e.publicationDate?.toLocal();
      return pub != null && !pub.isAfter(endOfDay);
    }).toList();
  }

  return const <Episode>[];
}

/// This BLoC provides access to the details of a given Podcast.
///
/// It takes a feed URL and creates a [Podcast] instance. There are several listeners that
/// handle actions on a podcast such as following/unfollowing a podcast and
/// marking/un-marking all episodes as played.
class PodcastBloc extends Bloc {
  final _log = Logger('PodcastBloc');
  final PodcastService podcastService;
  final AudioPlayerService audioPlayerService;
  final DownloadService downloadService;
  final SettingsService settingsService;
  final NotificationService notificationService;
  final BehaviorSubject<Feed> _podcastFeed = BehaviorSubject<Feed>(sync: true);

  /// Listen to this subject's stream to obtain list of current subscriptions.
  late PublishSubject<List<Podcast>> _subscriptions;

  /// Stream containing details of the current podcast.
  final BehaviorSubject<BlocState<Podcast>> _podcastStream = BehaviorSubject<BlocState<Podcast>>(sync: true);

  /// A separate stream that allows us to listen to changes in the podcast's episodes.
  final BehaviorSubject<List<Episode?>?> _episodesStream = BehaviorSubject<List<Episode?>?>();

  /// Receives subscription and mark/clear as played events.
  final PublishSubject<PodcastEvent> _podcastEvent = PublishSubject<PodcastEvent>();

  /// Receives per-subscription auto-download episode count updates.
  final PublishSubject<int> _autoDownloadCount = PublishSubject<int>();

  /// Receives per-subscription skip-beginning seconds updates.
  final PublishSubject<int> _skipBeginningSeconds = PublishSubject<int>();

  /// Receives per-subscription favourite/pinned state updates.
  final PublishSubject<bool> _favourite = PublishSubject<bool>();

  /// Receives mark-played-until cutoff requests.
  final PublishSubject<MarkPlayedUntilCutoff> _markPlayedUntil = PublishSubject<MarkPlayedUntilCutoff>();

  /// Receives episode search events.
  final BehaviorSubject<String> _podcastSearchEvent = BehaviorSubject<String>();

  /// Triggered on resume after a fixed delay.
  final BehaviorSubject<String> _podcastResumeEvent = BehaviorSubject<String>();

  /// A separate stream that allows us to listen to events from background loading of episodes.
  final BehaviorSubject<BlocState<void>> _backgroundLoadStream = BehaviorSubject<BlocState<void>>();

  Podcast? _podcast;
  List<Episode> _episodes = <Episode>[];
  String _searchTerm = '';
  bool _awake = false;
  late Feed _lastFeed;

  PodcastBloc({
    required this.podcastService,
    required this.audioPlayerService,
    required this.downloadService,
    required this.notificationService,
    required this.settingsService,
  }) {
    _init();
  }

  void _init() {
    /// When someone starts listening for subscriptions, load them.
    _subscriptions = PublishSubject<List<Podcast>>(onListen: _loadSubscriptions);

    /// When we receive a load podcast request, send back a BlocState.
    _listenPodcastLoad();

    /// Listen to episode change events sent by the [Repository]
    _listenEpisodeRepositoryEvents();

    /// Listen to Podcast subscription, mark/cleared played events
    _listenPodcastStateEvents();

    /// Listen to per-subscription auto-download count updates
    _listenAutoDownloadCount();

    /// Listen to per-subscription skip-beginning seconds updates
    _listenSkipBeginningSeconds();

    /// Listen to per-subscription favourite updates
    _listenFavourite();

    /// Listen to mark-played-until cutoff updates
    _listenMarkPlayedUntil();

    /// Listen for episode search requests
    _listenPodcastSearchEvents();

    _listenLibraryRefresh();
  }

  @override
  void resume() async {
    _log.fine('Resuming from Podcast BLoC');
    _awake = true;
    _podcastResumeEvent.add('resume');
  }

  @override
  void pause() async {
    _awake = false;
  }

  @override
  void detach() {
    _awake = false;
    downloadService.dispose();
  }

  @override
  void dispose() {
    _podcastFeed.close();
    _subscriptions.close();
    _podcastStream.close();
    _episodesStream.close();
    _podcastEvent.close();
    _autoDownloadCount.close();
    _skipBeginningSeconds.close();
    _favourite.close();
    _markPlayedUntil.close();
    downloadService.dispose();
    super.dispose();
  }

  /// When a scheduled background event actually occurs is up to the operating system. On iOS this could be
  /// a long way outside the desired time. This event is triggered when the app is brought back to the
  /// foreground. This is another way we can trigger a library refresh if we are due to update it.
  void _listenLibraryRefresh() async {
    _podcastResumeEvent.debounceTime(const Duration(seconds: 10)).listen((_) {
      if (_awake) {
        podcastService.refreshFeeds(manual: false).then((_) {
          podcastService.subscriptions().then((subscriptions) {
            _subscriptions.add(subscriptions);
          });
        });
      } else {
        _log.fine('Moved to the background. Skipping update.');
      }
    });

    podcastService.libraryListener.listen((state) {
      if (state is LibraryUpdatedState) {
        podcastService.subscriptions().then((subscriptions) {
          _subscriptions.add(subscriptions);
        });
      }
    });
  }

  void _loadSubscriptions() async {
    _subscriptions.add(await podcastService.subscriptions());
  }

  /// Sets up a listener to handle Podcast load requests. We first push a [BlocLoadingState] to
  /// indicate that the Podcast is being loaded, before calling the [PodcastService] to handle
  /// the loading. Once loaded, we extract the episodes from the Podcast and push them out via
  /// the episode stream before pushing a [BlocPopulatedState] containing the Podcast.
  void _listenPodcastLoad() async {
    _podcastFeed.listen((feed) async {
      _lastFeed = feed;
      _episodes = [];
      _refresh();

      try {
        await _loadEpisodes(feed: feed, forceFetch: feed.forceFetch);
      } catch (e, s) {
        // For now we'll assume a network error as this is the most likely.
        if ((_podcast == null || _lastFeed.podcast.url == _podcast!.url)) {
          _podcastStream.sink.add(BlocErrorState<Podcast>());

          _log.fine('Error loading podcast', e);
          _log.fine(e);
          _log.fine(s);
        }
      }
    });
  }

  Future<void> _loadEpisodes({
    required Feed feed,
    bool highlightNewEpisodes = false,
    bool forceFetch = false,
  }) async {
    if (feed.podcast.id == null || forceFetch) {
      _log.fine('_loadEpisodes triggered');

      _podcastStream.sink.add(BlocLoadingState<Podcast>(feed.podcast));

      final loadedPodcast = await podcastService.loadPodcast(
        podcast: feed.podcast,
        highlightNewEpisodes: highlightNewEpisodes,
        ignoreCache: feed.forceFetch,
      );

      /// Only populate episodes if the ID we started the load with is the
      /// same as the one we have ended up with.
      if (loadedPodcast != null) {
        _podcast = loadedPodcast;

        if (_lastFeed.podcast.url == _podcast?.url) {
          _episodes = _podcast!.episodes;
          _refresh();

          /// If this is not a saved podcast, show all episodes. If we have new episodes,
          /// show them. If we have updated episodes, re-display them.
          if (feed.podcast.id == null) {
            _log.fine('Podcast ID is null');
            _refresh();
            _podcastStream.sink.add(BlocPopulatedState<Podcast>(results: _podcast));
          } else {
            if (_podcast!.newEpisodes > 0) {
              _log.fine('We have ${_podcast!.newEpisodes} new episodes.');
              _podcastStream.sink.add(BlocPopulatedState<Podcast>(results: _podcast));
            } else if (_podcast!.updatedEpisodes) {
              _log.fine('We have ${_podcast!.updatedEpisodes} updated episodes.');
              _refresh();
              _podcastStream.sink.add(BlocPopulatedState<Podcast>(results: _podcast));
            } else if (feed.forceFetch) {
              _log.fine('Force refresh.');
              _refresh();
              _podcastStream.sink.add(BlocPopulatedState<Podcast>(results: _podcast));
            } else {
              _log.fine('We should never get here!!!!!');
            }

            _log.fine('And we are done... so stopping spinning!');
          }
        }
      } else {
        _podcastStream.sink.add(BlocLoadingState<Podcast>(feed.podcast));
        await _loadPodcastFromDisk(feed.podcast.id ?? 0);
      }
    } else {
      _podcastStream.sink.add(BlocLoadingState<Podcast>(feed.podcast));
      await _loadPodcastFromDisk(feed.podcast.id ?? 0);
    }
  }

  Future<void> _loadPodcastFromDisk(int id) async {
    /// Load podcast from disk
    _podcast = await podcastService.loadPodcastById(id: id);

    if (_podcast != null) {
      _episodes = _podcast!.episodes;
      _refresh();

      /// Clear the new episodes status if set
      if (_podcast!.newEpisodes > 0) {
        _podcast!.newEpisodes = 0;
        podcastService.save(_podcast!, withEpisodes: false);
      }

      _podcastStream.sink.add(BlocPopulatedState<Podcast>(results: _podcast));
    }
  }

  void _refresh() {
    applySearchFilter();
  }

  Future<void> _loadFilteredEpisodes() async {
    if (_podcast != null && _podcast!.id != null) {
      _podcast = await podcastService.loadPodcastById(id: _podcast!.id!);
      _episodes = _podcast!.episodes;
      _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
      _refresh();
    }
  }

  /// Listen to episode change events sent by the [Repository]
  void _listenEpisodeRepositoryEvents() {
    podcastService.episodeListener.listen((state) {
      // Do we have this episode?
      var eidx = _episodes.indexWhere((e) => e.guid == state.episode.guid && e.pguid == state.episode.pguid);

      if (eidx != -1) {
        _episodes[eidx] = state.episode;
        _refresh();
      }
    });
  }

  // TODO: This needs refactoring to simplify the long switch statement.
  void _listenPodcastStateEvents() async {
    _podcastEvent.listen((event) async {
      switch (event) {
        case PodcastEvent.subscribe:
          if (_podcast != null) {
            _podcast = await podcastService.subscribe(_podcast!);
            _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
            _loadSubscriptions();
            _episodesStream.add(_podcast?.episodes);
          }
          break;
        case PodcastEvent.unsubscribe:
          if (_podcast != null) {
            if (_podcast!.guid != null) {
              await audioPlayerService.removePodcastEpisodes(_podcast!.guid!);
            }
            await podcastService.unsubscribe(_podcast!);
            _podcast!.id = null;
            _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
            _loadSubscriptions();
            _episodesStream.add(_podcast!.episodes);
          }
          break;
        case PodcastEvent.markAllPlayed:
          if (_podcast != null && _podcast?.episodes != null) {
            final changedEpisodes = <Episode>[];

            for (var e in _podcast!.episodes) {
              if (!e.played) {
                e.played = true;
                e.position = 0;

                changedEpisodes.add(e);
              }
            }

            await podcastService.saveEpisodes(changedEpisodes);

            if (_podcast!.guid != null) {
              await audioPlayerService.removePodcastEpisodes(_podcast!.guid!);
            }

            _episodesStream.add(_podcast!.episodes);
          }
          break;
        case PodcastEvent.clearAllPlayed:
          if (_podcast != null && _podcast?.episodes != null) {
            final changedEpisodes = <Episode>[];

            for (var e in _podcast!.episodes) {
              if (e.played) {
                e.played = false;
                e.position = 0;

                changedEpisodes.add(e);
              }
            }

            await podcastService.saveEpisodes(changedEpisodes);
            _episodesStream.add(_podcast!.episodes);
          }
          break;
        case PodcastEvent.reloadSubscriptions:
          _loadSubscriptions();
          break;
        case PodcastEvent.refresh:
          _refresh();
          break;
        case PodcastEvent.episodeFilterNone:
          if (_podcast != null) {
            _podcast!.filter = PodcastEpisodeFilter.none;
            _podcast = await podcastService.save(_podcast!, withEpisodes: false);
            await _loadFilteredEpisodes();
          }
          break;
        case PodcastEvent.episodeFilterStarted:
          _podcast!.filter = PodcastEpisodeFilter.started;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeFilterFinished:
          _podcast!.filter = PodcastEpisodeFilter.played;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeFilterNotFinished:
          _podcast!.filter = PodcastEpisodeFilter.notPlayed;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeSortDefault:
          _podcast!.sort = PodcastEpisodeSort.none;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeSortLatest:
          _podcast!.sort = PodcastEpisodeSort.latestFirst;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeSortEarliest:
          _podcast!.sort = PodcastEpisodeSort.earliestFirst;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeSortAlphabeticalAscending:
          _podcast!.sort = PodcastEpisodeSort.alphabeticalAscending;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.episodeSortAlphabeticalDescending:
          _podcast!.sort = PodcastEpisodeSort.alphabeticalDescending;
          _podcast = await podcastService.save(_podcast!, withEpisodes: false);
          await _loadFilteredEpisodes();
          break;
        case PodcastEvent.refreshSubscriptions:
          _refreshFeeds();
          break;
        case PodcastEvent.autoDownload:
          _runAutoDownload();
          break;
      }
    });
  }

  void _listenAutoDownloadCount() {
    _autoDownloadCount.listen((count) async {
      if (_podcast != null && _podcast!.subscribed) {
        _podcast!.autoDownloadCount = count < 0 ? 0 : count;
        _podcast = await podcastService.save(_podcast!, withEpisodes: false);
        _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
      }
    });
  }

  void _listenSkipBeginningSeconds() {
    _skipBeginningSeconds.listen((seconds) async {
      if (_podcast != null && _podcast!.subscribed) {
        _podcast!.skipBeginningSeconds = seconds.clamp(0, Podcast.maxSkipBeginningSeconds);
        _podcast = await podcastService.save(_podcast!, withEpisodes: false);
        _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
      }
    });
  }

  void _listenFavourite() {
    _favourite.listen((isFavourite) async {
      if (_podcast != null && _podcast!.subscribed) {
        _podcast!.favourite = isFavourite;
        _podcast = await podcastService.save(_podcast!, withEpisodes: false);
        _podcastStream.add(BlocPopulatedState<Podcast>(results: _podcast));
        await audioPlayerService.refreshQueueSort();
      }
    });
  }

  void _listenMarkPlayedUntil() {
    _markPlayedUntil.listen((cutoff) async {
      if (_podcast == null) return;

      final changedEpisodes = filterEpisodesPlayedUntil(_podcast!.episodes, cutoff);
      if (changedEpisodes.isEmpty) return;

      for (final e in changedEpisodes) {
        e.played = true;
        e.position = 0;
      }

      await podcastService.saveEpisodes(changedEpisodes);

      for (final e in changedEpisodes) {
        if (audioPlayerService.nowPlaying?.guid == e.guid) {
          await audioPlayerService.stop();
        }
        await audioPlayerService.removeUpNextEpisode(e);
      }

      if (_podcast!.id != null) {
        await _loadFilteredEpisodes();
      } else {
        applySearchFilter();
      }
    });
  }

  void _refreshFeeds() {
    podcastService.refreshFeeds(manual: true).then((_) {
      podcastService.subscriptions().then((subscriptions) {
        _subscriptions.add(subscriptions);
      });
    });
  }

  void _runAutoDownload() {
    podcastService.runAutoDownload();
  }

  void _listenPodcastSearchEvents() {
    _podcastSearchEvent.debounceTime(const Duration(milliseconds: 200)).listen((search) {
      _searchTerm = search;
      applySearchFilter();
    });
  }

  void applySearchFilter() {
    if (_searchTerm.isEmpty) {
      _episodesStream.add(_episodes);
    } else {
      var searchFilteredEpisodes =
          _episodes.where((e) => e.title!.toLowerCase().contains(_searchTerm.trim().toLowerCase())).toList();
      _episodesStream.add(searchFilteredEpisodes);
    }
  }

  /// Sink to load a podcast.
  void Function(Feed) get load => _podcastFeed.add;

  void Function(PodcastEvent) get podcastEvent => _podcastEvent.add;

  void Function(int) get autoDownloadCount => _autoDownloadCount.add;

  void Function(int) get skipBeginningSeconds => _skipBeginningSeconds.add;

  void Function(bool) get favourite => _favourite.add;

  void Function(MarkPlayedUntilCutoff) get markPlayedUntil => _markPlayedUntil.add;

  void Function(String) get podcastSearchEvent => _podcastSearchEvent.add;

  /// Stream containing the current state of the podcast load.
  Stream<BlocState<Podcast>> get details => _podcastStream.stream;

  Stream<BlocState<void>> get backgroundLoading => _backgroundLoadStream.stream;

  /// Stream containing the current list of Podcast episodes.
  Stream<List<Episode?>?> get episodes => _episodesStream;

  /// Obtain a list of podcast currently subscribed to.
  Stream<List<Podcast>> get subscriptions => _subscriptions.stream;

  Stream<LibraryState> get libraryListener => podcastService.libraryListener;

  Stream<bool> get autoDownloadRunning => podcastService.autoDownloadRunning;
}
