import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Represents a dictionary entry from either `custom_slang`, `words`, or online fallback.
class WordEntry {
  const WordEntry({
    required this.word,
    required this.pos,
    required this.definition,
    this.secondaryDef,
    this.example,
    this.hypernym,
    this.zipfFreq = 0.0,
    this.source = 'local',
    this.onlineSynonyms = const [],
  });

  final String word;
  final String pos;
  final String definition;
  final String? secondaryDef;
  final String? example;
  final String? hypernym;
  final double zipfFreq;

  /// One of `'local'`, `'slang'`, or `'online'`.
  final String source;

  /// Synonyms fetched directly from online API (never persisted).
  final List<String> onlineSynonyms;
}

class SynonymEntry {
  const SynonymEntry({required this.synonym, required this.zipfFreq});

  final String synonym;
  final double zipfFreq;
}

/// Read-only local SQLite dictionary backed by the bundled `assets/dictionary.db`.
class DbService {
  Database? _db;

  Future<Database> _openDb() async {
    if (_db != null) return _db!;

    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, 'dictionary.db');

    // Copy bundled asset on first launch only.
    if (!await File(dbPath).exists()) {
      await Directory(p.dirname(dbPath)).create(recursive: true);
      final data = await rootBundle.load('assets/dictionary.db');
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await File(dbPath).writeAsBytes(bytes, flush: true);
    }

    _db = await openDatabase(dbPath, readOnly: true);
    return _db!;
  }

  /// Ensures the database is copied and opened ahead of the first query.
  Future<void> init() async {
    await _openDb();
  }

  /// Returns true if [word] exists in `custom_slang` or `words`.
  Future<bool> exists(String word) async {
    final key = word.trim().toLowerCase();
    if (key.isEmpty) return false;
    final db = await _openDb();

    final slang = await db.query(
      'custom_slang',
      columns: ['word'],
      where: 'word = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (slang.isNotEmpty) return true;

    final rows = await db.query(
      'words',
      columns: ['word'],
      where: 'word = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Checks `custom_slang` first, then `words`.
  Future<WordEntry?> lookupWord(String word) async {
    final key = word.trim().toLowerCase();
    if (key.isEmpty) return null;
    final db = await _openDb();

    final slangRows = await db.query(
      'custom_slang',
      where: 'word = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (slangRows.isNotEmpty) {
      final row = slangRows.first;
      return WordEntry(
        word: row['word'] as String,
        pos: 'slang',
        definition: row['definition'] as String,
        example: row['example'] as String?,
        zipfFreq: 4.5,
        source: 'slang',
      );
    }

    final wordRows = await db.query(
      'words',
      where: 'word = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (wordRows.isEmpty) return null;

    final row = wordRows.first;
    return WordEntry(
      word: row['word'] as String,
      pos: row['pos'] as String,
      definition: row['definition'] as String,
      secondaryDef: row['secondary_def'] as String?,
      example: row['example'] as String?,
      hypernym: row['hypernym'] as String?,
      zipfFreq: (row['zipf_freq'] as num).toDouble(),
      source: 'local',
    );
  }

  /// Returns synonyms for [word] filtered by `zipf_freq >= minZipf`, ordered most common first.
  Future<List<SynonymEntry>> getSynonyms(
    String word, {
    double minZipf = 4.3,
    int limit = 10,
  }) async {
    final key = word.trim().toLowerCase();
    if (key.isEmpty) return const [];
    final db = await _openDb();

    final rows = await db.query(
      'synonyms',
      columns: ['synonym', 'zipf_freq'],
      where: 'word = ? AND zipf_freq >= ?',
      whereArgs: [key, minZipf],
      orderBy: 'zipf_freq DESC',
      limit: limit,
    );

    return rows
        .map(
          (r) => SynonymEntry(
            synonym: r['synonym'] as String,
            zipfFreq: (r['zipf_freq'] as num).toDouble(),
          ),
        )
        .toList(growable: false);
  }

  /// Fetches candidate words for fuzzy spell-checking that share the same
  /// first letter (or first two letters if length > 3) and length within ±2.
  Future<List<String>> getSpellCandidates(String word) async {
    final key = word.trim().toLowerCase();
    if (key.isEmpty) return const [];
    final db = await _openDb();

    final prefixLen = key.length > 3 ? 2 : 1;
    final prefix = key.substring(0, prefixLen);
    final minLen = (key.length - 2).clamp(1, key.length);
    final maxLen = key.length + 2;

    final rows = await db.rawQuery(
      'SELECT word FROM words '
      'WHERE word LIKE ? AND LENGTH(word) BETWEEN ? AND ? '
      'ORDER BY zipf_freq DESC',
      ['$prefix%', minLen, maxLen],
    );

    return rows.map((r) => r['word'] as String).toList(growable: false);
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
