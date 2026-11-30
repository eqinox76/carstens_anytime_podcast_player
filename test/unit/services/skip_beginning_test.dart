// Copyright 2020 Ben Hills and the project contributors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:anytime/entities/podcast.dart';
import 'package:anytime/l10n/L.dart';
import 'package:anytime/repository/sembast/sembast_repository.dart';
import 'package:anytime/ui/widgets/skip_beginning_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../mocks/mock_path_provider.dart';

void main() {
  group('Podcast.skipBeginningSeconds', () {
    test('defaults to 0', () {
      final podcast = Podcast(
        guid: 'guid-1',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Test Podcast',
      );

      expect(podcast.skipBeginningSeconds, 0);
    });

    test('serializes and deserializes via toMap/fromMap', () {
      final podcast = Podcast(
        guid: 'guid-1',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Test Podcast',
        skipBeginningSeconds: 50,
      );

      final map = podcast.toMap();
      expect(map['skipBeginningSeconds'], 50);

      final restored = Podcast.fromMap(1, map);
      expect(restored.skipBeginningSeconds, 50);
    });

    test('fromMap defaults missing value to 0 and clamps out-of-range values', () {
      final baseMap = Podcast(
        guid: 'guid-1',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Test Podcast',
      ).toMap();

      baseMap.remove('skipBeginningSeconds');
      expect(Podcast.fromMap(1, baseMap).skipBeginningSeconds, 0);

      baseMap['skipBeginningSeconds'] = -10;
      expect(Podcast.fromMap(1, baseMap).skipBeginningSeconds, 0);

      baseMap['skipBeginningSeconds'] = 300;
      expect(Podcast.fromMap(1, baseMap).skipBeginningSeconds, 120);
    });
  });

  group('SembastRepository skipBeginningSeconds persistence', () {
    late SembastRepository repository;

    setUp(() {
      PathProviderPlatform.instance = MockPathProvder();
      repository = SembastRepository(cleanup: false);
    });

    tearDown(() async {
      await repository.close();
      final f = File('${Directory.systemTemp.path}/anytime.db');
      if (f.existsSync()) {
        f.deleteSync();
      }
    });

    test('persists and reloads skipBeginningSeconds', () async {
      final podcast = Podcast(
        guid: 'https://example.com/feed.xml',
        url: 'https://example.com/feed.xml',
        link: 'https://example.com',
        title: 'Test Podcast',
        skipBeginningSeconds: 60,
      );

      final saved = await repository.savePodcast(podcast);
      final loaded = await repository.findPodcastByGuid(saved.guid!);

      expect(loaded, isNotNull);
      expect(loaded!.skipBeginningSeconds, 60);
    });
  });

  group('SkipBeginningDialog', () {
    Widget buildApp({required int initialSeconds, required ValueChanged<int?> onResult}) {
      return MaterialApp(
        localizationsDelegates: const [
          AnytimeLocalisationsDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  final result = await showDialog<int>(
                    context: context,
                    builder: (_) => SkipBeginningDialog(initialSeconds: initialSeconds),
                  );
                  onResult(result);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('shows Off for 0s and snaps slider to 10s steps', (tester) async {
      int? dialogResult;
      await tester.pumpWidget(buildApp(
        initialSeconds: 0,
        onResult: (value) => dialogResult = value,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Off'), findsOneWidget);

      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.min, 0.0);
      expect(slider.max, 120.0);
      expect(slider.divisions, 12);

      // Tap the middle of the slider (60s)
      await tester.tap(find.byType(Slider));
      await tester.pumpAndSettle();
      expect(find.text('60s'), findsOneWidget);

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(dialogResult, 60);
    });

    testWidgets('cancel returns null', (tester) async {
      int? dialogResult = 99;
      await tester.pumpWidget(buildApp(
        initialSeconds: 30,
        onResult: (value) => dialogResult = value,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('30s'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(dialogResult, isNull);
    });
  });
}
