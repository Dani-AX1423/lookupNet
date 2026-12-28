# lookupNet

A minimal, zero-footprint offline-first dictionary app built with Flutter for **Android** and **Linux desktop**.

No API keys, no persistent search history, no browser tabs. When you close the app, all session state and messages vanish completely.

## Features

- **Offline-first dictionary:** Bundled SQLite database (`assets/dictionary.db`) built from WordNet + `wordfreq` (147,306 words, 58,201 frequency-filtered synonyms, and seeded `custom_slang` entries).
- **Pure-Dart 2-layer MLP intent router:** Classifies natural queries locally (`vocab=164 → 16 ReLU → 6 Softmax`, `assets/intent_mlp.json`) into `DEFINE`, `SIMPLIFY`, `EXAMPLE`, `SYNONYMS`, `DETAIL`, and strictly guarded `CLEAR`.
- **Conversational phrasing:** Varied templates for `DEFINE`, `SIMPLIFY`, `EXAMPLE`, spell-check prompts, and not-found replies.
- **Technicality slider (in-memory):** Tune explanations between **Simple** (`< 0.34`), **Balanced** (`0.34–0.66`), and **Technical** (`> 0.66`, with exact POS, both definitions, hypernym category, `zipf_freq`, and rarer synonyms).
- **Fuzzy spell-check ("Did you mean?"):** Pure-Dart Levenshtein matcher with confidence tiers and clickable suggestion chips.
- **Fast online fallback (3s timeout):** Optional stateless lookup via `api.dictionaryapi.dev`.
- **Internet slang via Urban Dictionary:** Auto-detects triggers like `slang`, `internet slang`, `urban`, or `meme`, ranks top 5 entries by popularity + recency, filters spam/URL-heavy examples, and lets you tap **Next Meaning** to cycle through alternates in RAM.
- **Lightweight UI polish:** Word-by-word reveal wave with tap-to-finish, slide/fade bubble entrances, 3-dot pulse loader, delayed quick-reply chip reveal, light haptics, and long-press to copy.

## Project Layout

```text
prep/
  build_assets.py       # One-time Python script generating offline assets
  requirements.txt      # nltk, wordfreq, numpy
  nltk_data/            # Local WordNet corpus (kept inside project)
assets/
  dictionary.db         # Read-only SQLite dictionary (copied on first launch)
  intent_mlp.json       # Exported 2-layer MLP weights & vocabulary
lib/
  main.dart             # Single-screen dark chat UI (in-memory state only)
  services/
    db_service.dart     # SQLite lookup, synonyms, and spell-check candidates
    explainer.dart      # Varied templates, technicality tiers, DETAIL & SIMPLIFY
    intent_router.dart  # Pure-Dart MLP forward pass + CLEAR guard
    online_service.dart # dictionaryapi.dev + ranked Urban Dictionary fetch
    phrase_extractor.dart # Quote isolation, noise & slang-trigger stripping
    spell_checker.dart  # Levenshtein distance & confidence tiers
  widgets/
    streaming_text.dart # Word-by-word reveal wave + 3-dot pulse loader
test/
  widget_test.dart      # Unit tests for router, extractor, spell-check, slang ranking
```

## Getting Started

### Prerequisites
- Flutter SDK (`^3.11.1`)
- **Linux desktop (Arch):** `sudo pacman -S --needed clang cmake ninja` (plus `gtk3` and `sqlite`)
- **Asset rebuild (optional):** Python 3 with `prep/requirements.txt` (pre-built assets are already in `assets/`)

### Run
```bash
flutter pub get
flutter run -d linux      # Native Linux desktop window
flutter run               # Connected Android device/emulator
```

### Verify
```bash
flutter analyze
flutter test
```

### Build Releases
```bash
# Android APK -> build/app/outputs/flutter-apk/app-release.apk
flutter build apk --release

# Linux binary -> build/linux/x64/release/bundle/lookupnet
flutter build linux --release
```

### Regenerate Offline Assets (Optional)
```bash
# Rebuild both dictionary.db and intent_mlp.json
prep/.venv/bin/python prep/build_assets.py

# Retrain only intent_mlp.json
prep/.venv/bin/python prep/build_assets.py --mlp-only
```

## Privacy
- Uses Android `INTERNET` permission only when online fallback or slang lookup is triggered.
- No analytics, no `SharedPreferences`, no history table, no disk caching of queries or API responses.
