# skim.sci

Daily scientific literature discovery, swipe triage, deep synthesis, and living research-question tracking across user-defined scientific areas.

## Stack & Compute Strategy

- **Client**: Flutter (`client/`) — live Web UI on GitHub Pages (`https://erikkr93.github.io/skim.sci/`), Windows desktop binary, iOS, and Android.
- **Database, Auth & Storage**: Supabase (`supabase/`, project `whwropnmxpasmuwtcoac`) — PostgreSQL 17 + `pgvector` (`extensions.vector(768)`), Auth, Storage (`paper-fulltext` private bucket), and RLS.
- **Scheduled Compute ($0/month)**: **GitHub Actions** (`.github/workflows/daily-scan.yml`) runs daily at **05:00 UTC** for Phases 1–3.
- **On-Demand Compute (Optional)**: `backend/Dockerfile` is Cloud Run-ready whenever instant HTTP/webhook latency is needed.
- **Design Scope**: Single-user first (with `user_id` + RLS baked in). Each scientific area is scanned, embedded, analyzed, and evolved independently.

## Repository Layout

```text
skim.sci/
├── .github/workflows/
│   ├── ci.yml                                   # Backend lint/tests + Flutter Windows build
│   ├── daily-scan.yml                           # Scheduled daily discovery & analysis
│   └── deploy-web.yml                           # Flutter Web build & GitHub Pages deploy
├── backend/
│   ├── app/                                     # FastAPI API, CLI, discovery & analysis pipelines
│   ├── tests/
│   ├── Dockerfile                               # Cloud Run-ready container
│   └── pyproject.toml
├── client/                                      # Flutter app (iOS, Android, Windows, Web)
├── docs/
│   └── architecture.md
├── supabase/
│   ├── config.toml
│   ├── seed.sql
│   └── migrations/
│       ├── 20261219000000_initial_schema.sql
│       └── 20261219180000_vector_rpc_helpers.sql
├── .env.example
└── .gitignore
```

## 1. Supabase Migrations

Apply migrations in order against your Supabase project (`whwropnmxpasmuwtcoac`, or your own fork):

1. [`supabase/migrations/20261219000000_initial_schema.sql`](supabase/migrations/20261219000000_initial_schema.sql) — core tables, HNSW index, RLS policies, and `paper-fulltext` bucket.
2. [`supabase/migrations/20261219180000_vector_rpc_helpers.sql`](supabase/migrations/20261219180000_vector_rpc_helpers.sql) — `match_area_included_works` and `match_area_questions` pgvector RPCs (`security invoker`, `search_path = ''`, restricted to `authenticated` / `service_role`).

You can paste them into the Supabase Dashboard **SQL Editor** or push with the CLI:

```bash
supabase db push
```

## 2. GitHub Actions Secrets & Variables

Configure these under **Settings → Secrets and variables → Actions** in GitHub:

**Secrets**

| Secret | Required | Used By |
| --- | --- | --- |
| `SUPABASE_URL` | Yes | `daily-scan.yml`, `ci.yml`, `deploy-web.yml` |
| `SUPABASE_SERVICE_ROLE_KEY` | Yes | `daily-scan.yml` |
| `GEMINI_API_KEY` | Yes | `daily-scan.yml` |
| `SUPABASE_ANON_KEY` | Recommended | `ci.yml`, `deploy-web.yml` (safe placeholder fallback if unset) |
| `OPENALEX_API_KEY` | Optional | `daily-scan.yml` |
| `OPENALEX_EMAIL` | Recommended | `daily-scan.yml` (OpenAlex polite pool) |
| `SEMANTIC_SCHOLAR_API_KEY` | Optional | `daily-scan.yml` |
| `UNPAYWALL_EMAIL` | Recommended | `daily-scan.yml` (Unpaywall OA PDF resolution) |

**Optional Repository Variables**

- `GEMINI_TRIAGE_MODEL` (default: `gemini-2.5-flash`)
- `GEMINI_ANALYSIS_MODEL` (default: `gemini-2.5-flash`)
- `GEMINI_EMBEDDING_MODEL` (default: `gemini-embedding-001`)

`daily-scan.yml` runs automatically every day at `05:00 UTC` and can also be triggered manually via **Actions → Daily Scan & Analysis → Run workflow** with optional `mode` (`run-daily`, `scan`, `analyze`), `area_id`, and `lookback_days` inputs.

## 3. Local Backend CLI

Copy `.env.example` to `backend/.env` and fill in your credentials, then:

```bash
cd backend
python -m venv .venv
# Linux/macOS: source .venv/bin/activate
# Windows PowerShell: .venv\Scripts\Activate.ps1
pip install -e ".[dev]"

# Run discovery + analysis across all active areas
python -m app.cli run-daily

# Run discovery only (optionally scoped to one area / lookback window)
python -m app.cli scan --area-id <AREA_UUID> --lookback-days 7

# Run deep analysis only (optionally scoped to one area, work, or batch size)
python -m app.cli analyze --area-id <AREA_UUID> --limit 20
python -m app.cli analyze --work-id <WORK_UUID>

# Lint & tests
ruff check app tests
pytest
```

## 4. Flutter Client (Windows, Mobile & Web)

The repository omits generated platform runner folders (`client/windows/`, etc.) until needed. To generate `client/windows/` locally **without** overwriting `client/lib/` or `client/pubspec.yaml`:

```powershell
flutter config --enable-windows-desktop
flutter create --platforms=windows --project-name skim_sci _flutter_scaffold
Copy-Item -Recurse _flutter_scaffold/windows client/windows
Remove-Item -Recurse -Force _flutter_scaffold
```

Run the app with your Supabase credentials:

```bash
cd client
flutter pub get
flutter run -d windows \
  --dart-define=SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_KEY
```

For Android/iOS/Web, generate the corresponding runner directory (`--platforms=android,ios,web`) in the same temp-folder manner and pass the same `--dart-define` flags (e.g., `flutter run -d chrome` or `flutter run -d <device>`).

### Live Web UI (GitHub Pages)

The Flutter Web client is deployed automatically via [`.github/workflows/deploy-web.yml`](.github/workflows/deploy-web.yml) to:

- **`https://erikkr93.github.io/skim.sci/`**

The workflow runs on every push to `main` touching `client/**` or `.github/workflows/deploy-web.yml`, and can also be triggered manually from **Actions → Deploy Web (GitHub Pages) → Run workflow**. Because `client/web/` is not committed, the workflow safely scaffolds `client/web/` in `$RUNNER_TEMP/_flutter_web_scaffold` without touching `lib/` or `pubspec.yaml`, runs `flutter analyze --no-fatal-infos` and `flutter test`, builds with `--base-href "/skim.sci/"`, and publishes `client/build/web` to GitHub Pages.

#### One-Time Setup

1. **Repository visibility (GitHub Free)**: GitHub Pages requires a **public** repository on GitHub Free plans. This is safe for `skim.sci` because privileged secrets (`SUPABASE_SERVICE_ROLE_KEY`, `GEMINI_API_KEY`, etc.) live exclusively in GitHub Actions Secrets, the web bundle only embeds the public `SUPABASE_URL` and publishable `SUPABASE_ANON_KEY`, and all database records and PDFs (`paper-fulltext` bucket) are enforced by Supabase Auth + Row Level Security (RLS).
2. **Enable GitHub Pages**: Go to **GitHub → Settings → Pages → Build and deployment → Source** and select **GitHub Actions**.
3. **Configure Supabase Auth**: Go to **Supabase → Authentication → URL Configuration** and add `https://erikkr93.github.io/skim.sci/` to **Redirect URLs**. After creating your single user account, **disable new signups** in Supabase Auth settings so nobody else can register.

### Area Management UI

The Flutter client (both Web and desktop/mobile) includes an upgraded Area Management UI supporting:

- Editing `search_queries` and `biorxiv_categories` alongside area scope, keywords, exclude terms, and arXiv categories
- A **regenerate-queries** toggle to refresh generated discovery queries
- Adding **seed papers** by DOI or arXiv ID, which are automatically hydrated on the next scan run
- Viewing **recent scan-run history** per area

### Building the Windows Release Binary Locally

For fast local rebuilds (with `client/windows/` cached locally and gitignored):

1. One-time setup: copy [`client/.dart_defines.example.json`](client/.dart_defines.example.json) to `client/.dart_defines.local.json` (gitignored) and fill in your public `SUPABASE_URL` and publishable `SUPABASE_ANON_KEY`.
2. Build into the self-contained bundle `dist\skim-sci-windows\skim_sci.exe`:

```powershell
.\scripts\build-windows.ps1
# Optional flags:
.\scripts\build-windows.ps1 -Launch               # Build and launch immediately
.\scripts\build-windows.ps1 -StopRunning -Launch  # Stop running copy, update dist\, and relaunch
.\scripts\build-windows.ps1 -Clean                # Full clean rebuild
```

You can also double-click `scripts\build-windows.cmd` in File Explorer. The script auto-locates Flutter, scaffolds `client/windows/` on the first run without touching `lib/` or `pubspec.yaml`, injects your local Supabase defines, and copies the executable, plugin `.dll` files, and `data/` into `dist\skim-sci-windows\`.

### Downloading the Windows Release Artifact from CI

Every push or pull request to `main` runs `.github/workflows/ci.yml`, which scaffolds `client/windows/` safely, verifies `flutter analyze` and `flutter test`, builds the Windows release binary, and uploads it:

1. Open the **Actions** tab on GitHub and select a passing **CI** run.
2. Scroll to **Artifacts** and download **`skim-sci-windows`**.
3. Extract the archive and launch the executable inside (keep all bundled `.dll` files and `data/` next to it).

### Android Triage App & Post-Scan Notifications

The Android app is optimized for fast thumb triage (horizontal left/right swiping without interfering with vertical card scrolling, tactile haptics, a compact single-row action dock, and cross-area queue jumping). After each completed scan run — whether the `05:00 UTC` scheduled GitHub Actions scan or a manual scan — it sends a native Android notification showing how many new papers are awaiting decision, using a zero-server `WorkManager` periodic check + `flutter_local_notifications` (no Firebase/FCM required).

Build the release APK locally using the same `client/.dart_defines.local.json`:

```powershell
.\scripts\build-android.ps1
# Optional flags:
.\scripts\build-android.ps1 -Install      # Build and install directly via adb
.\scripts\build-android.ps1 -SplitPerAbi  # Smaller per-ABI APKs
.\scripts\build-android.ps1 -Clean        # Full clean rebuild
```

You can also double-click `scripts\build-android.cmd` in File Explorer. The APK is staged at `dist\skim-sci-android\skim-sci-release.apk` for direct sideloading, and `.github/workflows/ci.yml` also uploads the **`skim-sci-android`** artifact on every CI run (no formal GitHub Releases).

## 5. Future Bibsam Institutional Full-Text Hook

`backend/app/fulltext/providers.py` includes a stubbed `BibsamInstitutionalProvider` designed for future Swedish Bibsam consortium TDM/institutional API access without bypassing publisher terms. It remains disabled until both env vars are configured:

```bash
BIBSAM_ENABLED=true
BIBSAM_PROXY_URL=https://your-authorized-endpoint.example.edu
```

Fetched institutional texts map to `works.fulltext_source = 'bibsam_institutional'`.

## 6. Optional Cloud Run Deployment

When you want instant HTTP/webhook triggers (e.g., immediate analysis on swipe-right or PDF upload), deploy `backend/Dockerfile` to Google Cloud Run:

```bash
gcloud run deploy skim-sci-backend \
  --source ./backend \
  --region europe-north1 \
  --platform managed \
  --allow-unauthenticated \
  --set-env-vars "SUPABASE_URL=...,SUPABASE_SERVICE_ROLE_KEY=...,GEMINI_API_KEY=...,BACKEND_API_SECRET=...,OPENALEX_EMAIL=...,UNPAYWALL_EMAIL=..."
```

When `BACKEND_API_SECRET` is set, API routes require either `X-API-Key: <secret>` or `Authorization: Bearer <secret>`. For production, prefer storing secrets in Secret Manager (`--set-secrets`) instead of plaintext `--set-env-vars`.

See [`docs/architecture.md`](docs/architecture.md) for full architecture details.
