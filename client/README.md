# skim.sci Client (Flutter)

Cross-platform Flutter client for **iOS**, **Android**, **Windows desktop**, and **Web**.

## Capabilities

- **Scientific Areas**: Create, edit, delete, and toggle daily scanning for independent scientific areas (natural-language scope, keywords, exclude terms, arXiv categories).
- **Daily Triage Deck**: Smooth draggable card deck (right = Include, left = Exclude, up = Defer), optional exclude-reason chips (`off-topic`, `low novelty`, `methods mismatch`, `already read`), Undo stack, and desktop keyboard shortcuts:
  - `→` / `I`: Include
  - `←` / `E`: Exclude
  - `↑` / `S`: Defer
  - `Space`: Expand / collapse abstract
  - `Z`: Undo last decision
- **Included Papers & Deep Analysis**: Responsive split-pane master-detail on desktop (`>= 900px`) and pushed route on mobile. Shows analysis status & depth (`full_text` vs `abstract_only`), structured findings, grounding quotes, frontier movement summary, typed lineage relations, external DOI/arXiv/OA links, and manual PDF upload (`paper-fulltext` bucket via `file_picker`).
- **Living Scientific Questions**: Status filters (`all`, `open`, `active`, `partially_addressed`, `resolved`) and expandable evolution timelines (`question_events`).
- **Adaptive Material 3 Theme**: Light and dark mode with responsive navigation (`NavigationRail` on wide screens, `NavigationBar` on mobile).

## Prerequisites

Install [Flutter stable](https://docs.flutter.dev/get-started/install) (`sdk: >=3.5.0 <4.0.0`).

Platform runner folders (`android/`, `ios/`, `windows/`, `web/`) can be generated without overwriting `lib/` or `pubspec.yaml`:

```bash
# Example: scaffold Windows runner from a temp directory
mkdir _flutter_scaffold && cd _flutter_scaffold
flutter create --org sci.skim --project-name skim_sci --platforms=windows .
cp -r windows ../client/windows
cd .. && rm -rf _flutter_scaffold
```

## Running Locally

Pass your Supabase project URL and **anon** (publishable) key via `--dart-define`:

```bash
cd client
flutter pub get

# Windows desktop
flutter run -d windows \
  --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY

# Web (Chrome)
flutter run -d chrome \
  --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY

# Android / iOS device or emulator
flutter run \
  --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY
```

If launched without `--dart-define` values, the app displays an in-app setup guide instead of crashing.

## Checks & Tests

```bash
cd client
flutter analyze
flutter test
```
