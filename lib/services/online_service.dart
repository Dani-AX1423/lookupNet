import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'db_service.dart';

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

  void dispose() {
    _client.close();
  }
}
