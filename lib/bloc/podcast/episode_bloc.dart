// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:anytime/bloc/bloc.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:rxdart/rxdart.dart';

/// Provides episode played-state toggling and repository episode updates.
class EpisodeBloc extends Bloc {
  final PodcastService podcastService;
  final AudioPlayerService audioPlayerService;

  /// Add to sink to toggle played status of the [Episode].
  final PublishSubject<Episode?> _togglePlayed = PublishSubject<Episode>();

  EpisodeBloc({
    required this.podcastService,
    required this.audioPlayerService,
  }) {
    _handleMarkAsPlayed();
  }

  void _handleMarkAsPlayed() {
    _togglePlayed.stream.listen((episode) async {
      if (episode == null) return;

      await podcastService.toggleEpisodePlayed(episode);

      if (episode.played) {
        if (audioPlayerService.nowPlaying?.guid == episode.guid) {
          await audioPlayerService.stop();
        }
        await audioPlayerService.removeUpNextEpisode(episode);
      }
    });
  }

  @override
  void dispose() {
    _togglePlayed.close();
    super.dispose();
  }

  void Function(Episode?) get togglePlayed => _togglePlayed.add;

  Stream<EpisodeState> get episodeListener => podcastService.episodeListener;
}
