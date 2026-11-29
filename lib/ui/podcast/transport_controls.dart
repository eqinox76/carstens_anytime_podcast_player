// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/audio_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/bloc/settings/settings_bloc.dart';
import 'package:anytime/entities/app_settings.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/podcast/now_playing.dart';
import 'package:anytime/ui/widgets/action_text.dart';
import 'package:anytime/ui/widgets/download_button.dart';
import 'package:anytime/ui/widgets/play_pause_button.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dialogs/flutter_dialogs.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

/// Enqueues [event] on [queueBloc], prompting for confirmation first when on
/// mobile data without Wi-Fi or Ethernet unless [alreadyDownloaded] is true.
Future<void> queueWithMobileDataCheck({
  required BuildContext context,
  required QueueBloc queueBloc,
  required QueueEvent event,
  bool alreadyDownloaded = false,
}) async {
  if (alreadyDownloaded) {
    queueBloc.queueEvent(event);
    return;
  }

  final results = await Connectivity().checkConnectivity();
  final onMobileOnly = results.contains(ConnectivityResult.mobile) &&
      !results.contains(ConnectivityResult.wifi) &&
      !results.contains(ConnectivityResult.ethernet);

  if (!onMobileOnly) {
    queueBloc.queueEvent(event);
    return;
  }

  if (!context.mounted) {
    return;
  }

  await showPlatformDialog<void>(
    context: context,
    useRootNavigator: false,
    builder: (dialogContext) => BasicDialogAlert(
      title: const Text('Download on mobile data?'),
      content: const Text('You are not connected to Wi-Fi. Add to queue and download using mobile data?'),
      actions: <Widget>[
        BasicDialogAction(
          title: ActionText(L.of(dialogContext)!.cancel_button_label),
          onPressed: () {
            Navigator.pop(dialogContext);
          },
        ),
        BasicDialogAction(
          title: ActionText(L.of(dialogContext)!.continue_button_label),
          iosIsDefaultAction: true,
          onPressed: () {
            queueBloc.queueEvent(event);
            Navigator.pop(dialogContext);
          },
        ),
      ],
    ),
  );
}

/// Handles the state of the episode transport controls.
///
/// This consists of [PlayControl] and [QueueControl] to handle play/pause
/// and unified queue/download state respectively.
class PlayControl extends StatelessWidget {
  final Episode episode;

  const PlayControl({
    super.key,
    required this.episode,
  });

  @override
  Widget build(BuildContext context) {
    final audioBloc = Provider.of<AudioBloc>(context, listen: false);
    final settings = Provider.of<SettingsBloc>(context, listen: false).currentSettings;

    return SizedBox(
      height: 48.0,
      width: 48.0,
      child: StreamBuilder<_PlayerControlState>(
          stream: Rx.combineLatest2(audioBloc.playingState!, audioBloc.nowPlaying!,
              (AudioState audioState, Episode? episode) => _PlayerControlState(audioState, episode)),
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              final audioState = snapshot.data!.audioState;
              final nowPlaying = snapshot.data!.episode;

              if (nowPlaying?.guid == episode.guid) {
                if (audioState == AudioState.playing) {
                  return InkWell(
                    onTap: () {
                      audioBloc.transitionState(TransitionState.pause);
                    },
                    child: PlayPauseButton(
                      title: episode.title!,
                      label: L.of(context)!.pause_button_label,
                      icon: Icons.pause,
                    ),
                  );
                } else if (audioState == AudioState.buffering) {
                  return PlayPauseBusyButton(
                    title: episode.title!,
                    label: L.of(context)!.pause_button_label,
                    icon: Icons.pause,
                  );
                } else if (audioState == AudioState.pausing) {
                  return InkWell(
                    onTap: () {
                      audioBloc.transitionState(TransitionState.play);
                      optionalShowNowPlaying(context, settings);
                    },
                    child: PlayPauseButton(
                      title: episode.title!,
                      label: L.of(context)!.play_button_label,
                      icon: Icons.play_arrow,
                    ),
                  );
                }
              }

              return InkWell(
                onTap: () {
                  audioBloc.play(episode);
                  optionalShowNowPlaying(context, settings);
                },
                child: PlayPauseButton(
                  title: episode.title!,
                  label: L.of(context)!.play_button_label,
                  icon: Icons.play_arrow,
                ),
              );
            } else {
              return InkWell(
                onTap: () {
                  audioBloc.play(episode);
                  optionalShowNowPlaying(context, settings);
                },
                child: PlayPauseButton(
                  title: episode.title!,
                  label: L.of(context)!.play_button_label,
                  icon: Icons.play_arrow,
                ),
              );
            }
          }),
    );
  }

  /// If we have the 'show now playing upon play' option set to true, launch
  /// the [NowPlaying] widget automatically.
  void optionalShowNowPlaying(BuildContext context, AppSettings settings) {
    if (settings.autoOpenNowPlaying) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (context) => const NowPlaying(),
          settings: const RouteSettings(name: 'nowplaying'),
          fullscreenDialog: false,
        ),
      );
    }
  }
}

class QueueControl extends StatelessWidget {
  final Episode episode;
  final bool queued;

  const QueueControl({
    super.key,
    required this.episode,
    this.queued = false,
  });

  @override
  Widget build(BuildContext context) {
    final audioBloc = Provider.of<AudioBloc>(context);
    final queueBloc = Provider.of<QueueBloc>(context, listen: false);

    return SizedBox(
      height: 48.0,
      width: 48.0,
      child: StreamBuilder<_PlayerControlState>(
          stream: Rx.combineLatest2(audioBloc.playingState!, audioBloc.nowPlaying!,
              (AudioState audioState, Episode? episode) => _PlayerControlState(audioState, episode)),
          builder: (context, snapshot) {
            final isNowPlaying = snapshot.hasData && snapshot.data!.episode?.guid == episode.guid;

            if (isNowPlaying) {
              return Opacity(
                opacity: 0.2,
                child: DownloadButton(
                  onPressed: () {},
                  title: episode.title!,
                  icon: episode.downloaded ? Icons.playlist_add_check : Icons.playlist_add,
                  percent: 0,
                  label: L.of(context)!.semantics_add_to_queue,
                ),
              );
            }

            if (episode.downloadState == DownloadState.queued || episode.downloadState == DownloadState.downloading) {
              return DownloadButton(
                onPressed: () => queueBloc.queueEvent(QueueRemoveEvent(episode: episode)),
                title: episode.title!,
                icon: Icons.timer_outlined,
                percent: episode.downloadPercentage ?? 0,
                label: L.of(context)!.semantics_remove_from_queue,
              );
            }

            if (queued || episode.downloaded) {
              return DownloadButton(
                onPressed: () => queueBloc.queueEvent(QueueRemoveEvent(episode: episode)),
                title: episode.title!,
                icon: Icons.playlist_add_check,
                percent: 0,
                label: L.of(context)!.semantics_remove_from_queue,
              );
            }

            return DownloadButton(
              onPressed: () => queueWithMobileDataCheck(
                context: context,
                queueBloc: queueBloc,
                event: QueueAddEvent(episode: episode),
                alreadyDownloaded: episode.downloaded,
              ),
              title: episode.title!,
              icon: Icons.playlist_add,
              percent: 0,
              label: L.of(context)!.semantics_add_to_queue,
            );
          }),
    );
  }
}

/// This class acts as a wrapper between the current audio state and
/// downloadables. Saves all that nesting of StreamBuilders.
class _PlayerControlState {
  final AudioState audioState;
  final Episode? episode;

  _PlayerControlState(this.audioState, this.episode);
}
