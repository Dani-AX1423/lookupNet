import 'db_service.dart';

/// Extracts the target word or idiom from natural conversational input.
class PhraseExtractor {
  PhraseExtractor._();

  static final RegExp _quotedPattern = RegExp(r'''['"]([^'"]+)['"]''');
  static final RegExp _whitespace = RegExp(r'\s+');
  static final RegExp _trailingPunct = RegExp(r'''[?.!,;:]+$''');
  static final RegExp _leadingPunct = RegExp(r'''^[?.!,;:]+''');

  static const List<String> _noisePrefixes = [
    'what is the meaning of',
    'what is the definition of',
    'tell me the meaning of',
    'tell me the definition of',
    'whats the meaning of',
    "what's the meaning of",
    'meaning of the phrase',
    'meaning of the word',
    'definition of the word',
    'meaning of',
    'meaning for',
    'definition of',
    'explain what',
    'tell me what',
    'what does the word',
    'what does',
    'what means',
    'what is a',
    'what is an',
    'what is',
    'define the word',
    'define',
    'explain',
    'look up',
    'lookup',
    'who is a',
    'who is an',
    'who is',
  ];

  static const List<String> _noiseSuffixes = [
    'mean in simple words',
    'in simple words',
    'in plain english',
    'mean',
    'means',
  ];

  static const Set<String> _stopwords = {
    'a',
    'an',
    'the',
    'this',
    'that',
    'these',
    'those',
    'is',
    'are',
    'was',
    'were',
    'be',
    'been',
    'being',
    'am',
    'of',
    'in',
    'on',
    'at',
    'to',
    'for',
    'with',
    'by',
    'from',
    'as',
    'it',
    'its',
    'one',
    'ones',
    'and',
    'or',
    'but',
    'if',
    'so',
    'do',
    'does',
    'did',
    'what',
    'which',
    'who',
    'how',
    'why',
    'please',
    'word',
    'phrase',
    'term',
    'very',
    'really',
    'just',
    'some',
    'my',
    'your',
    'his',
    'her',
    'their',
    'our',
    'me',
    'you',
  };

  /// Extracts the cleanest target phrase/word from [rawInput].
  ///
  /// Checks the database first so multi-word idioms (e.g. "kick the bucket")
  /// survive intact before stopword stripping kicks in.
  static Future<String> extract(String rawInput, DbService db) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';

    // 1. If the user quoted a word/phrase, isolate it immediately.
    final quoteMatch = _quotedPattern.firstMatch(trimmed);
    String candidate;
    if (quoteMatch != null) {
      candidate = _normalize(quoteMatch.group(1) ?? '');
      // Check if the full quoted phrase exists verbatim in DB first.
      if (candidate.isNotEmpty && await db.exists(candidate)) {
        return candidate;
      }
    } else {
      // 2. Strip conversational noise prefixes/suffixes.
      candidate = _stripNoise(_normalize(trimmed));
      if (candidate.isNotEmpty && await db.exists(candidate)) {
        return candidate;
      }
    }

    // 3. Fallback: strip common English stopwords and return the remaining word(s).
    final tokens = candidate
        .split(_whitespace)
        .map((t) => t.replaceAll(_leadingPunct, '').replaceAll(_trailingPunct, ''))
        .where((t) => t.isNotEmpty)
        .toList();

    final filtered = tokens.where((t) => !_stopwords.contains(t)).toList();
    if (filtered.isEmpty) {
      return candidate;
    }

    // If multiple content words remain, check if they match as a phrase first.
    if (filtered.length > 1) {
      final joined = filtered.join(' ');
      if (await db.exists(joined)) {
        return joined;
      }
      // Otherwise prefer the first surviving word that exists in the local DB.
      for (final word in filtered) {
        if (await db.exists(word)) {
          return word;
        }
      }
      return joined;
    }

    return filtered.first;
  }

  static String _normalize(String text) {
    return text
        .toLowerCase()
        .replaceAll(_leadingPunct, '')
        .replaceAll(_trailingPunct, '')
        .replaceAll(_whitespace, ' ')
        .trim();
  }

  static String _stripNoise(String text) {
    var result = text;

    for (final prefix in _noisePrefixes) {
      if (result.startsWith('$prefix ')) {
        result = result.substring(prefix.length).trim();
        break;
      }
    }

    result = result.replaceAll(_trailingPunct, '').trim();

    for (final suffix in _noiseSuffixes) {
      if (result.endsWith(' $suffix')) {
        result = result.substring(0, result.length - suffix.length).trim();
        break;
      }
    }

    return result.replaceAll(_trailingPunct, '').trim();
  }
}
