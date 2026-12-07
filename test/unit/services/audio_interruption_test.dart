// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:anytime/services/audio/default_audio_player_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('podcastAudioSessionConfiguration', () {
    test('configures Android speech audio attributes and pauses when ducked', () {
      expect(
        podcastAudioSessionConfiguration.androidAudioAttributes?.contentType,
        AndroidAudioContentType.speech,
      );
      expect(
        podcastAudioSessionConfiguration.androidAudioAttributes?.usage,
        AndroidAudioUsage.media,
      );
      expect(
        podcastAudioSessionConfiguration.androidAudioFocusGainType,
        AndroidAudioFocusGainType.gain,
      );
      expect(
        podcastAudioSessionConfiguration.androidWillPauseWhenDucked,
        isTrue,
      );
    });
  });

  group('AudioInterruptionController', () {
    late bool playerPlaying;
    late int pausePlayerCalls;
    late int resumePlayerCalls;
    late int pauseSessionCalls;
    late int broadcastStateCalls;
    late AudioInterruptionController controller;

    setUp(() {
      playerPlaying = false;
      pausePlayerCalls = 0;
      resumePlayerCalls = 0;
      pauseSessionCalls = 0;
      broadcastStateCalls = 0;

      controller = AudioInterruptionController(
        isPlayerPlaying: () => playerPlaying,
        pausePlayer: () {
          expect(controller.transientlyInterrupted, isTrue);
          pausePlayerCalls++;
          playerPlaying = false;
        },
        resumePlayer: () {
          expect(controller.transientlyInterrupted, isFalse);
          resumePlayerCalls++;
          playerPlaying = true;
        },
        pauseSession: () {
          pauseSessionCalls++;
          controller.clearTransientInterruption();
          playerPlaying = false;
        },
        broadcastState: () {
          broadcastStateCalls++;
        },
      );
    });

    test('pauses player on transient pause interruption and resumes when focus returns', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));

      expect(pausePlayerCalls, 1);
      expect(pauseSessionCalls, 0);
      expect(playerPlaying, isFalse);
      expect(controller.transientlyInterrupted, isTrue);
      expect(controller.effectivePlaying, isTrue);
      expect(controller.effectiveSpeed(1.5), 0.0);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.pause));

      expect(resumePlayerCalls, 1);
      expect(playerPlaying, isTrue);
      expect(controller.transientlyInterrupted, isFalse);
      expect(controller.effectivePlaying, isTrue);
      expect(controller.effectiveSpeed(1.5), 1.5);
    });

    test('pauses player on duck interruption and resumes when duck ends', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.duck));

      expect(pausePlayerCalls, 1);
      expect(playerPlaying, isFalse);
      expect(controller.transientlyInterrupted, isTrue);
      expect(controller.effectivePlaying, isTrue);
      expect(controller.effectiveSpeed(1.2), 0.0);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.duck));

      expect(resumePlayerCalls, 1);
      expect(playerPlaying, isTrue);
      expect(controller.transientlyInterrupted, isFalse);
      expect(controller.effectiveSpeed(1.2), 1.2);
    });

    test('does not pause or auto-resume when already paused', () {
      playerPlaying = false;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));
      expect(pausePlayerCalls, 0);
      expect(controller.transientlyInterrupted, isFalse);
      expect(controller.effectivePlaying, isFalse);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.pause));
      expect(resumePlayerCalls, 0);
      expect(playerPlaying, isFalse);
    });

    test('handles back-to-back transient begin events without losing resume state', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.duck));
      expect(pausePlayerCalls, 1);
      expect(controller.transientlyInterrupted, isTrue);

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));
      expect(pausePlayerCalls, 1);
      expect(controller.transientlyInterrupted, isTrue);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.pause));
      expect(resumePlayerCalls, 1);
      expect(playerPlaying, isTrue);
      expect(controller.transientlyInterrupted, isFalse);
    });

    test('manual pause during transient interruption suppresses auto-resume', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));
      expect(controller.transientlyInterrupted, isTrue);

      final wasInterrupted = controller.clearTransientInterruption();
      expect(wasInterrupted, isTrue);
      expect(controller.transientlyInterrupted, isFalse);
      expect(controller.effectivePlaying, isFalse);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.pause));
      expect(resumePlayerCalls, 0);
      expect(playerPlaying, isFalse);
    });

    test('calls pauseSession on permanent unknown interruption while playing or transiently interrupted', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
      expect(pauseSessionCalls, 1);
      expect(pausePlayerCalls, 0);
      expect(controller.transientlyInterrupted, isFalse);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.pause));
      expect(resumePlayerCalls, 0);

      playerPlaying = true;
      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.duck));
      expect(controller.transientlyInterrupted, isTrue);

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
      expect(pauseSessionCalls, 2);
      expect(controller.transientlyInterrupted, isFalse);
    });

    test('clears transient interruption and broadcasts state on unknown interruption end', () {
      playerPlaying = true;

      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));
      expect(controller.transientlyInterrupted, isTrue);

      controller.handleInterruption(AudioInterruptionEvent(false, AudioInterruptionType.unknown));

      expect(controller.transientlyInterrupted, isFalse);
      expect(controller.effectivePlaying, isFalse);
      expect(resumePlayerCalls, 0);
      expect(broadcastStateCalls, 1);
    });

    test('handleBecomingNoisy pauses session when playing or transiently interrupted only', () {
      playerPlaying = false;
      controller.handleBecomingNoisy();
      expect(pauseSessionCalls, 0);

      playerPlaying = true;
      controller.handleBecomingNoisy();
      expect(pauseSessionCalls, 1);

      playerPlaying = true;
      controller.handleInterruption(AudioInterruptionEvent(true, AudioInterruptionType.pause));
      expect(controller.transientlyInterrupted, isTrue);
      controller.handleBecomingNoisy();
      expect(pauseSessionCalls, 2);
      expect(controller.transientlyInterrupted, isFalse);
    });
  });
}
