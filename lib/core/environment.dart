// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

/// The key required when searching via PodcastIndex.org.
const podcastIndexKey = String.fromEnvironment('PINDEX_KEY', defaultValue: '');

/// The secret required when searching via PodcastIndex.org.
const podcastIndexSecret = String.fromEnvironment('PINDEX_SECRET', defaultValue: '');

/// Allows a user to override the default user agent string.
const userAgentAppString = String.fromEnvironment('USER_AGENT', defaultValue: '');

/// Link to a feedback form. This will be shown in the main overflow menu if set
const feedbackUrl = String.fromEnvironment('FEEDBACK_URL', defaultValue: '');

/// App version injected at build time via --dart-define=APP_VERSION=...
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

/// Commit date injected at build time via --dart-define=COMMIT_DATE=YYYY-MM-DD.
const commitDate = String.fromEnvironment('COMMIT_DATE', defaultValue: '');

/// This class stores version information for Anytime. This is used for user agent
/// strings when interacting with APIs and RSS feeds, and in the About dialog.
///
/// The user agent string can be overridden by passing in the USER_AGENT variable
/// using dart-define.
class Environment {
  static const _applicationName = 'Anytime';
  static const _applicationUrl = 'https://github.com/eqinox76/carstens_anytime_podcast_player';

  static var _agentString = userAgentAppString;

  static String userAgent() {
    if (_agentString.isEmpty) {
      var platform = '${Platform.operatingSystem} ${Platform.operatingSystemVersion}'.trim();

      _agentString = '$_applicationName/$appVersion (phone;$platform) $_applicationUrl';
    }

    return _agentString;
  }

  static String get projectVersion => appVersion;

  static String get aboutVersion => commitDate.isEmpty ? 'v$projectVersion' : 'v$projectVersion ($commitDate)';
}
