import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_colors.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// ChatMessage
// ══════════════════════════════════════════════════════════════════════════════

class ChatMessage {
  final String id;
  final String text;
  final bool isUser;
  final String senderName;
  final DateTime time;
  final String? replyToText;
  bool isPinned;
  bool isStarred;

  ChatMessage({
    required this.id,
    required this.text,
    required this.isUser,
    this.senderName = '',
    DateTime? time,
    this.replyToText,
    this.isPinned = false,
    this.isStarred = false,
  }) : time = time ?? DateTime.now();

  /// Backend message shape (confirmed from live response):
  /// { "id": "...", "sender_id": "...", "sender_name": "...",
  ///   "body": "hello", "is_read": false, "created_at": "..." }
  factory ChatMessage.fromJson(
      Map<String, dynamic> json, String currentUserId) {
    final text = (json['body'] ?? json['message'] ?? json['text'] ?? json['content'] ?? '')
        .toString();

    final isUser = json['sender_id']?.toString() == currentUserId;
    final senderName = (json['sender_name'] ?? '').toString();

    DateTime? time;
    final rawTime = json['created_at'] ?? json['timestamp'] ?? json['time'];
    if (rawTime != null) {
      time = DateTime.tryParse(rawTime.toString());
    }

    final id = (json['id'] ?? '${DateTime.now().microsecondsSinceEpoch}').toString();

    return ChatMessage(
        id: id, text: text, isUser: isUser, senderName: senderName, time: time);
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ChatScreen
// ══════════════════════════════════════════════════════════════════════════════

class ChatScreen extends StatefulWidget {
  /// Pass a conversation id if you already know it (e.g. navigating from a
  /// conversations list). If null, the screen fetches the patient's PHC
  /// conversation(s) and uses the first one.
  final String? conversationId;

  /// Display name shown in the app bar (e.g. "Surulere Primary Health
  /// Centre"). Passed in from ConversationsListScreen; falls back to
  /// "Messages" if not provided.
  final String? conversationTitle;

  const ChatScreen({super.key, this.conversationId, this.conversationTitle});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _msgCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ChatMessage> _messages = [];

  String? _conversationId;
  String? _currentUserId;
  Timer? _pollTimer;
  bool _loading = true;
  bool _sending = false;
  String? _error;

  ChatMessage? _replyingTo;

  @override
  void initState() {
    super.initState();
    _conversationId = widget.conversationId;
    _init();
  }

  Future<void> _init() async {
    final me = await ApiService.getMe();
    if (ApiService.isSuccess(me)) {
      _currentUserId = (me['data'] as Map<String, dynamic>?)?['id']?.toString();
    }

    if (_conversationId == null) {
      final resolved = await _resolveConversationId();
      if (resolved == null) {
        setState(() {
          _loading = false;
          _error = 'No conversation available.';
        });
        return;
      }
      _conversationId = resolved;
    }

    await _loadMessages();

    // Poll for new messages (e.g. PHC admin replies) every 5 seconds.
    _pollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadMessages(silent: true),
    );
  }

  /// Fetch the PHC conversation list and pick the first conversation id.
  /// (Fallback for when ChatScreen is opened without a conversationId.)
  Future<String?> _resolveConversationId() async {
    try {
      final res = await ApiService.getConversations();
      if (!ApiService.isSuccess(res)) return null;

      final raw = res['data'] ?? res['results'] ?? res['conversations'];
      List list;
      if (raw is List) {
        list = raw;
      } else if (raw is Map && raw['results'] is List) {
        list = raw['results'] as List;
      } else {
        return null;
      }
      if (list.isEmpty) return null;

      final first = list.first as Map<String, dynamic>;
      final id = first['id'] ?? first['conversation_id'];
      return id?.toString();
    } catch (e) {
      debugPrint('>>> _resolveConversationId error: $e');
      return null;
    }
  }

  /// [silent] = true for background polling: no loading spinner, no error
  /// banner, and don't blow away current scroll position unnecessarily.
  ///
  /// Local-only flags (isPinned/isStarred) are preserved across a refresh
  /// by carrying them over from the previous in-memory copy of a message
  /// with the same id — the backend has no pin/star fields, so a refresh
  /// would otherwise silently reset them.
  Future<void> _loadMessages({bool silent = false}) async {
    if (_conversationId == null || _currentUserId == null) return;

    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final res = await ApiService.getPHCMessages(_conversationId!);
      if (!ApiService.isSuccess(res)) {
        if (!silent) {
          setState(() {
            _loading = false;
            _error = 'Could not load messages.';
          });
        }
        return;
      }

      final raw = res['data'] ?? res['results'] ?? res['messages'];
      List list;
      if (raw is List) {
        list = raw;
      } else if (raw is Map && raw['results'] is List) {
        list = raw['results'] as List;
      } else {
        list = [];
      }

      final wasAtBottom = !_scrollCtrl.hasClients ||
          _scrollCtrl.position.pixels >=
              _scrollCtrl.position.maxScrollExtent - 40;

      final oldById = {for (final m in _messages) m.id: m};
      final fresh = list
          .map((m) => ChatMessage.fromJson(m as Map<String, dynamic>, _currentUserId!))
          .toList();
      for (final m in fresh) {
        final old = oldById[m.id];
        if (old != null) {
          m.isPinned = old.isPinned;
          m.isStarred = old.isStarred;
        }
      }
      // Keep any locally-deleted (locally-removed) messages removed rather
      // than having them reappear on the next poll.
      fresh.removeWhere((m) => _locallyDeletedIds.contains(m.id));

      setState(() {
        _messages
          ..clear()
          ..addAll(fresh);
        _loading = false;
      });

      if (wasAtBottom) _scrollDown();
    } catch (e) {
      debugPrint('>>> _loadMessages error: $e');
      if (!silent) {
        setState(() {
          _loading = false;
          _error = 'Could not load messages.';
        });
      }
    }
  }

  final Set<String> _locallyDeletedIds = {};

  void _scrollDown() {
    Future.delayed(const Duration(milliseconds: 100), () {
      if (!_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    });
  }

  Future<void> _send() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || _conversationId == null || _sending) return;

    final replyText = _replyingTo?.text;

    setState(() {
      _messages.add(ChatMessage(
        id: 'local-${DateTime.now().microsecondsSinceEpoch}',
        text: text,
        isUser: true,
        replyToText: replyText,
      ));
      _sending = true;
      _msgCtrl.clear();
      _replyingTo = null;
    });
    _scrollDown();

    try {
      final res = await ApiService.sendPHCMessage(_conversationId!, text);
      if (!ApiService.isSuccess(res)) {
        _showSendError();
      } else {
        // Refresh from server so we get the canonical copy (id, timestamp,
        // etc.) instead of relying on the optimistic local bubble.
        await _loadMessages(silent: true);
      }
    } catch (e) {
      debugPrint('>>> sendPHCMessage error: $e');
      _showSendError();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _showSendError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Message failed to send. Try again.')),
    );
  }

  // ── message actions ────────────────────────────────────────────────────

  void _showMessageActions(ChatMessage msg) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(18),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 8),
            Container(
              width: 36, height: 4,
              decoration: BoxDecoration(
                  color: AppColors.cardBorder, borderRadius: BorderRadius.circular(2)),
            ),
            const SizedBox(height: 8),
            _actionTile(Icons.reply_outlined, 'Reply', () {
              Navigator.pop(ctx);
              setState(() => _replyingTo = msg);
            }),
            _actionTile(Icons.copy_all_outlined, 'Copy', () {
              Navigator.pop(ctx);
              Clipboard.setData(ClipboardData(text: msg.text));
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Message copied')));
            }),
            _actionTile(
              msg.isStarred ? Icons.star : Icons.star_border,
              msg.isStarred ? 'Unstar' : 'Star',
              () {
                Navigator.pop(ctx);
                setState(() => msg.isStarred = !msg.isStarred);
              },
            ),
            _actionTile(
              msg.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
              msg.isPinned ? 'Unpin' : 'Pin',
              () {
                Navigator.pop(ctx);
                setState(() {
                  if (!msg.isPinned) {
                    for (final m in _messages) {
                      m.isPinned = false;
                    }
                  }
                  msg.isPinned = !msg.isPinned;
                });
              },
            ),
            if (msg.isUser)
              _actionTile(Icons.delete_outline, 'Delete', () {
                Navigator.pop(ctx);
                setState(() {
                  _locallyDeletedIds.add(msg.id);
                  _messages.removeWhere((m) => m.id == msg.id);
                });
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Message removed from this device')));
              }, color: AppColors.riskHigh),
            const SizedBox(height: 6),
          ]),
        ),
      ),
    );
  }

  Widget _actionTile(IconData icon, String label, VoidCallback onTap, {Color? color}) {
    final c = color ?? AppColors.textDark;
    return ListTile(
      leading: Icon(icon, color: c, size: 21),
      title: Text(label, style: TextStyle(
          color: c, fontWeight: FontWeight.w700, fontSize: 15)),
      onTap: onTap,
      dense: true,
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  // ── date / time helpers ────────────────────────────────────────────────

  String _dateLabel(DateTime dt) {
    final now = DateTime.now();
    final d = DateTime(dt.year, dt.month, dt.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(d).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  String _timeLabel(DateTime dt) {
    final h24 = dt.hour;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    final ampm = h24 < 12 ? 'AM' : 'PM';
    return '$h12:$m $ampm';
  }

  String? _lastSeenLabel() {
    DateTime? last;
    for (final m in _messages) {
      if (!m.isUser && (last == null || m.time.isAfter(last))) last = m.time;
    }
    if (last == null) return null;
    final dateLabel = _dateLabel(last);
    if (dateLabel == 'Today') return 'Last seen today at ${_timeLabel(last)}';
    if (dateLabel == 'Yesterday') return 'Last seen yesterday at ${_timeLabel(last)}';
    return 'Last seen $dateLabel';
  }

  @override
  Widget build(BuildContext context) {
    final pinned = _messages.where((m) => m.isPinned).toList();
    final lastSeen = _lastSeenLabel();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        // ── header ──────────────────────────────────────────────────────
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 16, 14),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                CircleAvatar(
                  radius: 19,
                  backgroundColor: Colors.white.withOpacity(0.22),
                  child: Text(
                    (widget.conversationTitle?.isNotEmpty == true
                            ? widget.conversationTitle![0]
                            : 'M')
                        .toUpperCase(),
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.conversationTitle ?? 'Messages',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
                      const SizedBox(height: 2),
                      Text(
                        lastSeen ?? 'Send a message to start the conversation',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ),

        // ── pinned banner ───────────────────────────────────────────────
        if (pinned.isNotEmpty)
          Container(
            width: double.infinity,
            color: AppColors.primary.withOpacity(0.08),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(children: [
              const Icon(Icons.push_pin, size: 14, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(pinned.first.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.primary)),
              ),
              GestureDetector(
                onTap: () => setState(() => pinned.first.isPinned = false),
                child: const Icon(Icons.close, size: 15, color: AppColors.primary),
              ),
            ]),
          ),

        Expanded(child: _buildBody()),

        // ── reply preview ───────────────────────────────────────────────
        if (_replyingTo != null)
          Container(
            width: double.infinity,
            color: AppColors.surfaceLight,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(children: [
              Container(width: 3, height: 30, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Replying to ${_replyingTo!.isUser ? 'yourself' : (_replyingTo!.senderName.isEmpty ? 'them' : _replyingTo!.senderName)}',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                            color: AppColors.primary)),
                    Text(_replyingTo!.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, color: AppColors.textMedium)),
                  ],
                ),
              ),
              GestureDetector(
                onTap: () => setState(() => _replyingTo = null),
                child: const Icon(Icons.close, size: 18, color: AppColors.textMedium),
              ),
            ]),
          ),

        // ── input bar ───────────────────────────────────────────────────
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            border: const Border(top: BorderSide(color: AppColors.cardBorder)),
            boxShadow: [
              BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 6, offset: const Offset(0, -2)),
            ],
          ),
          padding: EdgeInsets.fromLTRB(10, 8, 10,
              MediaQuery.of(context).padding.bottom + 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _msgCtrl,
                enabled: _conversationId != null,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                  hintText: 'Type a message...',
                  hintStyle: const TextStyle(fontSize: 13.5, color: AppColors.textMedium),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide.none),
                  filled: true,
                  fillColor: AppColors.surfaceLight,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  isDense: true,
                ),
                style: const TextStyle(fontSize: 13.5, color: AppColors.textDark),
                textInputAction: TextInputAction.newline,
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _send,
              child: Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      colors: [AppColors.gradientStart, AppColors.gradientEnd]),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: AppColors.primary.withOpacity(0.35),
                        blurRadius: 8, offset: const Offset(0, 2)),
                  ],
                ),
                child: _sending
                    ? const Padding(
                        padding: EdgeInsets.all(10),
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.send_rounded, size: 18, color: Colors.white),
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: AppColors.primary));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48, color: AppColors.textMedium),
            const SizedBox(height: 16),
            Text(_error!, style: const TextStyle(fontSize: 14,
                fontWeight: FontWeight.w600, color: AppColors.textMedium)),
            const SizedBox(height: 12),
            TextButton(onPressed: _init, child: const Text('Retry')),
          ],
        ),
      );
    }
    if (_messages.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.chat_bubble_outline, size: 48, color: AppColors.textMedium),
            SizedBox(height: 16),
            Text('Send a message to get started',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
                    color: AppColors.textMedium)),
          ],
        ),
      );
    }

    // Build a flat list interleaving date separators between message groups.
    final items = <_ChatListItem>[];
    String? lastDateLabel;
    for (int i = 0; i < _messages.length; i++) {
      final msg = _messages[i];
      final dLabel = _dateLabel(msg.time);
      if (dLabel != lastDateLabel) {
        items.add(_ChatListItem.date(dLabel));
        lastDateLabel = dLabel;
      }
      final showSenderLabel = !msg.isUser &&
          msg.senderName.isNotEmpty &&
          (i == 0 || _messages[i - 1].isUser != msg.isUser ||
              _messages[i - 1].senderName != msg.senderName ||
              dLabel != _dateLabel(_messages[i - 1].time));
      items.add(_ChatListItem.message(msg, showSenderLabel));
    }

    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final item = items[i];
        if (item.isDate) return _DateSeparator(label: item.dateLabel!);
        return _MessageBubble(
          msg: item.message!,
          showSenderLabel: item.showSenderLabel,
          timeLabel: _timeLabel(item.message!.time),
          onLongPress: () => _showMessageActions(item.message!),
        );
      },
    );
  }
}

// small helper wrapper so ListView.builder can mix date separators with
// message bubbles in a single flat list.
class _ChatListItem {
  final bool isDate;
  final String? dateLabel;
  final ChatMessage? message;
  final bool showSenderLabel;

  _ChatListItem.date(this.dateLabel)
      : isDate = true, message = null, showSenderLabel = false;
  _ChatListItem.message(this.message, this.showSenderLabel)
      : isDate = false, dateLabel = null;
}

class _DateSeparator extends StatelessWidget {
  final String label;
  const _DateSeparator({required this.label});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: Text(label,
                style: const TextStyle(
                    fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.textMedium)),
          ),
        ),
      );
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage msg;
  final bool showSenderLabel;
  final String timeLabel;
  final VoidCallback onLongPress;

  const _MessageBubble({
    required this.msg,
    required this.timeLabel,
    required this.onLongPress,
    this.showSenderLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        crossAxisAlignment:
            msg.isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (showSenderLabel)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 3),
              child: Text(msg.senderName,
                  style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMedium,
                      fontWeight: FontWeight.w700)),
            ),
          GestureDetector(
            onLongPress: onLongPress,
            child: Container(
              margin: const EdgeInsets.only(bottom: 3),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.72),
              decoration: BoxDecoration(
                gradient: msg.isUser
                    ? const LinearGradient(
                        colors: [AppColors.gradientStart, AppColors.gradientEnd],
                        begin: Alignment.topLeft, end: Alignment.bottomRight)
                    : null,
                color: msg.isUser ? null : Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: msg.isUser
                      ? const Radius.circular(16)
                      : const Radius.circular(4),
                  bottomRight: msg.isUser
                      ? const Radius.circular(4)
                      : const Radius.circular(16),
                ),
                border: msg.isUser ? null : Border.all(color: AppColors.cardBorder),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 6,
                      offset: const Offset(0, 2)),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (msg.replyToText != null && msg.replyToText!.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: msg.isUser
                            ? Colors.white.withOpacity(0.18)
                            : AppColors.surfaceLight,
                        borderRadius: BorderRadius.circular(8),
                        border: Border(
                            left: BorderSide(
                                color: msg.isUser ? Colors.white70 : AppColors.primary,
                                width: 2.5)),
                      ),
                      child: Text(msg.replyToText!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              color: msg.isUser ? Colors.white70 : AppColors.textMedium)),
                    ),
                  Text(msg.text,
                      style: TextStyle(
                          fontSize: 13.5,
                          color: msg.isUser ? Colors.white : AppColors.textDark,
                          height: 1.3)),
                  const SizedBox(height: 4),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    if (msg.isStarred) ...[
                      Icon(Icons.star, size: 11,
                          color: msg.isUser ? Colors.white70 : AppColors.warningAmber),
                      const SizedBox(width: 3),
                    ],
                    if (msg.isPinned) ...[
                      Icon(Icons.push_pin, size: 10,
                          color: msg.isUser ? Colors.white70 : AppColors.primary),
                      const SizedBox(width: 3),
                    ],
                    Text(timeLabel,
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: msg.isUser ? Colors.white70 : AppColors.textMedium)),
                  ]),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}