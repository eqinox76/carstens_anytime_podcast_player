// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/episode_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/core/utils.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/state/episode_state.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/podcast/person_avatar.dart';
import 'package:anytime/ui/podcast/transport_controls.dart';
import 'package:anytime/ui/widgets/episode_tile.dart';
import 'package:anytime/ui/widgets/podcast_html.dart';
import 'package:anytime/ui/widgets/tile_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// This class renders the more info widget that is accessed from the 'more'
/// button on an episode.
///
/// The widget is displayed as a draggable, scrollable sheet. This contains
/// episode icon and play/pause control, below which the episode title, show
/// notes and person(s) details (if available).
class EpisodeDetails extends StatefulWidget {
  final Episode episode;

  const EpisodeDetails({
    super.key,
    required this.episode,
  });

  @override
  State<EpisodeDetails> createState() => _EpisodeDetailsState();
}

class _EpisodeDetailsState extends State<EpisodeDetails> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final episode = widget.episode;

    /// Ensure we do not highlight this as a new episode
    episode.highlight = false;

    return DraggableScrollableSheet(
        initialChildSize: 0.6,
        expand: false,
        builder: (BuildContext context, ScrollController scrollController) {
          return SingleChildScrollView(
            controller: scrollController,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ExpansionTile(
                    key: const Key('episodemoreinfo'),
                    trailing: PlayControl(
                      episode: episode,
                    ),
                    leading: TileImage(
                      url: episode.thumbImageUrl ?? episode.imageUrl!,
                      size: 56.0,
                      highlight: episode.highlight,
                    ),
                    subtitle: EpisodeSubtitle(episode),
                    title: Text(
                      episode.title!,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 2,
                      softWrap: false,
                      style: theme.textTheme.bodyMedium,
                    )),
                const Divider(),
                EpisodeToolBar(
                  episode: episode,
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 16.0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      episode.title!,
                      style: theme.textTheme.titleLarge!.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                if (episode.persons.isNotEmpty)
                  SizedBox(
                    height: 120.0,
                    child: ListView.builder(
                      itemCount: episode.persons.length,
                      scrollDirection: Axis.horizontal,
                      itemBuilder: (BuildContext context, int index) {
                        return PersonAvatar(person: episode.persons[index]);
                      },
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(
                    left: 8.0,
                    right: 8.0,
                  ),
                  child: PodcastHtml(content: episode.content ?? episode.description!),
                )
              ],
            ),
          );
        });
  }
}

class EpisodeToolBar extends StatelessWidget {
  final Episode episode;

  const EpisodeToolBar({
    super.key,
    required this.episode,
  });

  @override
  Widget build(BuildContext context) {
    final episodeBloc = Provider.of<EpisodeBloc>(context);
    final queueBloc = Provider.of<QueueBloc>(context);

    return StreamBuilder<EpisodeState>(
        stream: episodeBloc.episodeListener.where((e) => e.episode.guid == episode.guid),
        initialData: EpisodeUpdateState(episode),
        builder: (context, episodeSnapshot) {
          final currentEpisode = episodeSnapshot.data!.episode;

          return StreamBuilder<QueueState>(
              stream: queueBloc.queue,
              initialData: QueueEmptyState(),
              builder: (context, queueSnapshot) {
                final data = queueSnapshot.data!;
                final queued = data.queue.any((element) => element.guid == episode.guid) ||
                    currentEpisode.downloaded ||
                    currentEpisode.downloadState == DownloadState.downloading ||
                    currentEpisode.downloadState == DownloadState.queued;

                return Padding(
                  padding: const EdgeInsets.only(left: 8.0, right: 8.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          queued ? Icons.playlist_add_check_outlined : Icons.playlist_add_outlined,
                          semanticLabel: queued
                              ? L.of(context)!.semantics_remove_from_queue
                              : L.of(context)!.semantics_add_to_queue,
                          size: 20,
                        ),
                        onPressed: data.playing?.guid == currentEpisode.guid
                            ? null
                            : () {
                                if (queued) {
                                  queueBloc.queueEvent(QueueRemoveEvent(episode: currentEpisode));
                                } else {
                                  queueWithMobileDataCheck(
                                    context: context,
                                    queueBloc: queueBloc,
                                    event: QueueAddEvent(episode: currentEpisode),
                                    alreadyDownloaded: currentEpisode.downloaded,
                                  );
                                }
                              },
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          currentEpisode.played ? Icons.unpublished_outlined : Icons.check_circle_outline,
                          semanticLabel:
                              currentEpisode.played ? L.of(context)!.mark_unplayed_label : L.of(context)!.mark_played_label,
                          size: 20,
                        ),
                        onPressed: () {
                          episodeBloc.togglePlayed(currentEpisode);
                        },
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.share_outlined,
                          semanticLabel: L.of(context)!.share_episode_option_label,
                          size: 20,
                        ),
                        onPressed: episode.guid.isEmpty
                            ? null
                            : () {
                                _shareEpisode();
                              },
                      ),
                    ],
                  ),
                );
              });
        });
  }

  void _shareEpisode() async {
    await shareEpisode(episode: episode);
  }
}
