import 'dart:io';

import 'package:flutter/material.dart' hide Intent;
import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'services/db_service.dart';
import 'services/explainer.dart';
import 'services/intent_router.dart';
import 'services/online_service.dart';
import 'services/phrase_extractor.dart';
import 'widgets/streaming_text.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  runApp(const LookupNetApp());
}

class LookupNetApp extends StatelessWidget {
  const LookupNetApp({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4FD1C5),
      brightness: Brightness.dark,
    );

    return MaterialApp(
      title: 'lookupNet',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFF0E1116),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF141922),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
      ),
      home: const LookupScreen(),
    );
  }
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.text,
    required this.isUser,
    this.suggestions = const [],
    this.shouldAnimate = false,
  });

  final int id;
  final String text;
  final bool isUser;
  final List<String> suggestions;
  final bool shouldAnimate;
}

class LookupScreen extends StatefulWidget {
  const LookupScreen({super.key});

  @override
  State<LookupScreen> createState() => _LookupScreenState();
}

class _LookupScreenState extends State<LookupScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  final DbService _db = DbService();
  final OnlineService _online = OnlineService();
  late final Explainer _explainer = Explainer(db: _db, online: _online);
  IntentRouter? _router;

  // In-memory session state ONLY — vanishes when the app closes.
  String? currentWord;
  WordEntry? _currentEntry;
  List<SlangEntry> _slangEntries = const [];
  int _slangIndex = 0;
  bool onlineFallbackEnabled = true;
  double _technicality = 0.3;
  final List<ChatMessage> messages = [];

  bool _initializing = true;
  bool _isBusy = false;
  int _nextMessageId = 0;
  int? _revealedMessageId;

  ChatMessage _makeMessage({
    required String text,
    required bool isUser,
    List<String> suggestions = const [],
    bool shouldAnimate = false,
  }) {
    return ChatMessage(
      id: _nextMessageId++,
      text: text,
      isUser: isUser,
      suggestions: suggestions,
      shouldAnimate: shouldAnimate,
    );
  }

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    try {
      await Future.wait([
        _db.init(),
        IntentRouter.load().then((r) => _router = r),
      ]);
    } catch (e) {
      if (mounted) {
        messages.add(
          _makeMessage(
            text: 'Startup error: $e',
            isUser: false,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _initializing = false);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    _online.dispose();
    _db.close();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  void _clearSession() {
    HapticFeedback.lightImpact();
    setState(() {
      messages.clear();
      currentWord = null;
      _currentEntry = null;
      _slangEntries = const [];
      _slangIndex = 0;
      _revealedMessageId = null;
    });
    _focusNode.requestFocus();
  }

  Future<void> _handleSend([String? presetText]) async {
    final raw = (presetText ?? _controller.text).trim();
    if (raw.isEmpty || _isBusy || _initializing) return;

    HapticFeedback.lightImpact();
    if (presetText == null) {
      _controller.clear();
    }

    final router = _router;
    final intent = router?.predict(raw) ?? Intent.define;

    if (intent == Intent.clear) {
      _clearSession();
      return;
    }

    setState(() {
      messages.add(_makeMessage(text: raw, isUser: true));
      _isBusy = true;
    });
    _scrollToBottom();

    String reply;
    var suggestions = const <String>[];
    try {
      switch (intent) {
        case Intent.define:
          final extracted = await PhraseExtractor.extractWithMeta(raw, _db);
          currentWord =
              extracted.text.isNotEmpty ? extracted.text : raw.toLowerCase();
          _slangEntries = const [];
          _slangIndex = 0;
          final res = await _explainer.define(
            currentWord!,
            allowOnline: onlineFallbackEnabled,
            isSlang: extracted.isSlang,
            technicality: _technicality,
          );
          _currentEntry = res.entry;
          if (res.slangEntries.isNotEmpty) {
            _slangEntries = res.slangEntries;
            _slangIndex = 0;
          }
          reply = res.text;
          suggestions = res.suggestions;
        case Intent.simplify:
          reply = await _explainer.simplify(_currentEntry);
        case Intent.example:
          reply = _explainer.example(_currentEntry);
        case Intent.synonyms:
          reply = await _explainer.synonyms(
            _currentEntry,
            technicality: _technicality,
          );
        case Intent.detail:
          reply = await _explainer.explainDetail(
            _currentEntry,
            technicality: _technicality,
          );
        case Intent.clear:
          reply = '';
      }
    } catch (_) {
      reply = 'Something went wrong while looking that up.';
    }

    if (!mounted) return;
    setState(() {
      _isBusy = false;
      if (reply.isNotEmpty) {
        messages.add(
          _makeMessage(
            text: reply,
            isUser: false,
            suggestions: suggestions,
            shouldAnimate: true,
          ),
        );
      }
    });
    _scrollToBottom();
  }

  Future<void> _handleAskOnline() async {
    final target = currentWord;
    if (target == null || target.isEmpty || _isBusy) return;

    HapticFeedback.lightImpact();
    setState(() {
      messages.add(_makeMessage(text: 'Ask online: "$target"', isUser: true));
      _isBusy = true;
    });
    _scrollToBottom();

    final res = await _explainer.define(
      target,
      allowOnline: true,
      forceOnline: true,
      technicality: _technicality,
    );

    if (!mounted) return;
    setState(() {
      _isBusy = false;
      if (res.entry != null) {
        _currentEntry = res.entry;
        _slangEntries = const [];
        _slangIndex = 0;
      }
      messages.add(
        _makeMessage(
          text: res.text,
          isUser: false,
          suggestions: res.suggestions,
          shouldAnimate: true,
        ),
      );
    });
    _scrollToBottom();
  }

  Future<void> _handleAskSlang() async {
    final target = currentWord;
    if (target == null || target.isEmpty || _isBusy) return;

    HapticFeedback.lightImpact();
    setState(() {
      messages.add(_makeMessage(text: 'Slang: "$target"', isUser: true));
      _isBusy = true;
    });
    _scrollToBottom();

    final res = await _explainer.define(
      target,
      allowOnline: onlineFallbackEnabled,
      isSlang: true,
      technicality: _technicality,
    );

    if (!mounted) return;
    setState(() {
      _isBusy = false;
      if (res.entry != null) {
        _currentEntry = res.entry;
      }
      _slangEntries = res.slangEntries;
      _slangIndex = 0;
      messages.add(
        _makeMessage(
          text: res.text,
          isUser: false,
          suggestions: res.suggestions,
          shouldAnimate: true,
        ),
      );
    });
    _scrollToBottom();
  }

  void _handleNextSlangMeaning() {
    if (_slangEntries.length <= 1 || _isBusy) return;
    HapticFeedback.lightImpact();

    final nextIndex = (_slangIndex + 1) % _slangEntries.length;
    final nextWordEntry = _slangEntries[nextIndex].toWordEntry();
    final reply = _explainer.formatSlangEntry(
      nextWordEntry,
      index: nextIndex,
      total: _slangEntries.length,
      technicality: _technicality,
    );

    setState(() {
      _slangIndex = nextIndex;
      _currentEntry = nextWordEntry;
      messages.add(
        _makeMessage(
          text: reply,
          isUser: false,
          shouldAnimate: true,
        ),
      );
    });
    _scrollToBottom();
  }

  String _technicalityLabel(double value) {
    if (value < 0.34) return 'Simple';
    if (value > 0.66) return 'Technical';
    return 'Balanced';
  }

  void _showSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141922),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final label = _technicalityLabel(_technicality);
            final description = _technicality < 0.34
                ? 'Everyday words only, short and conversational.'
                : _technicality > 0.66
                    ? 'Exact POS, both definitions, zipf frequency, rarer synonyms.'
                    : 'Clear everyday phrasing with a simple category anchor.';

            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Technicality',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '$label (${_technicality.toStringAsFixed(2)})',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Slider(
                    value: _technicality,
                    min: 0.0,
                    max: 1.0,
                    divisions: 10,
                    label: label,
                    onChanged: (value) {
                      setModalState(() => _technicality = value);
                      setState(() => _technicality = value);
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Simple',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                      Text(
                        'Balanced',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                      Text(
                        'Technical',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Colors.white.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final lastBotIndex = messages.lastIndexWhere((m) => !m.isUser);

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'lookupNet',
          style: TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.2),
        ),
        actions: [
          IconButton(
            tooltip: 'Technicality settings',
            onPressed: _showSettingsSheet,
            icon: const Icon(Icons.tune_rounded),
          ),
          IconButton(
            tooltip: onlineFallbackEnabled
                ? 'Online fallback ON'
                : 'Offline only',
            onPressed: () {
              setState(() => onlineFallbackEnabled = !onlineFallbackEnabled);
            },
            icon: Icon(
              onlineFallbackEnabled
                  ? Icons.cloud_outlined
                  : Icons.cloud_off_outlined,
              color: onlineFallbackEnabled
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey,
            ),
          ),
          IconButton(
            tooltip: 'Clear session',
            onPressed: _clearSession,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _initializing
                  ? const Center(child: CircularProgressIndicator())
                  : messages.isEmpty
                      ? _buildEmptyState(context)
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          itemCount: messages.length + (_isBusy ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index == messages.length) {
                              return _buildTypingBubble();
                            }
                            final msg = messages[index];
                            final isNewestBot =
                                !msg.isUser && index == lastBotIndex;
                            final shouldStream = isNewestBot &&
                                msg.shouldAnimate &&
                                _revealedMessageId != msg.id;
                            final isRevealed = !isNewestBot ||
                                !msg.shouldAnimate ||
                                _revealedMessageId == msg.id;
                            final hasResolvedEntry = _currentEntry != null;
                            final showAskOnlineOnly = !hasResolvedEntry &&
                                !onlineFallbackEnabled &&
                                currentWord != null;
                            final showChips = isNewestBot &&
                                !_isBusy &&
                                msg.suggestions.isEmpty &&
                                (hasResolvedEntry || showAskOnlineOnly);
                            return Column(
                              crossAxisAlignment: msg.isUser
                                  ? CrossAxisAlignment.end
                                  : CrossAxisAlignment.start,
                              children: [
                                _buildMessageBubble(
                                  context,
                                  msg,
                                  shouldStream: shouldStream,
                                  onStreamComplete: () {
                                    if (!mounted) return;
                                    if (_revealedMessageId != msg.id) {
                                      setState(() => _revealedMessageId = msg.id);
                                    }
                                    _scrollToBottom();
                                  },
                                ),
                                if (msg.suggestions.isNotEmpty)
                                  _revealChipRow(
                                    visible: isRevealed,
                                    child: _buildSuggestionChips(
                                      context,
                                      msg.suggestions,
                                    ),
                                  ),
                                if (showChips)
                                  _revealChipRow(
                                    visible: isRevealed,
                                    child: _buildQuickReplies(context),
                                  ),
                              ],
                            );
                          },
                        ),
            ),
            _buildInputBar(context),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final muted = Colors.white.withValues(alpha: 0.55);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_rounded,
              size: 42,
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.8),
            ),
            const SizedBox(height: 12),
            const Text(
              'Instant, zero-footprint lookup',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 6),
            Text(
              'Try "ephemeral", "meaning of \'mythical\'", or "tsundere".\nNothing is saved when you close the app.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: muted, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }

  Widget _revealChipRow({
    required bool visible,
    required Widget child,
  }) {
    return AnimatedOpacity(
      opacity: visible ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: AnimatedScale(
        scale: visible ? 1.0 : 0.94,
        alignment: Alignment.centerLeft,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: IgnorePointer(
          ignoring: !visible,
          child: child,
        ),
      ),
    );
  }

  Widget _buildAnimatedEntrance({
    required Key key,
    required Widget child,
  }) {
    return TweenAnimationBuilder<double>(
      key: key,
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, 12.0 * (1.0 - value)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  void _copyToClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Copied'),
          duration: Duration(milliseconds: 1100),
          behavior: SnackBarBehavior.floating,
          width: 110,
        ),
      );
  }

  Widget _buildMessageBubble(
    BuildContext context,
    ChatMessage msg, {
    required bool shouldStream,
    required VoidCallback onStreamComplete,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final bg = msg.isUser ? scheme.primaryContainer : const Color(0xFF1A212D);
    final fg = msg.isUser ? scheme.onPrimaryContainer : const Color(0xFFE6EDF3);
    final textStyle = TextStyle(color: fg, fontSize: 14.5, height: 1.42);

    final bubble = Align(
      alignment: msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: msg.isUser ? null : () => _copyToClipboard(msg.text),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.84,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(msg.isUser ? 16 : 4),
              bottomRight: Radius.circular(msg.isUser ? 4 : 16),
            ),
          ),
          child: shouldStream
              ? StreamingText(
                  text: msg.text,
                  style: textStyle,
                  animate: true,
                  onComplete: onStreamComplete,
                )
              : SelectableText(
                  msg.text,
                  style: textStyle,
                ),
        ),
      ),
    );

    return _buildAnimatedEntrance(
      key: ValueKey('msg_${msg.id}'),
      child: bubble,
    );
  }

  Widget _buildTypingBubble() {
    return _buildAnimatedEntrance(
      key: const ValueKey('typing_bubble'),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          decoration: BoxDecoration(
            color: const Color(0xFF1A212D),
            borderRadius: BorderRadius.circular(16),
          ),
          child: const ThreeDotPulse(),
        ),
      ),
    );
  }

  Widget _buildSuggestionChips(
    BuildContext context,
    List<String> suggestions,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: suggestions.map((word) {
          return ActionChip(
            label: Text(
              word,
              style: TextStyle(fontSize: 12.5, color: scheme.onPrimaryContainer),
            ),
            backgroundColor: scheme.primaryContainer.withValues(alpha: 0.7),
            side: BorderSide(color: scheme.primary.withValues(alpha: 0.35)),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            visualDensity: VisualDensity.compact,
            onPressed: _isBusy
                ? null
                : () {
                    HapticFeedback.lightImpact();
                    _handleSend(word);
                  },
          );
        }).toList(),
      ),
    );
  }

  Widget _buildQuickReplies(BuildContext context) {
    final chipStyle = TextStyle(
      fontSize: 12.5,
      color: Theme.of(context).colorScheme.primary,
    );

    Widget chip(String label, VoidCallback onTap) {
      return ActionChip(
        label: Text(label, style: chipStyle),
        backgroundColor: const Color(0xFF161C26),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        visualDensity: VisualDensity.compact,
        onPressed: onTap,
      );
    }

    final hasResolvedEntry = _currentEntry != null;
    final canCycleSlang =
        _slangEntries.length > 1 && _currentEntry?.source == 'slang_online';
    final chips = hasResolvedEntry
        ? <Widget>[
            if (canCycleSlang) chip('Next Meaning', _handleNextSlangMeaning),
            chip('Simplify', () => _handleSend('Simplify')),
            chip('Detail', () => _handleSend('Detail')),
            chip('Example', () => _handleSend('Example')),
            chip('Synonyms', () => _handleSend('Synonyms')),
            chip('Slang', _handleAskSlang),
            chip('Ask Online', _handleAskOnline),
          ]
        : <Widget>[
            chip('Ask Online', _handleAskOnline),
          ];

    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: chips,
      ),
    );
  }

  Widget _buildInputBar(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
      decoration: const BoxDecoration(
        color: Color(0xFF141922),
        border: Border(
          top: BorderSide(color: Color(0xFF232B38)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              autofocus: true,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _handleSend(),
              style: const TextStyle(fontSize: 15),
              decoration: InputDecoration(
                hintText: 'Ask a word or phrase...',
                hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
                filled: true,
                fillColor: const Color(0xFF0E1116),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            onPressed: _isBusy || _initializing ? null : () => _handleSend(),
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
        ],
      ),
    );
  }
}
