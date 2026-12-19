# skim.sci Client (Flutter)

The cross-platform Flutter client (Android, iOS, Windows desktop binary, and Web) will be scaffolded here in Phase 2 once the Flutter SDK is installed.

## Scaffold Command

Run from inside `client/`:

```bash
flutter create --org sci.skim --project-name skim_sci --platforms=android,ios,windows,web .
```

## Planned Key Capabilities

- Area Management (create/edit natural-language scientific areas and seed papers)
- Offline-first daily swipe deck (touch gestures on mobile, keyboard triage on Windows/Web)
- Deep analysis reading view & living scientific questions log
- Manual PDF upload for paywalled papers (upgrading `abstract_only` → `full_text`)
