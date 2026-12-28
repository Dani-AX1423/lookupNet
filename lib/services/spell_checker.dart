import 'dart:math' as math;

import 'db_service.dart';

/// A single fuzzy spelling match with its normalized similarity score (0.0–1.0).
class SpellMatch {
  const SpellMatch({required this.word, required this.similarity});

  final String word;
  final double similarity;
}

/// Confidence tier for fuzzy spelling suggestions.
enum SpellConfidence { high, medium, none }

/// Result of running fuzzy spell-check against the local dictionary.
class SpellSuggestionResult {
  const SpellSuggestionResult({
    required this.confidence,
    required this.matches,
  });

  final SpellConfidence confidence;
  final List<SpellMatch> matches;
}

/// Lightweight pure-Dart fuzzy spell-checker using Levenshtein edit distance.
class SpellChecker {
  SpellChecker._();

  static const double highThreshold = 0.85;
  static const double mediumThreshold = 0.65;
  static const double highLeadMargin = 0.05;

  /// Computes the Levenshtein edit distance between [a] and [b].
  static int levenshtein(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    final m = a.length;
    final n = b.length;
    var prev = List<int>.generate(n + 1, (j) => j);
    var curr = List<int>.filled(n + 1, 0);

    for (var i = 1; i <= m; i++) {
      curr[0] = i;
      final ca = a.codeUnitAt(i - 1);
      for (var j = 1; j <= n; j++) {
        final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
        final del = prev[j] + 1;
        final ins = curr[j - 1] + 1;
        final sub = prev[j - 1] + cost;
        curr[j] = math.min(del, math.min(ins, sub));
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    return prev[n];
  }

  /// Normalized similarity in `[0.0, 1.0]`.
  static double similarity(String a, String b) {
    final maxLen = math.max(a.length, b.length);
    if (maxLen == 0) return 1.0;
    final dist = levenshtein(a, b);
    return 1.0 - (dist / maxLen);
  }

  /// Scores [candidates] against [input] and returns the top [limit] matches.
  static List<SpellMatch> rankCandidates(
    String input,
    Iterable<String> candidates, {
    int limit = 5,
  }) {
    final key = input.trim().toLowerCase();
    if (key.isEmpty) return const [];

    final matches = <SpellMatch>[];
    final seen = <String>{};
    for (final raw in candidates) {
      final candidate = raw.trim().toLowerCase();
      if (candidate.isEmpty || candidate == key || !seen.add(candidate)) {
        continue;
      }
      final score = similarity(key, candidate);
      if (score > 0) {
        matches.add(SpellMatch(word: candidate, similarity: score));
      }
    }

    matches.sort((a, b) {
      final cmp = b.similarity.compareTo(a.similarity);
      if (cmp != 0) return cmp;
      return a.word.compareTo(b.word);
    });

    if (matches.length <= limit) return matches;
    return matches.sublist(0, limit);
  }

  /// Queries [db] for prefix/length-filtered candidates and classifies confidence.
  static Future<SpellSuggestionResult> suggest(
    String input,
    DbService db,
  ) async {
    final key = input.trim().toLowerCase();
    if (key.length < 2) {
      return const SpellSuggestionResult(
        confidence: SpellConfidence.none,
        matches: [],
      );
    }

    final candidates = await db.getSpellCandidates(key);
    final ranked = rankCandidates(key, candidates, limit: 5);
    if (ranked.isEmpty) {
      return const SpellSuggestionResult(
        confidence: SpellConfidence.none,
        matches: [],
      );
    }

    final top = ranked.first;
    final clearlyAhead = ranked.length == 1 ||
        (top.similarity - ranked[1].similarity) >= highLeadMargin;

    if (top.similarity >= highThreshold && clearlyAhead) {
      return SpellSuggestionResult(
        confidence: SpellConfidence.high,
        matches: [top],
      );
    }

    final mediumMatches = ranked
        .where((m) => m.similarity >= mediumThreshold)
        .take(4)
        .toList(growable: false);

    if (mediumMatches.isNotEmpty) {
      return SpellSuggestionResult(
        confidence: SpellConfidence.medium,
        matches: mediumMatches,
      );
    }

    return const SpellSuggestionResult(
      confidence: SpellConfidence.none,
      matches: [],
    );
  }
}
