import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'api_service.dart';
import 'chat.dart';

/// Entry point for the "Messages" tab. Mirrors the web layout: a list of
/// conversations (avatar, name, last message preview, unread badge, time),
/// tapping one opens the individual thread in ChatScreen.
class ConversationsListScreen extends StatefulWidget {
  const ConversationsListScreen({super.key});

  @override
  State<ConversationsListScreen> createState() =>
      _ConversationsListScreenState();
}

class _Conversation {
  final String id;
  final String otherUserName;
  final String lastMessage;
  final DateTime? lastMessageAt;
  final int unreadCount;

  _Conversation({
    required this.id,
    required this.otherUserName,
    required this.lastMessage,
    required this.lastMessageAt,
    required this.unreadCount,
  });

  factory _Conversation.fromJson(Map<String, dynamic> json) {
    final other = json['other_user'] as Map<String, dynamic>?;
    DateTime? lastAt;
    final rawLastAt = json['last_message_at'];
    if (rawLastAt != null) lastAt = DateTime.tryParse(rawLastAt.toString());
    return _Conversation(
      id: (json['id'] ?? json['conversation_id']).toString(),
      otherUserName:
          (other?['full_name'] ?? json['name'] ?? 'Conversation').toString(),
      lastMessage: (json['last_message'] ?? '').toString(),
      lastMessageAt: lastAt,
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class _ConversationsListScreenState extends State<ConversationsListScreen> {
  bool _loading = true;
  String? _error;
  List<_Conversation> _conversations = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ApiService.getConversations();
      if (!ApiService.isSuccess(res)) {
        setState(() {
          _loading = false;
          _error = 'Could not load messages.';
        });
        return;
      }

      final raw = res['data'] ?? res['results'] ?? res['conversations'];
      List list;
      if (raw is List) {
        list = raw;
      } else if (raw is Map && raw['results'] is List) {
        list = raw['results'] as List;
      } else {
        list = [];
      }

      final convos = list
          .map((c) => _Conversation.fromJson(c as Map<String, dynamic>))
          .toList();
      convos.sort((a, b) {
        if (a.lastMessageAt == null) return 1;
        if (b.lastMessageAt == null) return -1;
        return b.lastMessageAt!.compareTo(a.lastMessageAt!);
      });

      setState(() {
        _conversations = convos;
        _loading = false;
      });
    } catch (e) {
      debugPrint('>>> ConversationsList _load error: $e');
      setState(() {
        _loading = false;
        _error = 'Could not load messages.';
      });
    }
  }

  String _timeAgo(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.inDays >= 1) return '${diff.inDays}d';
    if (diff.inHours >= 1) return '${diff.inHours}h';
    if (diff.inMinutes >= 1) return '${diff.inMinutes}m';
    return 'now';
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return '?';
    final first = parts.first[0];
    final second = parts.length > 1 && parts.last.isNotEmpty ? parts.last[0] : '';
    return (first + second).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Messages',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: AppColors.textDark),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 100),
          const Icon(Icons.error_outline, size: 48, color: AppColors.textLight),
          const SizedBox(height: 16),
          Center(
            child: Text(_error!,
                style: const TextStyle(fontSize: 14, color: AppColors.textMedium)),
          ),
          const SizedBox(height: 12),
          Center(child: TextButton(onPressed: _load, child: const Text('Retry'))),
        ],
      );
    }

    if (_conversations.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 100),
          Icon(Icons.chat_bubble_outline, size: 48, color: AppColors.textLight),
          SizedBox(height: 16),
          Center(
            child: Text('No conversations yet',
                style: TextStyle(fontSize: 14, color: AppColors.textMedium)),
          ),
        ],
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: _conversations.length,
      separatorBuilder: (_, __) =>
          const Divider(height: 1, indent: 78, color: Color(0xFFF2F4F7)),
      itemBuilder: (_, i) {
        final c = _conversations[i];
        final hasUnread = c.unreadCount > 0;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          leading: Stack(children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: AppColors.primary.withOpacity(0.85),
              child: Text(_initials(c.otherUserName),
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            if (hasUnread)
              Positioned(
                right: 0,
                top: 0,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                  decoration: const BoxDecoration(
                      color: Color(0xFFFF6B6B), shape: BoxShape.circle),
                  child: Text('${c.unreadCount}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w700)),
                ),
              ),
          ]),
          title: Text(c.otherUserName,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: hasUnread ? FontWeight.w700 : FontWeight.w600,
                  color: AppColors.textDark)),
          subtitle: Text(
            c.lastMessage.isEmpty ? 'No messages yet' : c.lastMessage,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 13,
                color: hasUnread ? AppColors.textDark : AppColors.textMedium),
          ),
          trailing: Text(_timeAgo(c.lastMessageAt),
              style: const TextStyle(fontSize: 11, color: AppColors.textLight)),
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => ChatScreen(
                  conversationId: c.id,
                  conversationTitle: c.otherUserName,
                ),
              ),
            );
            _load(); // refresh unread counts / last message on return
          },
        );
      },
    );
  }
}