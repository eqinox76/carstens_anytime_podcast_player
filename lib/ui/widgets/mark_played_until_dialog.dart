// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/bloc/podcast/podcast_bloc.dart';
import 'package:anytime/entities/episode.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/ui/widgets/action_text.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Dialog allowing the user to mark all episodes of a podcast as played up to
/// and including a chosen cutoff date or specific episode.
class MarkPlayedUntilDialog extends StatefulWidget {
  final List<Episode> episodes;

  const MarkPlayedUntilDialog({
    super.key,
    required this.episodes,
  });

  @override
  State<MarkPlayedUntilDialog> createState() => _MarkPlayedUntilDialogState();
}

class _MarkPlayedUntilDialogState extends State<MarkPlayedUntilDialog> {
  static final DateFormat _dateFormat = DateFormat('yyyy-MM-dd');

  final TextEditingController _searchController = TextEditingController();
  late final List<Episode> _sortedEpisodes;

  DateTime? _selectedDate;
  Episode? _selectedEpisode;

  @override
  void initState() {
    super.initState();
    _sortedEpisodes = List<Episode>.from(widget.episodes)
      ..sort((a, b) {
        final da = a.publicationDate;
        final db = b.publicationDate;
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return db.compareTo(da);
      });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  MarkPlayedUntilCutoff? get _cutoff {
    if (_selectedEpisode != null) {
      return MarkPlayedUntilCutoff.byEpisode(_selectedEpisode!);
    }
    if (_selectedDate != null) {
      return MarkPlayedUntilCutoff.byDate(_selectedDate!);
    }
    return null;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final dates = _sortedEpisodes.map((e) => e.publicationDate?.toLocal()).whereType<DateTime>().toList();

    var firstDate = DateTime(2000);
    var lastDate = DateTime(now.year + 1, 12, 31);

    if (dates.isNotEmpty) {
      final minEp = dates.reduce((a, b) => a.isBefore(b) ? a : b);
      final maxEp = dates.reduce((a, b) => a.isAfter(b) ? a : b);
      firstDate = DateTime(minEp.year, minEp.month, minEp.day);
      final maxDay = DateTime(maxEp.year, maxEp.month, maxEp.day);
      lastDate = maxDay.isAfter(now) ? maxDay : DateTime(now.year, now.month, now.day);
      if (firstDate.isAfter(lastDate)) {
        firstDate = lastDate;
      }
    }

    var initialDate = _selectedDate ?? now;
    if (initialDate.isBefore(firstDate)) initialDate = firstDate;
    if (initialDate.isAfter(lastDate)) initialDate = lastDate;

    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );

    if (picked != null && mounted) {
      setState(() {
        _selectedDate = picked;
        _selectedEpisode = null;
      });
    }
  }

  List<Episode> get _filteredEpisodes {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) {
      return _sortedEpisodes;
    }

    return _sortedEpisodes.where((e) {
      final title = (e.title ?? '').toLowerCase();
      final epNum = e.episode > 0 ? '${e.episode}' : '';
      final dateStr = e.publicationDate != null ? _dateFormat.format(e.publicationDate!.toLocal()) : '';
      return title.contains(query) || epNum.contains(query) || dateStr.contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context)!;
    final theme = Theme.of(context);
    final filtered = _filteredEpisodes;
    final cutoff = _cutoff;
    final matchCount = cutoff == null ? 0 : filterEpisodesPlayedUntil(widget.episodes, cutoff).length;

    return AlertDialog(
      scrollable: true,
      title: Text(
        l.mark_episodes_played_until_label,
        style: theme.textTheme.titleLarge,
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.calendar_today_outlined, size: 18.0),
              label: Text(
                _selectedDate == null ? l.mark_played_until_pick_date_label : _dateFormat.format(_selectedDate!),
              ),
              onPressed: _pickDate,
            ),
            const SizedBox(height: 8.0),
            TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: l.mark_played_until_search_hint,
                prefixIcon: const Icon(Icons.search, size: 18.0),
                isDense: true,
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18.0),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8.0),
            SizedBox(
              height: 220.0,
              child: ListView.builder(
                itemCount: filtered.length,
                itemBuilder: (context, index) {
                  final ep = filtered[index];
                  final isSelected = _selectedEpisode?.guid == ep.guid;
                  final dateStr =
                      ep.publicationDate != null ? _dateFormat.format(ep.publicationDate!.toLocal()) : '';
                  final subtitle = ep.episode > 0 && dateStr.isNotEmpty
                      ? 'Ep. ${ep.episode} · $dateStr'
                      : (ep.episode > 0 ? 'Ep. ${ep.episode}' : dateStr);

                  return ListTile(
                    dense: true,
                    selected: isSelected,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4.0),
                    title: Opacity(
                      opacity: ep.played ? 0.5 : 1.0,
                      child: Text(
                        ep.title ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    subtitle: subtitle.isNotEmpty ? Text(subtitle) : null,
                    trailing: isSelected ? const Icon(Icons.check, size: 18.0) : null,
                    onTap: () {
                      setState(() {
                        _selectedEpisode = ep;
                        _selectedDate = ep.publicationDate?.toLocal();
                      });
                    },
                  );
                },
              ),
            ),
            if (cutoff != null) ...[
              const SizedBox(height: 8.0),
              Text(
                l.mark_played_until_count_label(matchCount),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop<MarkPlayedUntilCutoff?>(context, null),
          child: ActionText(l.cancel_button_label),
        ),
        TextButton(
          onPressed: cutoff == null ? null : () => Navigator.pop<MarkPlayedUntilCutoff?>(context, cutoff),
          child: ActionText(l.ok_button_label),
        ),
      ],
    );
  }
}
