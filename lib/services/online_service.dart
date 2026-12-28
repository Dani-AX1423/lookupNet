import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'db_service.dart';

/// A single ranked Urban Dictionary slang entry held in memory only.
class SlangEntry {
  const SlangEntry({
    required this.word,
    required this.definition,
    this.example,
    this.thumbsUp = 0,
    this.thumbsDown = 0,
    this.writtenOn,
    this.score = 0.0,
  });

  final String word;
  final String definition;
  final String? example;
  final int thumbsUp;
  final int thumbsDown;
  final DateTime? writtenOn;
  final double score;

  WordEntry toWordEntry() {
    return WordEntry(
      word: word,
      pos: 'slang',
      definition: definition,
      example: example,
      zipfFreq: 0.0,
      source: 'slang_online',
    );
  }
}

/// Stateless online fallback using the free `api.dictionaryapi.dev` API.
///
/// Uses a strict 3-second timeout and never writes responses to disk.
class OnlineService {
  OnlineService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const Duration timeout = Duration(seconds: 3);

  Future<WordEntry?> lookupWord(String word) async {
    final key = word.trim().toLowerCase();
    if (key.isEmpty) return null;

    final uri = Uri.https(
      'api.dictionaryapi.dev',
      '/api/v2/entries/en/$key',
    );

    try {
      final response = await _client.get(uri).timeout(timeout);
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! List || decoded.isEmpty) return null;

      final firstEntry = decoded.first;
      if (firstEntry is! Map<String, dynamic>) return null;

      final meanings = firstEntry['meanings'];
      if (meanings is! List || meanings.isEmpty) return null;

      String pos = 'word';
      String? primaryDef;
      String? secondaryDef;
      String? example;
      final synonyms = <String>{};

      for (final rawMeaning in meanings) {
        if (rawMeaning is! Map<String, dynamic>) continue;
        final partOfSpeech = rawMeaning['partOfSpeech'] as String?;
        final defs = rawMeaning['definitions'];
        final meaningSyns = rawMeaning['synonyms'];

        if (meaningSyns is List) {
          for (final s in meaningSyns) {
            if (s is String && s.trim().isNotEmpty) {
              synonyms.add(s.trim().toLowerCase());
            }
          }
        }

        if (defs is List) {
          for (final rawDef in defs) {
            if (rawDef is! Map<String, dynamic>) continue;
            final text = rawDef['definition'] as String?;
            if (primaryDef == null && text != null && text.trim().isNotEmpty) {
              primaryDef = text.trim();
              if (partOfSpeech != null && partOfSpeech.trim().isNotEmpty) {
                pos = partOfSpeech.trim().toLowerCase();
              }
            } else if (secondaryDef == null &&
                text != null &&
                text.trim().isNotEmpty) {
              secondaryDef = text.trim();
            }

            if (example == null) {
              final ex = rawDef['example'] as String?;
              if (ex != null && ex.trim().isNotEmpty) {
                example = ex.trim();
              }
            }

            final defSyns = rawDef['synonyms'];
            if (defSyns is List) {
              for (final s in defSyns) {
                if (s is String && s.trim().isNotEmpty) {
                  synonyms.add(s.trim().toLowerCase());
                }
              }
            }
          }
        }
      }

      if (primaryDef == null) return null;

      synonyms.remove(key);

      return WordEntry(
        word: (firstEntry['word'] as String? ?? key).toLowerCase(),
        pos: pos,
        definition: primaryDef,
        secondaryDef: secondaryDef,
        example: example,
        zipfFreq: 0.0,
        source: 'online',
        onlineSynonyms: synonyms.take(8).toList(growable: false),
      );
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Fetches up to top 5 ranked Urban Dictionary definitions for [term].
  ///
  /// Strictly stateless (in-memory only) with a 3-second timeout.
  Future<List<SlangEntry>> fetchSlang(String term) async {
    final key = term.trim().toLowerCase();
    if (key.isEmpty) return const [];

    final uri = Uri.parse(
      'https://api.urbandictionary.com/v0/define?term=${Uri.encodeComponent(key)}',
    );

    try {
      final response = await _client.get(uri).timeout(timeout);
      if (response.statusCode != 200) return const [];

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return const [];

      final list = decoded['list'];
      if (list is! List || list.isEmpty) return const [];

      return rankSlangList(list, fallbackWord: key, limit: 5);
    } on TimeoutException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Computes a popularity + recency score so newer popular slang beats stale entries.
  static double scoreSlangEntry({
    required int thumbsUp,
    required int thumbsDown,
    DateTime? writtenOn,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final net = thumbsUp - (thumbsDown * 0.5);

    double recencyWeight = 0.5;
    if (writtenOn != null) {
      final ageYears = ref.difference(writtenOn).inDays / 365.25;
      if (ageYears <= 1.0) {
        recencyWeight = 3.0;
      } else if (ageYears <= 4.0) {
        recencyWeight = 2.2;
      } else if (ageYears <= 7.0) {
        recencyWeight = 1.2;
      } else if (ageYears <= 10.0) {
        recencyWeight = 0.6;
      } else {
        recencyWeight = 0.25;
      }
    }

    return net * recencyWeight;
  }

  /// Returns true if an Urban Dictionary example looks like spam or URLs.
  static bool isSpamExample(String? raw) {
    if (raw == null) return false;
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (lower.startsWith('www.') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://')) {
      return true;
    }
    if (lower.contains('http://') || lower.contains('https://')) {
      return true;
    }
    final domainMatches = RegExp(r'\.(com|net|org|io|gg|tv)\b').allMatches(lower);
    if (domainMatches.length >= 2) {
      return true;
    }
    return false;
  }

  /// Parses, filters, scores, and returns the top [limit] slang entries.
  static List<SlangEntry> rankSlangList(
    List<dynamic> rawList, {
    required String fallbackWord,
    DateTime? now,
    int limit = 5,
  }) {
    final parsed = <SlangEntry>[];
    final refNow = now ?? DateTime.now();

    for (final item in rawList) {
      if (item is! Map<String, dynamic>) continue;
      final rawDef = item['definition'] as String?;
      if (rawDef == null || rawDef.trim().isEmpty) continue;

      final cleanedDef = cleanUrbanText(rawDef);
      if (cleanedDef.isEmpty) continue;

      final rawExample = item['example'] as String?;
      String? cleanedExample;
      if (rawExample != null && rawExample.trim().isNotEmpty) {
        final candidate = cleanUrbanText(rawExample);
        if (candidate.isNotEmpty && !isSpamExample(candidate)) {
          cleanedExample = candidate;
        }
      }

      final thumbsUp = (item['thumbs_up'] as num?)?.toInt() ?? 0;
      final thumbsDown = (item['thumbs_down'] as num?)?.toInt() ?? 0;
      final writtenOnRaw = item['written_on'] as String?;
      final writtenOn =
          writtenOnRaw != null ? DateTime.tryParse(writtenOnRaw) : null;

      final score = scoreSlangEntry(
        thumbsUp: thumbsUp,
        thumbsDown: thumbsDown,
        writtenOn: writtenOn,
        now: refNow,
      );

      parsed.add(
        SlangEntry(
          word: (item['word'] as String? ?? fallbackWord).toLowerCase(),
          definition: cleanedDef,
          example: cleanedExample,
          thumbsUp: thumbsUp,
          thumbsDown: thumbsDown,
          writtenOn: writtenOn,
          score: score,
        ),
      );
    }

    if (parsed.isEmpty) return const [];

    // Filter out heavily downvoted entries unless nothing else exists.
    final healthy = parsed.where((e) => e.thumbsDown <= e.thumbsUp).toList();
    final pool = healthy.isNotEmpty ? healthy : parsed;

    pool.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final aDate = a.writtenOn ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = b.writtenOn ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });

    if (pool.length <= limit) return pool;
    return pool.sublist(0, limit);
  }

  static String cleanUrbanText(String text) {
    return text
        .replaceAll('[', '')
        .replaceAll(']', '')
        .replaceAll('\r\n', ' ')
        .replaceAll('\n', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  void dispose() {
    _client.close();
  }
}
