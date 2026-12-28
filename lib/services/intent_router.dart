import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;

enum Intent {
  define,
  simplify,
  example,
  synonyms,
  detail,
  clear;

  static Intent fromLabel(String label) {
    switch (label.toUpperCase()) {
      case 'SIMPLIFY':
        return Intent.simplify;
      case 'EXAMPLE':
        return Intent.example;
      case 'SYNONYMS':
        return Intent.synonyms;
      case 'DETAIL':
        return Intent.detail;
      case 'CLEAR':
        return Intent.clear;
      case 'DEFINE':
      default:
        return Intent.define;
    }
  }
}

/// Pure-Dart 2-layer MLP intent classifier loaded from `assets/intent_mlp.json`.
///
/// Architecture: bag-of-words input -> 16-neuron ReLU hidden layer -> 6-class Softmax.
class IntentRouter {
  IntentRouter._({
    required Map<String, int> vocabIndex,
    required List<List<double>> w1,
    required List<double> b1,
    required List<List<double>> w2,
    required List<double> b2,
    required List<String> labels,
  })  : _vocabIndex = vocabIndex,
        _w1 = w1,
        _b1 = b1,
        _w2 = w2,
        _b2 = b2,
        _labels = labels;

  final Map<String, int> _vocabIndex;
  final List<List<double>> _w1; // shape: (vocabSize, hiddenSize)
  final List<double> _b1; // shape: (hiddenSize,)
  final List<List<double>> _w2; // shape: (hiddenSize, numClasses)
  final List<double> _b2; // shape: (numClasses,)
  final List<String> _labels;

  static final RegExp _quotedPattern = RegExp(r'''['"]([^'"]+)['"]''');
  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9\s]');
  static final RegExp _whitespace = RegExp(r'\s+');

  /// Loads and initializes the classifier from the bundled JSON asset.
  static Future<IntentRouter> load({
    String assetPath = 'assets/intent_mlp.json',
  }) async {
    final raw = await rootBundle.loadString(assetPath);
    return IntentRouter.fromJsonString(raw);
  }

  /// Parses model weights from a JSON string (useful for unit tests).
  factory IntentRouter.fromJsonString(String jsonString) {
    final data = jsonDecode(jsonString) as Map<String, dynamic>;
    final vocabList = (data['vocab'] as List).cast<String>();
    final vocabIndex = <String, int>{
      for (var i = 0; i < vocabList.length; i++) vocabList[i]: i,
    };

    List<double> toDoubleList(List<dynamic> list) =>
        list.map((e) => (e as num).toDouble()).toList(growable: false);

    List<List<double>> toMatrix(List<dynamic> rows) => rows
        .map((r) => toDoubleList(r as List<dynamic>))
        .toList(growable: false);

    return IntentRouter._(
      vocabIndex: vocabIndex,
      w1: toMatrix(data['W1'] as List<dynamic>),
      b1: toDoubleList(data['b1'] as List<dynamic>),
      w2: toMatrix(data['W2'] as List<dynamic>),
      b2: toDoubleList(data['b2'] as List<dynamic>),
      labels: (data['labels'] as List).cast<String>(),
    );
  }

  /// Explicit commands allowed to trigger `Intent.clear`.
  static const Set<String> _explicitClearCommands = {
    'clear',
    'reset',
    'forget',
    'wipe',
    'cls',
    'clear chat',
    'reset chat',
    'start over',
  };

  static const double _minConfidence = 0.60;

  /// Predicts the user's conversational intent in <1ms.
  Intent predict(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return Intent.define;

    // Fallback rule: quoted phrase strongly forces DEFINE.
    if (_quotedPattern.hasMatch(trimmed)) {
      return Intent.define;
    }

    final tokens = tokenize(trimmed);
    if (tokens.isEmpty) return Intent.define;

    // Strictly guard CLEAR so arbitrary or OOV inputs can never wipe the chat.
    final normalized = tokens.join(' ');
    if (_explicitClearCommands.contains(normalized)) {
      return Intent.clear;
    }

    // Quick exact single-word shortcut for known control commands vs lookups.
    if (tokens.length == 1) {
      final only = tokens.first;
      const commandWords = {
        'simplify',
        'simpler',
        'eli5',
        'example',
        'examples',
        'synonym',
        'synonyms',
        'alternatives',
        'detail',
        'details',
        'detailed',
        'elaborate',
      };
      if (!commandWords.contains(only)) {
        return Intent.define;
      }
    }

    // If zero tokens appear in the vocabulary (all-zero BoW), default to DEFINE.
    final hasKnownToken = tokens.any(_vocabIndex.containsKey);
    if (!hasKnownToken) {
      return Intent.define;
    }

    final probs = forward(tokens);

    // Pick the highest-confidence non-CLEAR intent only.
    var bestIdx = -1;
    var bestProb = -1.0;
    for (var i = 0; i < probs.length; i++) {
      final candidate = Intent.fromLabel(_labels[i]);
      if (candidate == Intent.clear) continue;
      if (probs[i] > bestProb) {
        bestProb = probs[i];
        bestIdx = i;
      }
    }

    if (bestIdx == -1 || bestProb < _minConfidence) {
      return Intent.define;
    }

    return Intent.fromLabel(_labels[bestIdx]);
  }

  /// Executes the 2-layer MLP forward pass (ReLU + Softmax) and returns class probabilities.
  List<double> forward(List<String> tokens) {
    final hiddenSize = _b1.length;
    final numClasses = _b2.length;

    // Collect unique token indices present in the vocabulary (binary bag-of-words).
    final activeIndices = <int>{};
    for (final tok in tokens) {
      final idx = _vocabIndex[tok];
      if (idx != null) {
        activeIndices.add(idx);
      }
    }

    // Layer 1: z1 = x @ W1 + b1, a1 = ReLU(z1)
    final hidden = List<double>.from(_b1, growable: false);
    for (final idx in activeIndices) {
      final row = _w1[idx];
      for (var j = 0; j < hiddenSize; j++) {
        hidden[j] += row[j];
      }
    }
    for (var j = 0; j < hiddenSize; j++) {
      if (hidden[j] < 0) hidden[j] = 0;
    }

    // Layer 2: z2 = a1 @ W2 + b2
    final logits = List<double>.from(_b2, growable: false);
    for (var h = 0; h < hiddenSize; h++) {
      final act = hidden[h];
      if (act == 0) continue;
      final row = _w2[h];
      for (var c = 0; c < numClasses; c++) {
        logits[c] += act * row[c];
      }
    }

    // Softmax
    var maxLogit = logits[0];
    for (var c = 1; c < numClasses; c++) {
      if (logits[c] > maxLogit) maxLogit = logits[c];
    }

    var sumExp = 0.0;
    final probs = List<double>.filled(numClasses, 0.0);
    for (var c = 0; c < numClasses; c++) {
      final e = math.exp(logits[c] - maxLogit);
      probs[c] = e;
      sumExp += e;
    }
    for (var c = 0; c < numClasses; c++) {
      probs[c] /= sumExp;
    }

    return probs;
  }

  /// Lowercases and splits input into alphanumeric tokens.
  static List<String> tokenize(String text) {
    final cleaned = text.toLowerCase().replaceAll(_nonAlnum, ' ').trim();
    if (cleaned.isEmpty) return const [];
    return cleaned.split(_whitespace).where((t) => t.isNotEmpty).toList();
  }
}
