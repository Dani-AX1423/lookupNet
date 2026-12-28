import 'dart:math';

import 'db_service.dart';
import 'online_service.dart';
import 'spell_checker.dart';

/// Generates conversational, jargon-free explanations in pure Dart.
class Explainer {
  Explainer({
    required this.db,
    required this.online,
    Random? random,
  }) : _rng = random ?? Random();

  final DbService db;
  final OnlineService online;
  final Random _rng;

  String _pick(List<String> options) => options[_rng.nextInt(options.length)];

  String _notFoundAnywhere(String word) => _pick([
        'Yeah... no clue what "$word" is. Keyboard slip?',
        'Searched all 147k words offline and even peeked online—nothing for "$word".',
        '"$word" doesn\'t ring a bell. Typo, or did you just invent a word?',
        'Nothing turned up for "$word" anywhere.',
        'Drew a total blank on "$word". Sure it\'s spelled right?',
        'Checked offline and online, and "$word" is a mystery to me.',
      ]);

  String _notFoundOfflineOnly(String word) => _pick([
        'Couldn\'t spot "$word" offline. Turn on Online mode or tap "Ask Online" to check the web.',
        '"$word" isn\'t in my offline dictionary. Try "Ask Online" if you have a connection.',
        'No luck finding "$word" offline—want me to peek online?',
      ]);

  String _highConfidenceSpell(String match) => _pick([
        'Hmm, doesn\'t exist. Did you mean "$match"?',
        'No match for that one—perhaps "$match"?',
        'Couldn\'t find that spelling. Maybe "$match"?',
        'Not quite a word I know. Did you mean "$match"?',
      ]);

  String _mediumConfidenceSpell() => _pick([
        'Not finding that exact spelling—maybe one of these?',
        'Doesn\'t exist as typed, though a few close matches popped up:',
        'Hmm, no exact hit. Did you mean one of these?',
        'Close, but no cigar—possible matches:',
      ]);

  String _defineHypernymLead(String hypernym, {required bool isSimple}) {
    if (isSimple) {
      return _pick([
        'Think of it as a kind of $hypernym.',
        'Kind of like a $hypernym.',
        'Put simply, it\'s a type of $hypernym.',
      ]);
    }
    return _pick([
      'Basically, it\'s a type of $hypernym.',
      'Think of it as a kind of $hypernym.',
      'Put simply, it\'s a $hypernym.',
    ]);
  }

  /// Offline-first DEFINE flow with optional Urban Dictionary slang & online fallback.
  Future<ExplanationResult> define(
    String target, {
    required bool allowOnline,
    bool forceOnline = false,
    bool isSlang = false,
    double technicality = 0.3,
  }) async {
    final word = target.trim().toLowerCase();
    if (word.isEmpty) {
      return const ExplanationResult(
        text: 'Type any word or quoted phrase and I\'ll explain it plainly.',
      );
    }

    // When slang is explicitly requested and online mode is enabled, query Urban Dictionary first.
    if (isSlang && (allowOnline || forceOnline)) {
      final slangEntries = await online.fetchSlang(word);
      if (slangEntries.isNotEmpty) {
        final topEntry = slangEntries.first.toWordEntry();
        return ExplanationResult(
          entry: topEntry,
          text: formatSlangEntry(
            topEntry,
            index: 0,
            total: slangEntries.length,
            technicality: technicality,
          ),
          slangEntries: slangEntries,
        );
      }
      // Fall through cleanly to local custom_slang / WordNet if fetchSlang fails.
    }

    WordEntry? entry;
    if (!forceOnline) {
      entry = await db.lookupWord(word);
    }

    if (entry != null) {
      final minZipf = _synonymMinZipf(technicality);
      final syns = entry.source == 'local'
          ? await db.getSynonyms(entry.word, minZipf: minZipf, limit: 4)
          : const <SynonymEntry>[];
      return ExplanationResult(
        entry: entry,
        text: _formatDefine(
          entry,
          syns.map((s) => s.synonym).toList(),
          technicality: technicality,
        ),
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
            technicality: technicality,
          ),
        );
      }

      final spellResult = await SpellChecker.suggest(word, db);
      if (spellResult.confidence == SpellConfidence.high) {
        final match = spellResult.matches.first.word;
        return ExplanationResult(
          text: _highConfidenceSpell(match),
          suggestions: [match],
        );
      }
      if (spellResult.confidence == SpellConfidence.medium) {
        final words = spellResult.matches.map((m) => m.word).toList();
        return ExplanationResult(
          text: _mediumConfidenceSpell(),
          suggestions: words,
        );
      }

      return ExplanationResult(text: _notFoundAnywhere(word));
    }

    // Offline-only miss — still offer fuzzy spelling suggestions if available.
    final spellResult = await SpellChecker.suggest(word, db);
    if (spellResult.confidence == SpellConfidence.high) {
      final match = spellResult.matches.first.word;
      return ExplanationResult(
        text: _highConfidenceSpell(match),
        suggestions: [match],
      );
    }
    if (spellResult.confidence == SpellConfidence.medium) {
      final words = spellResult.matches.map((m) => m.word).toList();
      return ExplanationResult(
        text: _mediumConfidenceSpell(),
        suggestions: words,
      );
    }

    return ExplanationResult(text: _notFoundOfflineOnly(word));
  }

  /// Longer, structured breakdown combining primary/secondary defs, hypernym,
  /// usage example, and more synonyms.
  Future<String> explainDetail(
    WordEntry? current, {
    double technicality = 0.3,
  }) async {
    if (current == null) {
      return 'Look up a word first so I can explain it in detail.';
    }

    final isSimple = technicality < 0.34;
    final isTechnical = technicality > 0.66;
    final minZipf = isSimple ? 4.8 : (isTechnical ? 4.0 : 4.2);

    final buffer = StringBuffer();
    buffer.writeln(_headerLine(current, isTechnical: isTechnical));

    if (current.hypernym != null && current.hypernym!.isNotEmpty) {
      if (isTechnical) {
        buffer.writeln('\n• Category (hypernym): ${current.hypernym}');
      } else {
        buffer.writeln(
          '\n• ${_defineHypernymLead(current.hypernym!, isSimple: isSimple)}',
        );
      }
    }

    final primary = isSimple
        ? _simplifySentence(current.definition)
        : current.definition;
    buffer.write('\n• Main meaning:\n  ${_ensurePeriod(_capitalize(primary))}');

    if (current.secondaryDef != null && current.secondaryDef!.trim().isNotEmpty) {
      final secondary = isSimple
          ? _simplifySentence(current.secondaryDef!)
          : current.secondaryDef!;
      buffer.write(
        '\n\n• Another meaning:\n  ${_ensurePeriod(_capitalize(secondary))}',
      );
    }

    if (current.example != null && current.example!.trim().isNotEmpty) {
      buffer.write(
        '\n\n• In a sentence:\n  "${_capitalize(current.example!.trim())}"',
      );
    }

    if (current.source == 'local') {
      final syns = await db.getSynonyms(current.word, minZipf: minZipf, limit: 8);
      if (syns.isNotEmpty) {
        buffer.write(
          '\n\n• Similar words:\n  ${syns.map((s) => s.synonym).join(', ')}',
        );
      }
    } else if (current.onlineSynonyms.isNotEmpty) {
      buffer.write(
        '\n\n• Similar words (online):\n  ${current.onlineSynonyms.take(8).join(', ')}',
      );
    }

    return buffer.toString();
  }

  /// Level 2 (SIMPLIFY): ELI5 framing with only everyday synonyms (zipf >= 5.0).
  Future<String> simplify(WordEntry? current) async {
    if (current == null) {
      return 'Look up a word first, then I can break it down more simply.';
    }

    final buffer = StringBuffer();
    final sourceTag = current.source == 'online'
        ? ' (online)'
        : current.source == 'slang_online'
            ? ' (slang · online)'
            : '';

    final lead = _pick([
      'In plain English',
      'To put it simply',
      'No jargon version',
      'In simple words',
    ]);
    buffer.write('$lead, "${current.word}"$sourceTag ');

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
      final tag = current.source == 'online'
          ? ' (online)'
          : current.source == 'slang_online'
              ? ' (slang · online)'
              : '';
      final lead = _pick([
        'Here\'s how you\'d use "${current.word}"$tag:',
        'In a sentence$tag:',
        'For example$tag:',
        'Try "${current.word}" like this$tag:',
      ]);
      return '$lead\n"${_capitalize(current.example!.trim())}"';
    }
    return 'I don\'t have a saved example sentence for "${current.word}".';
  }

  /// Returns plain-English alternatives grouped by simplicity.
  Future<String> synonyms(
    WordEntry? current, {
    double technicality = 0.3,
  }) async {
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

    if (current.source == 'slang' || current.source == 'slang_online') {
      return '"${current.word}" is a slang entry, so no synonym list is stored yet.';
    }

    final minZipf = technicality < 0.34 ? 4.8 : 4.0;
    final allSyns = await db.getSynonyms(current.word, minZipf: minZipf, limit: 12);
    if (allSyns.isEmpty) {
      return 'I don\'t have common synonyms for "${current.word}" offline.';
    }

    final everyday = allSyns
        .where((s) => s.zipfFreq >= 5.0)
        .map((s) => s.synonym)
        .toList();
    final useful = allSyns
        .where((s) => s.zipfFreq < 5.0 && s.zipfFreq >= minZipf)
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

  double _synonymMinZipf(double technicality) {
    if (technicality < 0.34) return 4.8;
    if (technicality > 0.66) return 4.0;
    return 4.3;
  }

  String _headerLine(WordEntry entry, {required bool isTechnical}) {
    if (entry.source == 'slang_online') {
      return '${entry.word} (slang · online)';
    }
    if (entry.source == 'online') {
      return '${entry.word} (${entry.pos}) (online)';
    }
    if (entry.source == 'slang') {
      return '${entry.word} (${entry.pos}) · slang';
    }
    final zipfInfo = isTechnical ? ' · zipf ${entry.zipfFreq.toStringAsFixed(2)}' : '';
    return '${entry.word} (${entry.pos}) · ${_rarityLabel(entry.zipfFreq)}$zipfInfo';
  }

  /// Formats a ranked online slang entry with an optional `1/N` page label.
  String formatSlangEntry(
    WordEntry entry, {
    int index = 0,
    int total = 1,
    double technicality = 0.3,
  }) {
    final pageSuffix = total > 1 ? ' · ${index + 1}/$total' : '';
    final headerOverride = '${entry.word} (slang · online$pageSuffix)';
    return _formatDefine(
      entry,
      const [],
      technicality: technicality,
      headerOverride: headerOverride,
    );
  }

  String _formatDefine(
    WordEntry entry,
    List<String> synonyms, {
    required double technicality,
    String? headerOverride,
  }) {
    final isSimple = technicality < 0.34;
    final isTechnical = technicality > 0.66;

    final buffer = StringBuffer();
    buffer.writeln(headerOverride ?? _headerLine(entry, isTechnical: isTechnical));

    if (entry.hypernym != null && entry.hypernym!.isNotEmpty) {
      if (isTechnical) {
        buffer.writeln('Category: ${entry.hypernym}');
      } else {
        buffer.writeln(
          _defineHypernymLead(entry.hypernym!, isSimple: isSimple),
        );
      }
    }

    final primary = isSimple
        ? _simplifySentence(entry.definition)
        : entry.definition;
    buffer.write(_ensurePeriod(_capitalize(primary)));

    if (isTechnical &&
        entry.secondaryDef != null &&
        entry.secondaryDef!.trim().isNotEmpty) {
      buffer.write(
        '\nSecondary: ${_ensurePeriod(_capitalize(entry.secondaryDef!))}',
      );
    }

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
    // Drop parenthetical glosses for cleaner readability.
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
  const ExplanationResult({
    required this.text,
    this.entry,
    this.suggestions = const [],
    this.slangEntries = const [],
  });

  final String text;
  final WordEntry? entry;
  final List<String> suggestions;
  final List<SlangEntry> slangEntries;
}
