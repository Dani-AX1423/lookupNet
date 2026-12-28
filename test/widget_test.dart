import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lookupnet/services/db_service.dart';
import 'package:lookupnet/services/intent_router.dart';
import 'package:lookupnet/services/online_service.dart';
import 'package:lookupnet/services/phrase_extractor.dart';
import 'package:lookupnet/services/spell_checker.dart';

class _FakeDbService extends DbService {
  _FakeDbService(this._known);

  final Set<String> _known;

  @override
  Future<bool> exists(String word) async => _known.contains(word);

  @override
  Future<List<String>> getSpellCandidates(String word) async {
    final key = word.trim().toLowerCase();
    final prefixLen = key.length > 3 ? 2 : 1;
    final prefix = key.substring(0, prefixLen);
    return _known
        .where(
          (w) =>
              w.startsWith(prefix) &&
              (w.length - key.length).abs() <= 2,
        )
        .toList();
  }
}

void main() {
  group('IntentRouter', () {
    late IntentRouter router;

    setUpAll(() {
      final json = File('assets/intent_mlp.json').readAsStringSync();
      router = IntentRouter.fromJsonString(json);
    });

    test('predicts DEFINE for words, questions, and quoted phrases', () {
      expect(router.predict('ephemeral'), Intent.define);
      expect(router.predict('what does mythical mean'), Intent.define);
      expect(router.predict("meaning of 'this is a mythical one'"), Intent.define);
      expect(router.predict('define alacrity'), Intent.define);
    });

    test('predicts SIMPLIFY, EXAMPLE, SYNONYMS, DETAIL, and CLEAR', () {
      expect(router.predict('sorry i dont understand'), Intent.simplify);
      expect(router.predict('explain like im 5'), Intent.simplify);
      expect(router.predict('use it in a sentence'), Intent.example);
      expect(router.predict('give me an example'), Intent.example);
      expect(router.predict('other words for this'), Intent.synonyms);
      expect(router.predict('synonyms'), Intent.synonyms);
      expect(router.predict('detail'), Intent.detail);
      expect(router.predict('explain detaily'), Intent.detail);
      expect(router.predict('explain in detail'), Intent.detail);
      expect(router.predict('tell me more'), Intent.detail);
      expect(router.predict('give a detailed explanation'), Intent.detail);
      expect(router.predict('more info'), Intent.detail);
      expect(router.predict('break it down further'), Intent.detail);
      expect(router.predict('clear'), Intent.clear);
      expect(router.predict('reset chat'), Intent.clear);
    });

    test('never misclassifies OOV short phrases like "but wait" as CLEAR', () {
      expect(router.predict('but wait'), Intent.define);
      expect(router.predict('purple giraffe'), Intent.define);
      expect(router.predict('clear'), Intent.clear);
      expect(router.predict('clear chat'), Intent.clear);
      expect(router.predict('start over'), Intent.clear);
    });
  });

  group('PhraseExtractor', () {
    final db = _FakeDbService({'kick the bucket', 'mythical', 'ephemeral'});

    test('isolates quoted phrases verbatim', () async {
      expect(
        await PhraseExtractor.extract("meaning of 'this is a mythical one'", db),
        'mythical',
      );
      expect(
        await PhraseExtractor.extract('define "kick the bucket"', db),
        'kick the bucket',
      );
    });

    test('strips conversational noise and keeps idioms in DB', () async {
      expect(
        await PhraseExtractor.extract('what does kick the bucket mean?', db),
        'kick the bucket',
      );
      expect(
        await PhraseExtractor.extract('What does ephemeral mean?', db),
        'ephemeral',
      );
    });

    test('detects slang triggers and strips them from the query', () async {
      final res = await PhraseExtractor.extractWithMeta(
        'meaning of sup in internet slang',
        db,
      );
      expect(res.text, 'sup');
      expect(res.isSlang, isTrue);

      final urban = await PhraseExtractor.extractWithMeta(
        'urban definition of rizz',
        db,
      );
      expect(urban.text, 'rizz');
      expect(urban.isSlang, isTrue);

      final normal = await PhraseExtractor.extractWithMeta(
        'what does ephemeral mean?',
        db,
      );
      expect(normal.text, 'ephemeral');
      expect(normal.isSlang, isFalse);
    });
  });

  group('SpellChecker', () {
    final db = _FakeDbService({
      'ephemeral',
      'epic',
      'epoch',
      'episodic',
      'mythical',
      'mystical',
      'cat',
      'car',
      'can',
    });

    test('returns high confidence for close typo like epemeral -> ephemeral', () async {
      final res = await SpellChecker.suggest('epemeral', db);
      expect(res.confidence, SpellConfidence.high);
      expect(res.matches.first.word, 'ephemeral');
      expect(res.matches.first.similarity, greaterThanOrEqualTo(0.85));
    });

    test('returns medium confidence when multiple close matches exist', () async {
      final res = await SpellChecker.suggest('myxxical', db);
      expect(res.confidence, SpellConfidence.medium);
      expect(res.matches.map((m) => m.word), containsAll(['mythical', 'mystical']));
    });

    test('returns none when no match clears 0.65 similarity', () async {
      final res = await SpellChecker.suggest('zzzzzz', db);
      expect(res.confidence, SpellConfidence.none);
      expect(res.matches, isEmpty);
    });
  });

  group('OnlineService slang ranking', () {
    test('ranks newer popular slang above ancient stale entries', () {
      final now = DateTime.utc(2026, 12, 28);
      final rawList = [
        {
          'word': 'cook',
          'definition': 'An old [2005] meaning.',
          'example': 'Check www.spam.com and other.com for more.',
          'thumbs_up': 400,
          'thumbs_down': 100,
          'written_on': '2005-03-12T00:00:00.000Z',
        },
        {
          'word': 'cook',
          'definition': 'Doing something [amazingly] well.',
          'example': 'Let him [cook]!',
          'thumbs_up': 150,
          'thumbs_down': 20,
          'written_on': '2025-05-01T00:00:00.000Z',
        },
        {
          'word': 'cook',
          'definition': 'Bad heavily downvoted entry.',
          'example': 'Ignored example',
          'thumbs_up': 5,
          'thumbs_down': 40,
          'written_on': '2026-01-01T00:00:00.000Z',
        },
      ];

      final ranked = OnlineService.rankSlangList(
        rawList,
        fallbackWord: 'cook',
        now: now,
        limit: 5,
      );

      // Heavily downvoted entry filtered out.
      expect(ranked.length, 2);
      // Newer 2025 entry beats the stale 2005 entry.
      expect(ranked.first.definition, 'Doing something amazingly well.');
      expect(ranked.first.example, 'Let him cook!');
      // URL-heavy spam example stripped from the older entry.
      expect(ranked[1].example, isNull);
    });

    test('detects spam/URL-only examples', () {
      expect(OnlineService.isSpamExample('www.example.com'), isTrue);
      expect(OnlineService.isSpamExample('visit https://spam.io now'), isTrue);
      expect(
        OnlineService.isSpamExample('go to foo.com and bar.com today'),
        isTrue,
      );
      expect(OnlineService.isSpamExample('Bro is really cooking today.'), isFalse);
    });
  });
}
