# AGENTS.md

## Project & Architecture
- **Base:** Public fork of Anytime Podcast Player (Dart/Flutter, **BSD-3-Clause** license) targeting Android.
- **Stack:** Strictly follow the existing architecture—**BLoC** for state management, **Sembast** for local NoSQL persistence, `audio_service` for background playback, and `podcast_search` for **Podcast Index** and **iTunes** search.

## Core Priorities
- **Minimalism:** Keep code and features minimalistic.
- **Single User:** Specialised for one user.
- **Search & Stability:** Prioritize Android playback stability and fast search across remote directories and local feeds.

## Cloud VM & Build Rules
- **Testing:** Write idiomatic Dart and verify changes with `flutter analyze` (no new warnings/errors; ignore pre-existing deprecation `info`s) and `flutter test`.
- **No APK Builds in VM:** Do **not** install the Android SDK/Gradle or run `flutter build apk` in this Remote Agent environment. GitHub Actions handles signed release APK builds.

## Guardrails
- **Dependencies:** Before adding any package to `pubspec.yaml`, verify it is actively maintained and BSD-3-Clause compatible.
- **Risk Checks:** Explicitly flag any changes that could affect Sembast database persistence or Android audio focus.

## Git & Commits
- **Branching:** Work directly on `master` (single-branch workflow); do not create feature branches or PRs unless asked.
- **Commit Messages:** Keep commit titles short and put details in the commit description.
- **Scope:** One commit per feature or fix.
- **Versioning:** Release `versionName` and `versionCode` are set automatically in `.github/workflows/build.yml` (`300 + github.run_number`); do not manually bump `pubspec.yaml` on every commit.
- **Pre-Push Review:** Before pushing changes, start a `research` subagent to review the commit, focusing on code style, minimalism, whether `README.md` or `docs/features/` needs updating, and—when Kotlin files under `android/` change—a fast Kotlin check (syntax/nullability/escaping, compile-classpath visibility of referenced plugin classes and their supertypes across Gradle `implementation` vs `api`, and exact reflection targets against `.pub-cache`). If significant changes are made as a result of the review, start another review. Always wait for user confirmation after the review before pushing.
