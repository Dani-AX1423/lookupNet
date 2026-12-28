import 'package:flutter/material.dart' hide Intent;

import 'services/db_service.dart';
import 'services/explainer.dart';
import 'services/intent_router.dart';
import 'services/online_service.dart';
import 'services/phrase_extractor.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
    required this.text,
    required this.isUser,
  });

  final String text;
  final bool isUser;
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
  bool onlineFallbackEnabled = true;
  final List<ChatMessage> messages = [];

  bool _initializing = true;
  bool _isBusy = false;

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
          ChatMessage(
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
    setState(() {
      messages.clear();
      currentWord = null;
      _currentEntry = null;
    });
    _focusNode.requestFocus();
  }

  Future<void> _handleSend([String? presetText]) async {
    final raw = (presetText ?? _controller.text).trim();
    if (raw.isEmpty || _isBusy || _initializing) return;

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
      messages.add(ChatMessage(text: raw, isUser: true));
      _isBusy = true;
    });
    _scrollToBottom();

    String reply;
    try {
      switch (intent) {
        case Intent.define:
          final extracted = await PhraseExtractor.extract(raw, _db);
          currentWord = extracted.isNotEmpty ? extracted : raw.toLowerCase();
          final res = await _explainer.define(
            currentWord!,
            allowOnline: onlineFallbackEnabled,
          );
          _currentEntry = res.entry;
          reply = res.text;
        case Intent.simplify:
          reply = await _explainer.simplify(_currentEntry);
        case Intent.example:
          reply = _explainer.example(_currentEntry);
        case Intent.synonyms:
          reply = await _explainer.synonyms(_currentEntry);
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
        messages.add(ChatMessage(text: reply, isUser: false));
      }
    });
    _scrollToBottom();
  }

  Future<void> _handleAskOnline() async {
    final target = currentWord;
    if (target == null || target.isEmpty || _isBusy) return;

    setState(() {
      messages.add(ChatMessage(text: 'Ask online: "$target"', isUser: true));
      _isBusy = true;
    });
    _scrollToBottom();

    final res = await _explainer.define(
      target,
      allowOnline: true,
      forceOnline: true,
    );

    if (!mounted) return;
    setState(() {
      _isBusy = false;
      if (res.entry != null) {
        _currentEntry = res.entry;
      }
      messages.add(ChatMessage(text: res.text, isUser: false));
    });
    _scrollToBottom();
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
                            final showChips = !msg.isUser &&
                                index == lastBotIndex &&
                                !_isBusy &&
                                currentWord != null;
                            return Column(
                              crossAxisAlignment: msg.isUser
                                  ? CrossAxisAlignment.end
                                  : CrossAxisAlignment.start,
                              children: [
                                _buildMessageBubble(context, msg),
                                if (showChips) _buildQuickReplies(context),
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

  Widget _buildMessageBubble(BuildContext context, ChatMessage msg) {
    final scheme = Theme.of(context).colorScheme;
    final bg = msg.isUser ? scheme.primaryContainer : const Color(0xFF1A212D);
    final fg = msg.isUser ? scheme.onPrimaryContainer : const Color(0xFFE6EDF3);

    return Align(
      alignment: msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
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
        child: SelectableText(
          msg.text,
          style: TextStyle(color: fg, fontSize: 14.5, height: 1.42),
        ),
      ),
    );
  }

  Widget _buildTypingBubble() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF1A212D),
          borderRadius: BorderRadius.circular(16),
        ),
        child: const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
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

    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          chip('Simplify', () => _handleSend('Simplify')),
          chip('Example', () => _handleSend('Example')),
          chip('Synonyms', () => _handleSend('Synonyms')),
          chip('Ask Online', _handleAskOnline),
        ],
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
