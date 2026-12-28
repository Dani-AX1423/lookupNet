import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lookupnet/services/db_service.dart';
import 'package:lookupnet/services/intent_router.dart';
import 'package:lookupnet/services/phrase_extractor.dart';

class _FakeDbService extends DbService {
  _FakeDbService(this._known);

  final Set<String> _known;

  @override
  Future<bool> exists(String word) async => _known.contains(word);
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

    test('predicts SIMPLIFY, EXAMPLE, SYNONYMS, and CLEAR', () {
      expect(router.predict('sorry i dont understand'), Intent.simplify);
      expect(router.predict('explain like im 5'), Intent.simplify);
      expect(router.predict('use it in a sentence'), Intent.example);
      expect(router.predict('give me an example'), Intent.example);
      expect(router.predict('other words for this'), Intent.synonyms);
      expect(router.predict('synonyms'), Intent.synonyms);
      expect(router.predict('clear'), Intent.clear);
      expect(router.predict('reset chat'), Intent.clear);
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
  });
}
