#!/usr/bin/env python3
"""One-time build script that generates offline assets for lookupNet.

Outputs:
  - assets/dictionary.db   (SQLite: words, synonyms, custom_slang)
  - assets/intent_mlp.json (Pure-NumPy 2-layer MLP intent classifier)

Usage:
  pip install -r prep/requirements.txt
  python3 prep/build_assets.py
"""

from __future__ import annotations

import json
import os
import re
import sqlite3
from collections import defaultdict
from pathlib import Path

import nltk
import numpy as np
from nltk.corpus import wordnet as wn
from wordfreq import zipf_frequency

ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = ROOT / "assets"
NLTK_DATA_DIR = ROOT / "prep" / "nltk_data"
DB_PATH = ASSETS_DIR / "dictionary.db"
MLP_PATH = ASSETS_DIR / "intent_mlp.json"

POS_MAP = {
    "n": "noun",
    "v": "verb",
    "a": "adj",
    "s": "adj",
    "r": "adv",
}

LABELS = ["DEFINE", "SIMPLIFY", "EXAMPLE", "SYNONYMS", "DETAIL", "CLEAR"]

CUSTOM_SLANG_SEED = [
    (
        "tsundere",
        "A character who acts cold, prickly, or aloof on the outside but is secretly warm or caring.",
        "She acted annoyed when he thanked her, classic tsundere behavior.",
    ),
    (
        "isekai",
        "An anime or fiction genre where the main character is transported to another world.",
        "That new fantasy show is another isekai about a gamer waking up in a kingdom.",
    ),
    (
        "copium",
        "Internet slang for making excuses or clinging to hope to cope with a loss or disappointment.",
        "Saying the team will definitely win next season sounds like pure copium.",
    ),
    (
        "mid",
        "Average, mediocre, or disappointing despite hype.",
        "The sequel had great visuals, honestly the story was pretty mid.",
    ),
    (
        "nerf",
        "To weaken a character, weapon, or feature in a game update to balance play.",
        "The latest patch hit my favorite sword with a huge nerf.",
    ),
]


def ensure_wordnet() -> None:
    """Download WordNet corpus into prep/nltk_data if not already present."""
    NLTK_DATA_DIR.mkdir(parents=True, exist_ok=True)
    nltk_dir = str(NLTK_DATA_DIR)
    if nltk_dir not in nltk.data.path:
        nltk.data.path.insert(0, nltk_dir)
    try:
        wn.ensure_loaded()
    except LookupError:
        print(f"Downloading NLTK wordnet to {NLTK_DATA_DIR}...")
        nltk.download("wordnet", download_dir=nltk_dir, quiet=True)
        nltk.download("omw-1.4", download_dir=nltk_dir, quiet=True)
        wn.ensure_loaded()


def clean_lemma(name: str) -> str:
    return name.replace("_", " ").strip().lower()


def find_everyday_hypernym(synset, max_depth: int = 4, min_zipf: float = 5.0) -> str | None:
    """BFS up WordNet hypernyms up to `max_depth` levels and pick an everyday parent."""
    current_level = synset.hypernyms()
    seen = {synset.name()}
    for _ in range(max_depth):
        next_level = []
        candidates: list[tuple[float, str]] = []
        for h in current_level:
            if h.name() in seen:
                continue
            seen.add(h.name())
            for lemma in h.lemmas():
                word = clean_lemma(lemma.name())
                if not word or len(word) < 3:
                    continue
                freq = float(zipf_frequency(word, "en"))
                if freq >= min_zipf:
                    candidates.append((freq, word))
            next_level.extend(h.hypernyms())
        if candidates:
            # Pick the most common everyday parent at the shallowest qualifying level.
            candidates.sort(key=lambda item: item[0], reverse=True)
            return candidates[0][1]
        current_level = next_level
        if not current_level:
            break
    return None


def build_dictionary_db(db_path: Path) -> None:
    """Build assets/dictionary.db from WordNet + wordfreq."""
    ensure_wordnet()

    if db_path.exists():
        db_path.unlink()

    print("Collecting WordNet synsets...")
    lemma_synsets: dict[str, list] = defaultdict(list)
    for synset in wn.all_synsets():
        pos = POS_MAP.get(synset.pos())
        if not pos:
            continue
        for lemma in synset.lemmas():
            word = clean_lemma(lemma.name())
            if not word:
                continue
            lemma_synsets[word].append(synset)

    words_rows: list[tuple] = []
    synonym_rows: list[tuple] = []

    freq_cache: dict[str, float] = {}

    def get_zipf(w: str) -> float:
        val = freq_cache.get(w)
        if val is None:
            val = float(zipf_frequency(w, "en"))
            freq_cache[w] = val
        return val

    print(f"Processing {len(lemma_synsets):,} unique words/phrases...")
    for word, synsets in lemma_synsets.items():
        primary = synsets[0]
        pos = POS_MAP.get(primary.pos(), "noun")
        definition = primary.definition()
        secondary_def = synsets[1].definition() if len(synsets) > 1 else None

        example = None
        for s in synsets[:3]:
            examples = s.examples()
            if examples:
                example = examples[0]
                break

        hypernym = find_everyday_hypernym(primary, max_depth=4, min_zipf=5.0)
        zfreq = get_zipf(word)

        words_rows.append(
            (word, pos, definition, secondary_def, example, hypernym, zfreq)
        )

        # Collect synonyms from up to the top 3 synsets, filtering rare jargon (< 4.0).
        seen_syns: set[str] = {word}
        for s in synsets[:3]:
            for lemma in s.lemmas():
                syn = clean_lemma(lemma.name())
                if not syn or syn in seen_syns:
                    continue
                seen_syns.add(syn)
                syn_zipf = get_zipf(syn)
                if syn_zipf >= 4.0:
                    synonym_rows.append((word, syn, syn_zipf))

    print(f"Writing SQLite DB to {db_path}...")
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path))
    try:
        cur = conn.cursor()
        cur.execute("PRAGMA journal_mode = OFF;")
        cur.execute("PRAGMA synchronous = OFF;")

        cur.execute(
            """
            CREATE TABLE words (
                word TEXT PRIMARY KEY,
                pos TEXT NOT NULL,
                definition TEXT NOT NULL,
                secondary_def TEXT,
                example TEXT,
                hypernym TEXT,
                zipf_freq REAL NOT NULL
            )
            """
        )
        cur.execute(
            """
            CREATE TABLE synonyms (
                word TEXT NOT NULL,
                synonym TEXT NOT NULL,
                zipf_freq REAL NOT NULL
            )
            """
        )
        cur.execute(
            """
            CREATE TABLE custom_slang (
                word TEXT PRIMARY KEY,
                definition TEXT NOT NULL,
                example TEXT
            )
            """
        )

        cur.executemany(
            """
            INSERT OR REPLACE INTO words
              (word, pos, definition, secondary_def, example, hypernym, zipf_freq)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            words_rows,
        )
        cur.executemany(
            "INSERT INTO synonyms (word, synonym, zipf_freq) VALUES (?, ?, ?)",
            synonym_rows,
        )
        cur.executemany(
            "INSERT OR REPLACE INTO custom_slang (word, definition, example) VALUES (?, ?, ?)",
            CUSTOM_SLANG_SEED,
        )

        cur.execute("CREATE INDEX idx_words_word ON words(word)")
        cur.execute("CREATE INDEX idx_synonyms_word ON synonyms(word)")
        conn.commit()
    finally:
        conn.close()

    size_mb = db_path.stat().st_size / (1024 * 1024)
    print(
        f"Done: {len(words_rows):,} words, {len(synonym_rows):,} synonyms, "
        f"{len(CUSTOM_SLANG_SEED)} slang entries ({size_mb:.2f} MB)."
    )


def build_training_data() -> list[tuple[str, str]]:
    """Synthetic conversational training dataset (~140 short phrases across 5 intents)."""
    samples: list[tuple[str, str]] = [
        # DEFINE
        ("ephemeral", "DEFINE"),
        ("ubiquitous", "DEFINE"),
        ("pragmatic", "DEFINE"),
        ("what does mythical mean", "DEFINE"),
        ("what does ephemeral mean", "DEFINE"),
        ("meaning of this is a mythical one", "DEFINE"),
        ("meaning of serendipity", "DEFINE"),
        ("define alacrity", "DEFINE"),
        ("define resilience", "DEFINE"),
        ("define nuance", "DEFINE"),
        ("explain melancholy", "DEFINE"),
        ("what is the meaning of lucid", "DEFINE"),
        ("what is a paradox", "DEFINE"),
        ("tell me what candid means", "DEFINE"),
        ("definition of austere", "DEFINE"),
        ("look up esoteric", "DEFINE"),
        ("lookup vibrant", "DEFINE"),
        ("what does kick the bucket mean", "DEFINE"),
        ("define break a leg", "DEFINE"),
        ("meaning of tsundere", "DEFINE"),
        ("what does mid mean", "DEFINE"),
        ("who is a stoic", "DEFINE"),
        ("whats the meaning of ironic", "DEFINE"),
        ("meaning for solace", "DEFINE"),
        ("explain what empathy means", "DEFINE"),
        ("tell me the definition of tacit", "DEFINE"),
        ("what does that word ephemeral mean", "DEFINE"),
        ("define the word hubris", "DEFINE"),
        ("meaning of the phrase piece of cake", "DEFINE"),
        ("what means cogent", "DEFINE"),
        # SIMPLIFY
        ("sorry i dont understand", "SIMPLIFY"),
        ("i do not understand", "SIMPLIFY"),
        ("dont get it", "SIMPLIFY"),
        ("i dont get it", "SIMPLIFY"),
        ("too complex", "SIMPLIFY"),
        ("too complicated", "SIMPLIFY"),
        ("say that simpler", "SIMPLIFY"),
        ("make it simpler", "SIMPLIFY"),
        ("simplify", "SIMPLIFY"),
        ("simpler please", "SIMPLIFY"),
        ("explain like im 5", "SIMPLIFY"),
        ("eli5", "SIMPLIFY"),
        ("what does that mean in simple words", "SIMPLIFY"),
        ("in simple words", "SIMPLIFY"),
        ("in plain english", "SIMPLIFY"),
        ("plain english please", "SIMPLIFY"),
        ("dumb it down", "SIMPLIFY"),
        ("break it down", "SIMPLIFY"),
        ("simpler version", "SIMPLIFY"),
        ("can you simplify that", "SIMPLIFY"),
        ("too hard to understand", "SIMPLIFY"),
        ("easier explanation", "SIMPLIFY"),
        ("explain simpler", "SIMPLIFY"),
        ("huh i am confused", "SIMPLIFY"),
        ("im confused", "SIMPLIFY"),
        ("still confused", "SIMPLIFY"),
        ("make that easier", "SIMPLIFY"),
        ("say it in easy words", "SIMPLIFY"),
        ("simple explanation", "SIMPLIFY"),
        ("easier words please", "SIMPLIFY"),
        # EXAMPLE
        ("use it in a sentence", "EXAMPLE"),
        ("give me an example", "EXAMPLE"),
        ("how do i use it", "EXAMPLE"),
        ("example", "EXAMPLE"),
        ("example please", "EXAMPLE"),
        ("show an example", "EXAMPLE"),
        ("show me an example", "EXAMPLE"),
        ("put it in a sentence", "EXAMPLE"),
        ("sample sentence", "EXAMPLE"),
        ("sentence example", "EXAMPLE"),
        ("give a sentence", "EXAMPLE"),
        ("can you give an example", "EXAMPLE"),
        ("how to use this word", "EXAMPLE"),
        ("how is it used", "EXAMPLE"),
        ("usage example", "EXAMPLE"),
        ("use in sentence", "EXAMPLE"),
        ("make a sentence with it", "EXAMPLE"),
        ("write a sentence", "EXAMPLE"),
        ("any examples", "EXAMPLE"),
        ("example sentence please", "EXAMPLE"),
        ("demonstrate usage", "EXAMPLE"),
        ("how would i say it", "EXAMPLE"),
        ("use it in context", "EXAMPLE"),
        ("show usage", "EXAMPLE"),
        ("another sentence", "EXAMPLE"),
        ("give me a usage", "EXAMPLE"),
        # SYNONYMS
        ("other words for this", "SYNONYMS"),
        ("similar words", "SYNONYMS"),
        ("synonyms", "SYNONYMS"),
        ("synonym", "SYNONYMS"),
        ("synonyms please", "SYNONYMS"),
        ("what are its synonyms", "SYNONYMS"),
        ("give me synonyms", "SYNONYMS"),
        ("another word for it", "SYNONYMS"),
        ("other ways to say this", "SYNONYMS"),
        ("same meaning words", "SYNONYMS"),
        ("words like this", "SYNONYMS"),
        ("alternatives", "SYNONYMS"),
        ("alternative words", "SYNONYMS"),
        ("equivalent words", "SYNONYMS"),
        ("related words", "SYNONYMS"),
        ("show synonyms", "SYNONYMS"),
        ("any synonyms", "SYNONYMS"),
        ("word alternatives", "SYNONYMS"),
        ("simpler synonyms", "SYNONYMS"),
        ("replace this word", "SYNONYMS"),
        ("words that mean the same", "SYNONYMS"),
        ("similar meaning", "SYNONYMS"),
        ("whats another word", "SYNONYMS"),
        ("other words", "SYNONYMS"),
        ("closest words", "SYNONYMS"),
        # DETAIL
        ("detail", "DETAIL"),
        ("details", "DETAIL"),
        ("detailed", "DETAIL"),
        ("explain detaily", "DETAIL"),
        ("explain in detail", "DETAIL"),
        ("tell me more", "DETAIL"),
        ("give a detailed explanation", "DETAIL"),
        ("detailed explanation", "DETAIL"),
        ("more info", "DETAIL"),
        ("more information", "DETAIL"),
        ("break it down further", "DETAIL"),
        ("explain further", "DETAIL"),
        ("go deeper", "DETAIL"),
        ("deep dive", "DETAIL"),
        ("full meaning", "DETAIL"),
        ("full explanation", "DETAIL"),
        ("elaborate", "DETAIL"),
        ("elaborate please", "DETAIL"),
        ("explain more", "DETAIL"),
        ("give me more details", "DETAIL"),
        ("in more detail", "DETAIL"),
        ("tell me everything about it", "DETAIL"),
        ("longer explanation", "DETAIL"),
        ("expand on that", "DETAIL"),
        ("give full details", "DETAIL"),
        # CLEAR
        ("clear", "CLEAR"),
        ("reset", "CLEAR"),
        ("forget", "CLEAR"),
        ("clear chat", "CLEAR"),
        ("clear all", "CLEAR"),
        ("clear history", "CLEAR"),
        ("clear screen", "CLEAR"),
        ("wipe", "CLEAR"),
        ("wipe chat", "CLEAR"),
        ("start over", "CLEAR"),
        ("new session", "CLEAR"),
        ("reset chat", "CLEAR"),
        ("forget everything", "CLEAR"),
        ("erase", "CLEAR"),
        ("erase chat", "CLEAR"),
        ("clean up", "CLEAR"),
        ("cls", "CLEAR"),
        ("fresh start", "CLEAR"),
        ("reset everything", "CLEAR"),
        ("forget this", "CLEAR"),
        ("delete messages", "CLEAR"),
        ("wipe everything", "CLEAR"),
        ("clear messages", "CLEAR"),
        ("start fresh", "CLEAR"),
    ]
    return samples


def tokenize(text: str) -> list[str]:
    cleaned = re.sub(r"[^a-z0-9\s]", " ", text.lower())
    return [tok for tok in cleaned.split() if tok]


def relu(x: np.ndarray) -> np.ndarray:
    return np.maximum(0.0, x)


def softmax(x: np.ndarray) -> np.ndarray:
    shifted = x - np.max(x, axis=-1, keepdims=True)
    exp = np.exp(shifted)
    return exp / np.sum(exp, axis=-1, keepdims=True)


def train_and_export_mlp(mlp_path: Path) -> None:
    """Train a tiny 2-layer MLP (BoW -> 16 ReLU -> 5 Softmax) in pure NumPy."""
    samples = build_training_data()
    label_to_idx = {label: i for i, label in enumerate(LABELS)}

    # Build vocabulary from tokens appearing in the training set.
    vocab_set = set()
    tokenized = []
    for text, label in samples:
        toks = tokenize(text)
        vocab_set.update(toks)
        tokenized.append((toks, label_to_idx[label]))

    vocab = sorted(vocab_set)
    token_to_idx = {tok: i for i, tok in enumerate(vocab)}

    V = len(vocab)
    H = 16
    C = len(LABELS)
    N = len(tokenized)

    X = np.zeros((N, V), dtype=np.float64)
    y = np.zeros(N, dtype=np.int64)
    for row, (toks, cls) in enumerate(tokenized):
        for tok in toks:
            X[row, token_to_idx[tok]] = 1.0
        y[row] = cls

    rng = np.random.default_rng(42)
    W1 = rng.normal(0.0, np.sqrt(2.0 / V), size=(V, H))
    b1 = np.zeros(H, dtype=np.float64)
    W2 = rng.normal(0.0, np.sqrt(2.0 / H), size=(H, C))
    b2 = np.zeros(C, dtype=np.float64)

    lr = 0.4
    l2 = 1e-3
    epochs = 600

    one_hot = np.eye(C, dtype=np.float64)[y]

    for epoch in range(epochs):
        # Forward pass
        z1 = X @ W1 + b1
        a1 = relu(z1)
        z2 = a1 @ W2 + b2
        probs = softmax(z2)

        # Backpropagation
        dz2 = (probs - one_hot) / N
        dW2 = a1.T @ dz2 + l2 * W2
        db2 = np.sum(dz2, axis=0)

        da1 = dz2 @ W2.T
        dz1 = da1 * (z1 > 0)
        dW1 = X.T @ dz1 + l2 * W1
        db1 = np.sum(dz1, axis=0)

        W1 -= lr * dW1
        b1 -= lr * db1
        W2 -= lr * dW2
        b2 -= lr * db2

        if (epoch + 1) % 200 == 0 or epoch == epochs - 1:
            loss = -np.mean(np.log(np.clip(probs[np.arange(N), y], 1e-9, 1.0)))
            preds = np.argmax(probs, axis=1)
            acc = float(np.mean(preds == y))
            print(f"MLP epoch {epoch + 1:3d}/{epochs} | loss={loss:.4f} | acc={acc * 100:.1f}%")

    # Round weights slightly to keep the JSON asset tiny and readable.
    payload = {
        "labels": LABELS,
        "vocab": vocab,
        "W1": np.round(W1, 5).tolist(),
        "b1": np.round(b1, 5).tolist(),
        "W2": np.round(W2, 5).tolist(),
        "b2": np.round(b2, 5).tolist(),
    }

    mlp_path.parent.mkdir(parents=True, exist_ok=True)
    with mlp_path.open("w", encoding="utf-8") as f:
        json.dump(payload, f, separators=(",", ":"))

    size_kb = mlp_path.stat().st_size / 1024
    print(f"Wrote {mlp_path} (vocab={V}, hidden={H}, classes={C}, {size_kb:.1f} KB).")


def main() -> None:
    import sys

    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    if "--mlp-only" not in sys.argv:
        build_dictionary_db(DB_PATH)
    train_and_export_mlp(MLP_PATH)


if __name__ == "__main__":
    main()
