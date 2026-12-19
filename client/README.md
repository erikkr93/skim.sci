# skim.sci Client (Flutter)

Cross-platform Flutter client for **iOS**, **Android**, **Windows desktop**, and **Web**.

## Capabilities

- **Scientific Areas**: Create, edit, delete, and toggle daily scanning for independent scientific areas (natural-language scope, keywords, exclude terms, arXiv categories, editable `search_queries` and `biorxiv_categories`, regenerate-queries toggle, seed papers by DOI/arXiv ID with auto-hydration on the next scan, and recent scan-run history).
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

## Live Web Deployment (GitHub Pages)

The Web client is built and published automatically by `.github/workflows/deploy-web.yml` to:

- **`https://erikkr93.github.io/skim.sci/`**

The workflow triggers on pushes to `main` touching `client/**` or `.github/workflows/deploy-web.yml` (and on manual `workflow_dispatch`). It scaffolds `client/web/` into a temp directory (`$RUNNER_TEMP/_flutter_web_scaffold`) if absent, runs `flutter analyze --no-fatal-infos` and `flutter test`, builds with `--release --base-href "/skim.sci/"`, and deploys `client/build/web` using GitHub Pages Actions.

### One-Time Setup

1. **Public repository (GitHub Free)**: GitHub Pages requires a public repo on GitHub Free. This is safe because all privileged secrets stay in GitHub Actions Secrets, the client only embeds `SUPABASE_URL` and the public publishable `SUPABASE_ANON_KEY`, and all data and PDFs are protected by Supabase Auth + RLS.
2. **GitHub Pages Source**: Open **GitHub → Settings → Pages** and set **Source** to **GitHub Actions**.
3. **Supabase Redirect URLs & Signups**: Open **Supabase → Authentication → URL Configuration** and add `https://erikkr93.github.io/skim.sci/` to **Redirect URLs**. After creating your single user account, disable new signups in Supabase Auth settings.

## Checks & Tests

```bash
cd client
flutter analyze
flutter test
```
