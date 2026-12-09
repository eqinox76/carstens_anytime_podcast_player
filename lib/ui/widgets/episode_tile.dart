// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/audio_bloc.dart';
import 'package:anytime/bloc/podcast/episode_bloc.dart';
import 'package:anytime/bloc/podcast/podcast_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/bloc/settings/settings_bloc.dart';
import 'package:anytime/entities/app_settings.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/services/audio/audio_player_service.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/podcast/episode_details.dart';
import 'package:anytime/ui/podcast/now_playing.dart';
import 'package:anytime/ui/podcast/podcast_details.dart';
import 'package:anytime/ui/podcast/transport_controls.dart';
import 'package:anytime/ui/widgets/action_text.dart';
import 'package:anytime/ui/widgets/tile_image.dart';
import 'package:collection/collection.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

/// This class builds a tile for each episode in the podcast feed.
class EpisodeTile extends StatelessWidget {
  final Episode episode;
  final bool playing;
  final bool queued;
  final int? reorderIndex;
  final String? imageUrl;

  const EpisodeTile({
    super.key,
    required this.episode,
    this.playing = false,
    this.queued = false,
    this.reorderIndex,
    this.imageUrl,
  });

  @override
  Widget build(BuildContext context) {
    final screenReaderEnabled = MediaQuery.accessibleNavigationOf(context);

    if (screenReaderEnabled) {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return _CupertinoAccessibleEpisodeTile(
          episode: episode,
          queued: queued,
          imageUrl: imageUrl,
        );
      } else {
        return _AndroidAccessibleEpisodeTile(
          episode: episode,
          queued: queued,
          imageUrl: imageUrl,
        );
      }
    } else {
      return ExpandableEpisodeTile(
        episode: episode,
        playing: playing,
        queued: queued,
        reorderIndex: reorderIndex,
        imageUrl: imageUrl,
      );
    }
  }
}

/// An EpisodeTitle is built with an [ExpansionTile] widget and displays the episode's
/// basic details, thumbnail and play button.
///
/// It can then be expanded to present addition information about the episode and further
/// controls.
///
/// TODO: Replace [Opacity] with [Container] with a transparent colour.
class ExpandableEpisodeTile extends StatefulWidget {
  final Episode episode;
  final bool playing;
  final bool queued;
  final int? reorderIndex;
  final String? imageUrl;

  const ExpandableEpisodeTile({
    super.key,
    required this.episode,
    this.playing = false,
    this.queued = false,
    this.reorderIndex,
    this.imageUrl,
  });

  @override
  State<ExpandableEpisodeTile> createState() => _ExpandableEpisodeTileState();
}

class _ExpandableEpisodeTileState extends State<ExpandableEpisodeTile> {
  bool expanded = false;

  void _openDetails(BuildContext context, ThemeData theme) {
    showModalBottomSheet<void>(
      barrierLabel: L.of(context)!.scrim_episode_details_selector,
      context: context,
      backgroundColor: theme.bottomAppBarTheme.color,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(10.0),
          topRight: Radius.circular(10.0),
        ),
      ),
      builder: (context) => EpisodeDetails(episode: widget.episode),
    );
  }

  /// Opens the subscribed podcast this episode belongs to, including its settings.
  Future<void> _openPodcast(BuildContext context) async {
    final podcastBloc = Provider.of<PodcastBloc>(context, listen: false);
    final navigator = Navigator.of(context);
    final subscriptions = await podcastBloc.subscriptions.first;
    final podcast = subscriptions.firstWhereOrNull((p) => p.guid == widget.episode.pguid);

    if (podcast == null) return;

    await navigator.push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'podcastdetails'),
        builder: (context) => PodcastDetails(podcast, podcastBloc),
      ),
    );
    podcastBloc.podcastEvent(PodcastEvent.reloadSubscriptions);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = Theme.of(context).textTheme;
    final episodeBloc = Provider.of<EpisodeBloc>(context);
    final queueBloc = Provider.of<QueueBloc>(context);

    final isQueued = widget.queued ||
        widget.episode.downloaded ||
        widget.episode.downloadState == DownloadState.downloading ||
        widget.episode.downloadState == DownloadState.queued;

    final transportControls = Opacity(
      opacity: widget.episode.played ? 0.5 : 1.0,
      child: EpisodeTransportControls(
        episode: widget.episode,
        queued: widget.queued,
      ),
    );

    return ExpansionTile(
      tilePadding: const EdgeInsets.fromLTRB(16.0, 0.0, 8.0, 0.0),
      key: Key('PT${widget.episode.guid}'),
      onExpansionChanged: (isExpanded) {
        setState(() {
          expanded = isExpanded;
        });
      },
      trailing: widget.reorderIndex != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                transportControls,
                ReorderableDragStartListener(
                  index: widget.reorderIndex!,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4.0, vertical: 12.0),
                    child: Icon(Icons.drag_handle),
                  ),
                ),
              ],
            )
          : transportControls,
      leading: ExcludeSemantics(
        child: Stack(
          alignment: Alignment.bottomLeft,
          fit: StackFit.passthrough,
          children: <Widget>[
            Opacity(
              opacity: widget.episode.played ? 0.5 : 1.0,
              child: TileImage(
                url: widget.imageUrl ?? widget.episode.thumbImageUrl ?? widget.episode.imageUrl!,
                size: 56.0,
                highlight: widget.episode.highlight,
              ),
            ),
            SizedBox(
              height: 5.0,
              width: 56.0 * (widget.episode.percentagePlayed / 100),
              child: Container(
                color: Theme.of(context).primaryColor,
              ),
            ),
          ],
        ),
      ),
      subtitle: Opacity(
        opacity: widget.episode.played ? 0.5 : 1.0,
        child: EpisodeSubtitle(widget.episode),
      ),
      title: Opacity(
        opacity: widget.episode.played ? 0.5 : 1.0,
        child: Text(
          widget.episode.title!,
          overflow: TextOverflow.ellipsis,
          maxLines: 2,
          softWrap: false,
          style: widget.playing
              ? textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.secondary,
                  fontWeight: FontWeight.w600,
                )
              : textTheme.bodyMedium,
        ),
      ),
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 4.0,
            ),
            child: InkWell(
              onTap: () => _openDetails(context, theme),
              child: Text(
                widget.episode.descriptionText!,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                maxLines: 5,
                style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.normal,
                    ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0.0, 4.0, 0.0, 8.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(0.0)),
                  ),
                  onPressed: () {
                    if (isQueued) {
                      queueBloc.queueEvent(QueueRemoveEvent(episode: widget.episode));
                    } else {
                      queueWithMobileDataCheck(
                        context: context,
                        queueBloc: queueBloc,
                        event: QueueAddEvent(episode: widget.episode),
                        alreadyDownloaded: widget.episode.downloaded,
                      );
                    }
                  },
                  child: Column(
                    children: <Widget>[
                      Icon(
                        isQueued ? Icons.playlist_add_check_outlined : Icons.playlist_add_outlined,
                        semanticLabel:
                            isQueued ? L.of(context)!.semantics_remove_from_queue : L.of(context)!.semantics_add_to_queue,
                        size: 22,
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 2.0),
                      ),
                      ExcludeSemantics(
                        child: Text(
                          isQueued ? L.of(context)!.queue_remove_label : L.of(context)!.queue_add_label,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.normal,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(0.0)),
                  ),
                  onPressed: () {
                    episodeBloc.togglePlayed(widget.episode);
                  },
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        widget.episode.played ? Icons.unpublished_outlined : Icons.check_circle_outline,
                        size: 22,
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 2.0),
                      ),
                      Text(
                        widget.episode.played ? L.of(context)!.mark_unplayed_label : L.of(context)!.mark_played_label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontWeight: FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(0.0)),
                  ),
                  onPressed: widget.episode.pguid == null ? null : () => _openPodcast(context),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      const Icon(
                        Icons.unfold_more_outlined,
                        size: 22,
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 2.0),
                      ),
                      Text(
                        L.of(context)!.podcast_label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontWeight: FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// This is an accessible version of the episode tile that uses Apple theming.
/// When the tile is tapped, an iOS menu will appear with the relevant options.
class _CupertinoAccessibleEpisodeTile extends StatefulWidget {
  final Episode episode;
  final bool queued;
  final String? imageUrl;

  const _CupertinoAccessibleEpisodeTile({
    required this.episode,
    this.queued = false,
    this.imageUrl,
  });

  @override
  State<_CupertinoAccessibleEpisodeTile> createState() => _CupertinoAccessibleEpisodeTileState();
}

class _CupertinoAccessibleEpisodeTileState extends State<_CupertinoAccessibleEpisodeTile> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = Theme.of(context).textTheme;
    final audioBloc = Provider.of<AudioBloc>(context, listen: false);
    final episodeBloc = Provider.of<EpisodeBloc>(context);
    final queueBloc = Provider.of<QueueBloc>(context);
    final settings = Provider.of<SettingsBloc>(context, listen: false).currentSettings;
    final isQueued = widget.queued ||
        widget.episode.downloaded ||
        widget.episode.downloadState == DownloadState.downloading ||
        widget.episode.downloadState == DownloadState.queued;

    return StreamBuilder<_PlayerControlState>(
        stream: Rx.combineLatest2(audioBloc.playingState!, audioBloc.nowPlaying!,
            (AudioState audioState, Episode? episode) => _PlayerControlState(audioState, episode)),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return Container();
          }

          final audioState = snapshot.data!.audioState;
          final nowPlaying = snapshot.data!.episode;
          final isNowPlaying = nowPlaying?.guid == widget.episode.guid;
          final currentlyPlaying = isNowPlaying && audioState == AudioState.playing;
          final currentlyPaused = isNowPlaying && audioState == AudioState.pausing;

          return Semantics(
            button: true,
            child: ListTile(
              key: Key('PT${widget.episode.guid}'),
              leading: ExcludeSemantics(
                child: Stack(
                  alignment: Alignment.bottomLeft,
                  fit: StackFit.passthrough,
                  children: <Widget>[
                    Opacity(
                      opacity: widget.episode.played ? 0.5 : 1.0,
                      child: TileImage(
                        url: widget.imageUrl ?? widget.episode.thumbImageUrl ?? widget.episode.imageUrl!,
                        size: 56.0,
                        highlight: widget.episode.highlight,
                      ),
                    ),
                    SizedBox(
                      height: 5.0,
                      width: 56.0 * (widget.episode.percentagePlayed / 100),
                      child: Container(
                        color: Theme.of(context).primaryColor,
                      ),
                    ),
                  ],
                ),
              ),
              subtitle: Opacity(
                opacity: widget.episode.played ? 0.5 : 1.0,
                child: EpisodeSubtitle(widget.episode),
              ),
              title: Opacity(
                opacity: widget.episode.played ? 0.5 : 1.0,
                child: Text(
                  widget.episode.title!,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 2,
                  softWrap: false,
                  style: textTheme.bodyMedium,
                ),
              ),
              onTap: () {
                final parentContext = context;
                showCupertinoModalPopup<void>(
                  context: parentContext,
                  builder: (BuildContext sheetContext) {
                    return CupertinoActionSheet(
                      actions: <Widget>[
                        if (currentlyPlaying)
                          CupertinoActionSheetAction(
                            isDefaultAction: true,
                            onPressed: () {
                              audioBloc.transitionState(TransitionState.pause);
                              Navigator.pop(sheetContext, 'Cancel');
                            },
                            child: Text(L.of(sheetContext)!.pause_button_label),
                          ),
                        if (currentlyPaused)
                          CupertinoActionSheetAction(
                            isDefaultAction: true,
                            onPressed: () {
                              audioBloc.transitionState(TransitionState.play);
                              Navigator.pop(sheetContext, 'Cancel');
                            },
                            child: Text(L.of(sheetContext)!.resume_button_label),
                          ),
                        if (!currentlyPlaying && !currentlyPaused)
                          CupertinoActionSheetAction(
                            isDefaultAction: true,
                            onPressed: () {
                              audioBloc.play(widget.episode);
                              Navigator.pop(sheetContext, 'Cancel');
                              optionalShowNowPlaying(parentContext, settings);
                            },
                            child: widget.episode.downloaded
                                ? Text(L.of(sheetContext)!.play_download_button_label)
                                : Text(L.of(sheetContext)!.play_button_label),
                          ),
                        if (!isQueued)
                          CupertinoActionSheetAction(
                            isDefaultAction: false,
                            onPressed: () {
                              Navigator.pop(sheetContext, 'Cancel');
                              queueWithMobileDataCheck(
                                context: parentContext,
                                queueBloc: queueBloc,
                                event: QueueAddEvent(episode: widget.episode),
                                alreadyDownloaded: widget.episode.downloaded,
                              );
                            },
                            child: Text(L.of(sheetContext)!.semantics_add_to_queue),
                          ),
                        if (isQueued)
                          CupertinoActionSheetAction(
                            isDefaultAction: false,
                            onPressed: () {
                              queueBloc.queueEvent(QueueRemoveEvent(episode: widget.episode));
                              Navigator.pop(sheetContext, 'Cancel');
                            },
                            child: Text(L.of(sheetContext)!.semantics_remove_from_queue),
                          ),
                        if (widget.episode.played)
                          CupertinoActionSheetAction(
                            isDefaultAction: false,
                            onPressed: () {
                              episodeBloc.togglePlayed(widget.episode);
                              Navigator.pop(sheetContext, 'Cancel');
                            },
                            child: Text(L.of(sheetContext)!.semantics_mark_episode_unplayed),
                          ),
                        if (!widget.episode.played)
                          CupertinoActionSheetAction(
                            isDefaultAction: false,
                            onPressed: () {
                              episodeBloc.togglePlayed(widget.episode);
                              Navigator.pop(sheetContext, 'Cancel');
                            },
                            child: Text(L.of(sheetContext)!.semantics_mark_episode_played),
                          ),
                        CupertinoActionSheetAction(
                          isDefaultAction: false,
                          onPressed: () {
                            Navigator.pop(sheetContext, 'Cancel');
                            showModalBottomSheet<void>(
                                context: parentContext,
                                barrierLabel: L.of(parentContext)!.scrim_episode_details_selector,
                                backgroundColor: theme.bottomAppBarTheme.color,
                                isScrollControlled: true,
                                shape: const RoundedRectangleBorder(
                                  borderRadius: BorderRadius.only(
                                    topLeft: Radius.circular(10.0),
                                    topRight: Radius.circular(10.0),
                                  ),
                                ),
                                builder: (context) {
                                  return EpisodeDetails(
                                    episode: widget.episode,
                                  );
                                });
                          },
                          child: Text(L.of(sheetContext)!.episode_details_button_label),
                        ),
                      ],
                      cancelButton: CupertinoActionSheetAction(
                        isDefaultAction: false,
                        onPressed: () {
                          Navigator.pop(sheetContext, 'Close');
                        },
                        child: Text(L.of(sheetContext)!.close_button_label),
                      ),
                    );
                  },
                );
              },
            ),
          );
        });
  }

  // /// If we have the 'show now playing upon play' option set to true, launch
  // /// the [NowPlaying] widget automatically.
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

/// This is an accessible version of the episode tile that uses Android theming.
/// When the tile is tapped, an Android dialog menu will appear with the relevant
/// options.
class _AndroidAccessibleEpisodeTile extends StatefulWidget {
  final Episode episode;
  final bool queued;
  final String? imageUrl;

  const _AndroidAccessibleEpisodeTile({
    required this.episode,
    this.queued = false,
    this.imageUrl,
  });

  @override
  State<_AndroidAccessibleEpisodeTile> createState() => _AndroidAccessibleEpisodeTileState();
}

class _AndroidAccessibleEpisodeTileState extends State<_AndroidAccessibleEpisodeTile> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = Theme.of(context).textTheme;
    final audioBloc = Provider.of<AudioBloc>(context, listen: false);
    final episodeBloc = Provider.of<EpisodeBloc>(context);
    final queueBloc = Provider.of<QueueBloc>(context);
    final settings = Provider.of<SettingsBloc>(context, listen: false).currentSettings;
    final isQueued = widget.queued ||
        widget.episode.downloaded ||
        widget.episode.downloadState == DownloadState.downloading ||
        widget.episode.downloadState == DownloadState.queued;

    return StreamBuilder<_PlayerControlState>(
        stream: Rx.combineLatest2(audioBloc.playingState!, audioBloc.nowPlaying!,
            (AudioState audioState, Episode? episode) => _PlayerControlState(audioState, episode)),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return Container();
          }

          final audioState = snapshot.data!.audioState;
          final nowPlaying = snapshot.data!.episode;
          final isNowPlaying = nowPlaying?.guid == widget.episode.guid;
          final currentlyPlaying = isNowPlaying && audioState == AudioState.playing;
          final currentlyPaused = isNowPlaying && audioState == AudioState.pausing;

          return ListTile(
            key: Key('PT${widget.episode.guid}'),
            onTap: () {
              final parentContext = context;
              showDialog(
                context: parentContext,
                builder: (BuildContext dialogContext) {
                  return Semantics(
                    header: true,
                    child: SimpleDialog(
                      title: Text(L.of(dialogContext)!.label_episode_actions),
                      children: <Widget>[
                        if (currentlyPlaying)
                          SimpleDialogOption(
                            onPressed: () {
                              audioBloc.transitionState(TransitionState.pause);
                              Navigator.pop(dialogContext, '');
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.pause_button_label),
                          ),
                        if (currentlyPaused)
                          SimpleDialogOption(
                            onPressed: () {
                              audioBloc.transitionState(TransitionState.play);
                              Navigator.pop(dialogContext, '');
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.resume_button_label),
                          ),
                        if (!currentlyPlaying && !currentlyPaused)
                          SimpleDialogOption(
                            onPressed: () {
                              audioBloc.play(widget.episode);
                              Navigator.pop(dialogContext, 'Cancel');
                              optionalShowNowPlaying(parentContext, settings);
                            },
                            child: widget.episode.downloaded
                                ? Text(L.of(dialogContext)!.play_download_button_label)
                                : Text(L.of(dialogContext)!.play_button_label),
                          ),
                        if (!isQueued)
                          SimpleDialogOption(
                            onPressed: () {
                              Navigator.pop(dialogContext, '');
                              queueWithMobileDataCheck(
                                context: parentContext,
                                queueBloc: queueBloc,
                                event: QueueAddEvent(episode: widget.episode),
                                alreadyDownloaded: widget.episode.downloaded,
                              );
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.semantics_add_to_queue),
                          ),
                        if (isQueued)
                          SimpleDialogOption(
                            onPressed: () {
                              queueBloc.queueEvent(QueueRemoveEvent(episode: widget.episode));
                              Navigator.pop(dialogContext, '');
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.semantics_remove_from_queue),
                          ),
                        if (widget.episode.played)
                          SimpleDialogOption(
                            onPressed: () {
                              episodeBloc.togglePlayed(widget.episode);
                              Navigator.pop(dialogContext, '');
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.semantics_mark_episode_unplayed),
                          ),
                        if (!widget.episode.played)
                          SimpleDialogOption(
                            onPressed: () {
                              episodeBloc.togglePlayed(widget.episode);
                              Navigator.pop(dialogContext, '');
                            },
                            padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                            child: Text(L.of(dialogContext)!.semantics_mark_episode_played),
                          ),
                        SimpleDialogOption(
                          onPressed: () {
                            Navigator.pop(dialogContext, '');
                            showModalBottomSheet<void>(
                                context: parentContext,
                                barrierLabel: L.of(parentContext)!.scrim_episode_details_selector,
                                backgroundColor: theme.bottomAppBarTheme.color,
                                isScrollControlled: true,
                                shape: const RoundedRectangleBorder(
                                  borderRadius: BorderRadius.only(
                                    topLeft: Radius.circular(10.0),
                                    topRight: Radius.circular(10.0),
                                  ),
                                ),
                                builder: (context) {
                                  return EpisodeDetails(
                                    episode: widget.episode,
                                  );
                                });
                          },
                          padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                          child: Text(L.of(dialogContext)!.episode_details_button_label),
                        ),
                        SimpleDialogOption(
                          padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 24.0),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              child: ActionText(L.of(dialogContext)!.close_button_label),
                              onPressed: () {
                                Navigator.pop(dialogContext, '');
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
            leading: ExcludeSemantics(
              child: Stack(
                alignment: Alignment.bottomLeft,
                fit: StackFit.passthrough,
                children: <Widget>[
                  Opacity(
                    opacity: widget.episode.played ? 0.5 : 1.0,
                    child: TileImage(
                      url: widget.imageUrl ?? widget.episode.thumbImageUrl ?? widget.episode.imageUrl!,
                      size: 56.0,
                      highlight: widget.episode.highlight,
                    ),
                  ),
                  SizedBox(
                    height: 5.0,
                    width: 56.0 * (widget.episode.percentagePlayed / 100),
                    child: Container(
                      color: Theme.of(context).primaryColor,
                    ),
                  ),
                ],
              ),
            ),
            subtitle: Opacity(
              opacity: widget.episode.played ? 0.5 : 1.0,
              child: EpisodeSubtitle(widget.episode),
            ),
            title: Opacity(
              opacity: widget.episode.played ? 0.5 : 1.0,
              child: Text(
                widget.episode.title!,
                overflow: TextOverflow.ellipsis,
                maxLines: 2,
                softWrap: false,
                style: textTheme.bodyMedium,
              ),
            ),
          );
        });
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

class EpisodeTransportControls extends StatelessWidget {
  final Episode episode;
  final bool queued;

  const EpisodeTransportControls({
    super.key,
    required this.episode,
    this.queued = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 96.0,
      child: Row(
        children: <Widget>[
          Semantics(
            container: true,
            child: QueueControl(
              episode: episode,
              queued: queued,
            ),
          ),
          Semantics(
            container: true,
            child: PlayControl(
              episode: episode,
            ),
          ),
        ],
      ),
    );
  }
}

/// This class builds the subtitle line for an episode. This consists of the publication date,
/// episode length, time remaining (if episode has been started) and file size.
class EpisodeSubtitle extends StatelessWidget {
  final Episode episode;
  final String date;
  final Duration length;

  EpisodeSubtitle(this.episode, {super.key})
      : date = episode.publicationDate == null
            ? ''
            : DateFormat(episode.publicationDate!.year == DateTime.now().year ? 'd MMM' : 'd MMM yyyy')
                .format(episode.publicationDate!),
        length = Duration(seconds: episode.duration);

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    var timeRemaining = episode.timeRemaining;
    var dateLabel = date;
    var dateSemanticLabel = date;

    String title;
    String semanticTitle;

    // If publication is within 7 days, give friendlier date format.
    if (episode.publicationDate != null) {
      final now = DateTime.now();
      final diff = now.difference(episode.publicationDate!);

      if (diff.inDays < 7) {
        (dateLabel, dateSemanticLabel) = calculateTimeAgo(context, episode.publicationDate!, now);
      }
    }

    if (length.inSeconds > 0) {
      if (length.inSeconds < 60) {
        title = '$dateLabel • ${L.of(context)!.time_seconds(length.inSeconds)}';
        semanticTitle = '$dateSemanticLabel, ${L.of(context)!.time_semantic_seconds(length.inSeconds)}';
      } else {
        title = '$dateLabel • ${L.of(context)!.time_minutes(length.inMinutes)}';
        semanticTitle = '$dateSemanticLabel, ${L.of(context)!.time_semantic_minutes(length.inMinutes)}';
      }
    } else {
      title = dateLabel;
      semanticTitle = dateLabel;
    }

    if (timeRemaining.inSeconds > 0) {
      if (timeRemaining.inSeconds < 60) {
        title = '$title / ${L.of(context)!.episode_time_second_remaining(timeRemaining.inSeconds.toString())}';
        semanticTitle =
            '$semanticTitle / ${L.of(context)!.episode_semantic_time_second_remaining(timeRemaining.inSeconds.toString())}';
      } else {
        title = '$title / ${L.of(context)!.episode_time_minute_remaining(timeRemaining.inMinutes.toString())}';
        semanticTitle =
            '$semanticTitle / ${L.of(context)!.episode_semantic_time_minute_remaining(timeRemaining.inMinutes.toString())}';
      }
    }

    if (episode.length > 0) {
      final mb = (episode.length / (1024 * 1024)).toStringAsFixed(1);

      title = '$title • $mb${L.of(context)!.label_megabytes_abbr}';
      semanticTitle = '$semanticTitle, $mb ${L.of(context)!.label_megabytes}';
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4.0),
      child: Text(
        title,
        semanticsLabel: semanticTitle,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: textTheme.bodySmall,
      ),
    );
  }

  (String, String) calculateTimeAgo(BuildContext context, DateTime d, DateTime n) {
    final difference = n.difference(d);
    var label = '';
    var semanticLabel = '';

    if ((difference.inDays / 7).floor() >= 1) {
      label = L.of(context)!.episode_time_weeks_ago(1);
      semanticLabel = L.of(context)!.episode_semantic_time_weeks_ago(1);
    } else if (difference.inDays >= 1) {
      label = L.of(context)!.episode_time_days_ago(difference.inDays);
      semanticLabel = L.of(context)!.episode_semantic_time_days_ago(difference.inDays);
    } else if (difference.inHours >= 1) {
      label = L.of(context)!.episode_time_hours_ago(difference.inHours);
      semanticLabel = L.of(context)!.episode_semantic_time_hours_ago(difference.inHours);
    } else if (difference.inMinutes >= 1) {
      label = L.of(context)!.episode_time_minutes_ago(difference.inMinutes);
      semanticLabel = L.of(context)!.episode_semantic_time_minutes_ago(difference.inMinutes);
    } else {
      label = L.of(context)!.episode_time_now;
      semanticLabel = L.of(context)!.episode_time_now;
    }

    return (label, semanticLabel);
  }
}

/// This class acts as a wrapper between the current audio state and
/// downloadables. Saves all that nesting of StreamBuilders.
class _PlayerControlState {
  final AudioState audioState;
  final Episode? episode;

  _PlayerControlState(this.audioState, this.episode);
}
