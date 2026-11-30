// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/entities/podcast.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/ui/widgets/action_text.dart';
import 'package:flutter/material.dart';

/// Dialog allowing the user to configure the per-subscription skip-beginning
/// duration in 10-second steps (0s = Off, up to 120s).
class SkipBeginningDialog extends StatefulWidget {
  final int initialSeconds;

  const SkipBeginningDialog({
    super.key,
    required this.initialSeconds,
  });

  @override
  State<SkipBeginningDialog> createState() => _SkipBeginningDialogState();
}

class _SkipBeginningDialogState extends State<SkipBeginningDialog> {
  static const int _stepSeconds = 10;
  static const int _divisions = Podcast.maxSkipBeginningSeconds ~/ _stepSeconds;

  late int _seconds;

  @override
  void initState() {
    super.initState();
    final clamped = widget.initialSeconds.clamp(0, Podcast.maxSkipBeginningSeconds);
    _seconds = (clamped / _stepSeconds).round() * _stepSeconds;
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context)!;
    final theme = Theme.of(context);
    final valueLabel = _seconds == 0 ? l.skip_beginning_off_label : '${_seconds}s';

    return AlertDialog(
      title: Text(
        l.skip_beginning_label,
        style: theme.textTheme.titleLarge,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.skip_beginning_subtitle,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16.0),
          Text(
            valueLabel,
            style: theme.textTheme.headlineSmall,
          ),
          Slider(
            value: _seconds.toDouble(),
            min: 0,
            max: Podcast.maxSkipBeginningSeconds.toDouble(),
            divisions: _divisions,
            label: valueLabel,
            onChanged: (value) {
              setState(() {
                _seconds = (value / _stepSeconds).round() * _stepSeconds;
              });
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop<int?>(context, null),
          child: ActionText(l.cancel_button_label),
        ),
        TextButton(
          onPressed: () => Navigator.pop<int>(context, _seconds),
          child: ActionText(l.ok_button_label),
        ),
      ],
    );
  }
}
