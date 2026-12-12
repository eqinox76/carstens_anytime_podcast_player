// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:anytime/core/utils.dart';
import 'package:anytime/entities/chapter.dart';
import 'package:anytime/entities/downloadable.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/entities/transcript.dart';
import 'package:anytime/repository/repository.dart';
import 'package:anytime/services/download/download_manager.dart';
import 'package:anytime/services/download/download_service.dart';
import 'package:anytime/services/podcast/podcast_service.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:logging/logging.dart';
import 'package:mp3_info/mp3_info.dart';

/// An implementation of a [DownloadService] that handles downloading
/// of episodes on mobile.
class MobileDownloadService extends DownloadService {
  final log = Logger('MobileDownloadService');
  final Repository repository;
  final DownloadManager downloadManager;
  final PodcastService podcastService;
  final Future<void> Function(Episode episode)? onAutoDownloadComplete;
  late final StreamSubscription<DownloadProgress> _downloadSubscription;

  MobileDownloadService({
    required this.repository,
    required this.downloadManager,
    required this.podcastService,
    this.onAutoDownloadComplete,
  }) {
    _downloadSubscription = downloadManager.downloadProgress.listen(_updateDownloadProgress);
  }

  @override
  void dispose() {
    _downloadSubscription.cancel();
    downloadManager.dispose();
  }

  @override
  Future<bool> downloadEpisode(Episode episode) async {
    try {
      final season = episode.season > 0 ? episode.season.toString() : '';
      final epno = episode.episode > 0 ? episode.episode.toString() : '';
      var dirty = false;

      // If this episode contains chapter, fetch them first.
      if (episode.hasChapters && episode.chaptersUrl != null) {
        var chapters = await podcastService.loadChaptersByUrl(url: episode.chaptersUrl!);

        episode.chapters = chapters;

        dirty = true;
      }

      // Next, if the episode supports transcripts download that next. Vtt takes precedence, followed
      // by json then SRT.
      if (episode.hasTranscripts) {
        var sub = episode.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.vtt);
        sub ??= episode.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.json);
        sub ??= episode.transcriptUrls.firstWhereOrNull((element) => element.type == TranscriptFormat.subrip);

        if (sub != null) {
          var transcript = await podcastService.loadTranscriptByUrl(transcriptUrl: sub);

          transcript = await podcastService.saveTranscript(transcript);

          episode.transcript = transcript;
          episode.transcriptId = transcript.id;

          dirty = true;
        }
      }

      if (dirty) {
        await podcastService.saveEpisode(episode);
      }

      final episodePath = await resolveDirectory(episode: episode);
      final downloadPath = await resolveDirectory(episode: episode, full: true);
      var uri = Uri.parse(episode.contentUrl!);

      // Ensure the download directory exists
      await createDownloadDirectory(episode);

      // Filename should be last segment of URI.
      var filename = safeFile(uri.pathSegments.lastWhereOrNull((e) => e.toLowerCase().endsWith('.mp3')));

      filename ??= safeFile(uri.pathSegments.lastWhereOrNull((e) => e.toLowerCase().endsWith('.m4a')));

      if (filename == null) {
        //TODO: Handle unsupported format.
      } else {
        // The last segment could also be a full URL. Take a second pass.
        if (filename.contains('/')) {
          try {
            uri = Uri.parse(filename);
            filename = uri.pathSegments.last;
          } on FormatException {
            // It wasn't a URL...
          }
        }

        // Some podcasts use the same file name for each episode. If we have a
        // season and/or episode number provided by iTunes we can use that. We
        // will also append the filename with the publication date if available.
        var pubDate = '';

        if (episode.publicationDate != null) {
          pubDate = '${episode.publicationDate!.millisecondsSinceEpoch ~/ 1000}-';
        }

        filename = '$season$epno$pubDate$filename';

        log.fine('Download episode (${episode.title}) $filename to $downloadPath/$filename');

        final taskId = await downloadManager.enqueueTask(episode.contentUrl!, downloadPath, filename);

        // Update the episode with download data
        episode.filepath = episodePath;
        episode.filename = filename;
        episode.downloadTaskId = taskId;
        episode.downloadState = DownloadState.downloading;
        episode.downloadPercentage = 0;

        await repository.saveEpisode(episode);

        return true;
      }

      return false;
    } catch (e, stack) {
      log.warning('Episode download failed (${episode.title})', e, stack);
      return false;
    }
  }

  Future<void> _updateDownloadProgress(DownloadProgress progress) async {
    var episode = await repository.findEpisodeByTaskId(progress.id);

    if (episode != null) {
      // We might be called during the cleanup routine during startup.
      // Do not bother updating if nothing has changed.
      if (episode.downloadPercentage != progress.percentage || episode.downloadState != progress.status) {
        episode.downloadPercentage = progress.percentage;
        episode.downloadState = progress.status;

        var shouldAutoQueue = false;

        if (progress.status == DownloadState.downloaded && progress.percentage == 100) {
          if (episode.queueAfterDownload) {
            shouldAutoQueue = !episode.played;
            episode.queueAfterDownload = false;
          }

          if (!episode.hasChapters || episode.duration == 0) {
            final filename = await resolvePath(episode);

            try {
              final metadata = await Isolate.run(() => _extractMp3Metadata(filename));

              /// If we do not have PC2.0 chapters, maybe we have ID3 ones.
              if (!episode.hasChapters && metadata.chapters.isNotEmpty) {
                episode.chapters.addAll(metadata.chapters);
              }

              // If we do not have a duration for this file - let's calculate it
              if (episode.duration == 0 && metadata.durationSeconds > 0) {
                episode.duration = metadata.durationSeconds;
              }
            } catch (e, s) {
              log.warning('Error processing file $filename', e, s);
            }
          }
        } else if (progress.status == DownloadState.failed || progress.status == DownloadState.cancelled) {
          episode.queueAfterDownload = false;
        }

        await repository.saveEpisode(episode);

        if (shouldAutoQueue && onAutoDownloadComplete != null) {
          try {
            await onAutoDownloadComplete!(episode);
          } catch (e, s) {
            log.warning('Error queueing auto-downloaded episode ${episode.guid}', e, s);
          }
        }
      }
    }
  }

  static ({List<Chapter> chapters, int durationSeconds}) _extractMp3Metadata(String filename) {
    final file = File(filename);
    final fileLength = file.lengthSync();
    if (fileLength < 10) {
      return (chapters: const <Chapter>[], durationSeconds: 0);
    }

    final raf = file.openSync(mode: FileMode.read);
    try {
      final header = raf.readSync(10);
      final id3Size = MP3Processor().isID3Tagged(header);
      final readLength = math.min(fileLength, id3Size + 16384);
      raf.setPositionSync(0);
      final bytes = raf.readSync(readLength);

      final mp3Info = MP3Processor.fromBytes(bytes);
      final chapters = <Chapter>[];

      final tags = mp3Info.id3;
      if (tags != null && tags.chapters.isNotEmpty) {
        for (var chapter in tags.chapters) {
          chapters.add(Chapter(
            title: chapter.title ?? '',
            imageUrl: null,
            startTime: chapter.startTime / 1000.0,
            endTime: 0.0,
          ));
        }
      }

      var durationSeconds = 0;
      if (mp3Info.bitrate > 0) {
        final audioBytes = math.max(0, fileLength - id3Size);
        durationSeconds = ((audioBytes * 8) / (mp3Info.bitrate * 1000)).floor();
      }

      return (chapters: chapters, durationSeconds: durationSeconds);
    } finally {
      raf.closeSync();
    }
  }
}
