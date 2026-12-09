// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/podcast_bloc.dart';
import 'package:anytime/bloc/podcast/queue_bloc.dart';
import 'package:anytime/entities/podcast.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/state/queue_event_state.dart';
import 'package:anytime/ui/widgets/episode_tile.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// This class is responsible for rendering the Up Next queue feature.
///
/// The user can see the current queue, re-arrange items in the queue,
/// or remove individual items.
class UpNextView extends StatelessWidget {
  const UpNextView({super.key});

  @override
  Widget build(BuildContext context) {
    final queueBloc = Provider.of<QueueBloc>(context, listen: false);
    final podcastBloc = Provider.of<PodcastBloc>(context, listen: false);

    return StreamBuilder<QueueState>(
        initialData: QueueEmptyState(),
        stream: queueBloc.queue,
        builder: (context, snapshot) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16.0, 8.0, 8.0, 8.0),
                    child: Text(
                      L.of(context)!.playing_next_queue_label,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4.0, 8.0, 16.0, 8.0),
                    child: Builder(builder: (context) {
                      final isEmpty = !snapshot.hasData || snapshot.data!.queue.isEmpty;
                      final sortOrder = snapshot.data?.sortOrder ?? QueueSortOrder.newestFirst;
                      final nextSortOrder = sortOrder == QueueSortOrder.newestFirst
                          ? QueueSortOrder.byPodcast
                          : QueueSortOrder.newestFirst;
                      final color = isEmpty ? Theme.of(context).disabledColor : Theme.of(context).primaryColor;

                      return TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: isEmpty
                            ? null
                            : () {
                                queueBloc.queueEvent(QueueSortEvent(sortOrder: nextSortOrder));
                              },
                        icon: Icon(
                          sortOrder == QueueSortOrder.newestFirst ? Icons.schedule : Icons.podcasts,
                          size: 16.0,
                          color: color,
                        ),
                        label: Text(
                          sortOrder == QueueSortOrder.newestFirst ? 'Newest first' : 'By podcast',
                          style: Theme.of(context).textTheme.titleSmall!.copyWith(
                                fontSize: 12.0,
                                color: color,
                              ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
              snapshot.hasData && snapshot.data!.queue.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(24.0, 36.0, 24.0, 24.0),
                      child: Container(
                        decoration: BoxDecoration(
                            color: Theme.of(context).dividerColor,
                            border: Border.all(
                              color: Theme.of(context).dividerColor,
                            ),
                            borderRadius: const BorderRadius.all(Radius.circular(10))),
                        child: Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Text(
                            L.of(context)!.empty_queue_message,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                    )
                  : Expanded(
                      child: StreamBuilder<List<Podcast>>(
                        stream: podcastBloc.subscriptions,
                        initialData: podcastBloc.subscriptions.valueOrNull,
                        builder: (context, subsSnapshot) {
                          final subscriptionImages = <String, String>{
                            for (final podcast in subsSnapshot.data ?? const <Podcast>[])
                              if (podcast.guid != null &&
                                  podcast.guid!.isNotEmpty &&
                                  podcast.imageUrl != null &&
                                  podcast.imageUrl!.isNotEmpty)
                                podcast.guid!: podcast.imageUrl!,
                          };

                          return ReorderableListView.builder(
                            buildDefaultDragHandles: false,
                            shrinkWrap: true,
                            padding: const EdgeInsets.all(8),
                            itemCount: snapshot.hasData ? snapshot.data!.queue.length : 0,
                            itemBuilder: (BuildContext context, int index) {
                              final episode = snapshot.data!.queue[index];
                              final isPlaying = snapshot.data!.playing?.guid == episode.guid;
                              final subscriptionImageUrl = subscriptionImages[episode.pguid];

                              return Dismissible(
                                key: ValueKey('disqueue${episode.guid}'),
                                direction: DismissDirection.endToStart,
                                onDismissed: (direction) {
                                  queueBloc.queueEvent(QueueRemoveEvent(episode: episode));
                                },
                                child: EpisodeTile(
                                  key: ValueKey('tilequeue${episode.guid}'),
                                  episode: episode,
                                  playing: isPlaying,
                                  queued: true,
                                  reorderIndex: index,
                                  imageUrl: subscriptionImageUrl,
                                ),
                              );
                            },
                            onReorderItem: (int oldIndex, int newIndex) {
                              queueBloc.queueEvent(QueueMoveEvent(
                                episode: snapshot.data!.queue[oldIndex],
                                oldIndex: oldIndex,
                                newIndex: newIndex,
                              ));
                            },
                          );
                        },
                      ),
                    ),
            ],
          );
        });
  }
}
