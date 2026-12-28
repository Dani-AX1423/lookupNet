import 'db_service.dart';
import 'online_service.dart';

/// Generates conversational, jargon-free explanations in pure Dart.
class Explainer {
  Explainer({
    required this.db,
    required this.online,
  });

  final DbService db;
  final OnlineService online;

  /// Offline-first DEFINE flow with optional online fallback.
  Future<ExplanationResult> define(
    String target, {
    required bool allowOnline,
    bool forceOnline = false,
  }) async {
    final word = target.trim().toLowerCase();
    if (word.isEmpty) {
      return const ExplanationResult(
        text: 'Type any word or quoted phrase and I\'ll explain it plainly.',
      );
    }

    WordEntry? entry;
    if (!forceOnline) {
      entry = await db.lookupWord(word);
    }

    if (entry != null) {
      final syns = entry.source == 'local'
          ? await db.getSynonyms(entry.word, minZipf: 4.3, limit: 4)
          : const <SynonymEntry>[];
      return ExplanationResult(
        entry: entry,
        text: _formatDefine(entry, syns.map((s) => s.synonym).toList()),
      );
    }

    if (allowOnline || forceOnline) {
      final onlineEntry = await online.lookupWord(word);
      if (onlineEntry != null) {
        return ExplanationResult(
          entry: onlineEntry,
          text: _formatDefine(
            onlineEntry,
            onlineEntry.onlineSynonyms.take(4).toList(),
          ),
        );
      }
      return ExplanationResult(
        text: 'Not found offline or online for "$word".',
      );
    }

    return ExplanationResult(
      text: 'Not found offline for "$word". Enable Online mode or tap "Ask Online" to check the web.',
    );
  }

  /// Level 2 (SIMPLIFY): ELI5 framing with only everyday synonyms (zipf >= 5.0).
  Future<String> simplify(WordEntry? current) async {
    if (current == null) {
      return 'Look up a word first, then I can break it down more simply.';
    }

    final buffer = StringBuffer();
    final sourceTag = current.source == 'online' ? ' (online)' : '';
    buffer.write('In simple words, "${current.word}"$sourceTag ');

    if (current.hypernym != null && current.hypernym!.isNotEmpty) {
      buffer.write('is basically a kind of ${current.hypernym}. ');
    } else {
      buffer.write('just means: ');
    }
    buffer.write(_ensurePeriod(_simplifySentence(current.definition)));

    if (current.source == 'local') {
      final easySyns = await db.getSynonyms(current.word, minZipf: 5.0, limit: 3);
      if (easySyns.isNotEmpty) {
        buffer.write(
          '\n\nThink of it like: ${easySyns.map((s) => s.synonym).join(', ')}.',
        );
      }
    } else if (current.onlineSynonyms.isNotEmpty) {
      buffer.write(
        '\n\nClosest words: ${current.onlineSynonyms.take(3).join(', ')}.',
      );
    }

    return buffer.toString();
  }

  /// Returns just the usage example for [current].
  String example(WordEntry? current) {
    if (current == null) {
      return 'Look up a word first so I can give you an example sentence.';
    }
    if (current.example != null && current.example!.trim().isNotEmpty) {
      final tag = current.source == 'online' ? ' (online)' : '';
      return 'Example for "${current.word}"$tag:\n"${_capitalize(current.example!.trim())}"';
    }
    return 'I don\'t have a saved example sentence for "${current.word}".';
  }

  /// Returns plain-English alternatives grouped by simplicity.
  Future<String> synonyms(WordEntry? current) async {
    if (current == null) {
      return 'Look up a word first so I can find similar words.';
    }

    if (current.source == 'online') {
      if (current.onlineSynonyms.isEmpty) {
        return 'No synonyms came back online for "${current.word}".';
      }
      return 'Similar words for "${current.word}" (online):\n'
          '${current.onlineSynonyms.join(', ')}';
    }

    if (current.source == 'slang') {
      return '"${current.word}" is a custom slang entry, so no synonym list is stored yet.';
    }

    final allSyns = await db.getSynonyms(current.word, minZipf: 4.0, limit: 12);
    if (allSyns.isEmpty) {
      return 'I don\'t have common synonyms for "${current.word}" offline.';
    }

    final everyday = allSyns
        .where((s) => s.zipfFreq >= 5.0)
        .map((s) => s.synonym)
        .toList();
    final useful = allSyns
        .where((s) => s.zipfFreq < 5.0 && s.zipfFreq >= 4.0)
        .map((s) => s.synonym)
        .toList();

    final buffer = StringBuffer('Other ways to say "${current.word}":');
    if (everyday.isNotEmpty) {
      buffer.write('\n• Everyday: ${everyday.join(', ')}');
    }
    if (useful.isNotEmpty) {
      buffer.write('\n• Also works: ${useful.join(', ')}');
    }
    return buffer.toString();
  }

  String _formatDefine(WordEntry entry, List<String> synonyms) {
    final buffer = StringBuffer();
    final tag = entry.source == 'online'
        ? ' (online)'
        : entry.source == 'slang'
            ? ' · slang'
            : ' · ${_rarityLabel(entry.zipfFreq)}';

    buffer.writeln('${entry.word} (${entry.pos})$tag');

    if (entry.hypernym != null && entry.hypernym!.isNotEmpty) {
      buffer.writeln('Basically, it\'s a type of ${entry.hypernym}.');
    }

    buffer.write(_ensurePeriod(_capitalize(entry.definition)));

    if (synonyms.isNotEmpty) {
      buffer.write('\n\nSimilar: ${synonyms.join(', ')}');
    }

    if (entry.example != null && entry.example!.trim().isNotEmpty) {
      buffer.write('\nExample: "${_capitalize(entry.example!.trim())}"');
    }

    return buffer.toString();
  }

  String _rarityLabel(double zipf) {
    if (zipf >= 5.0) return 'common';
    if (zipf >= 3.8) return 'everyday';
    if (zipf >= 2.8) return 'formal';
    return 'rare';
  }

  String _simplifySentence(String def) {
    final cleaned = def.trim();
    if (cleaned.isEmpty) return cleaned;
    // Drop trailing parenthetical glosses for cleaner ELI5 readability.
    return cleaned.replaceAll(RegExp(r'\s*\([^)]*\)\s*'), ' ').trim();
  }

  String _capitalize(String text) {
    if (text.isEmpty) return text;
    return text[0].toUpperCase() + text.substring(1);
  }

  String _ensurePeriod(String text) {
    if (text.isEmpty) return text;
    if (text.endsWith('.') || text.endsWith('!') || text.endsWith('?')) {
      return text;
    }
    return '$text.';
  }
}

class ExplanationResult {
  const ExplanationResult({required this.text, this.entry});

  final String text;
  final WordEntry? entry;
}
