import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../models.dart';
import '../time/wib.dart';

class ChatService {
  ChatService({
    required this.userId,
    required this.accessToken,
    required this.baseUrl,
    required this.recipientId,
    this.senderName = '',
  });

  final String userId;
  final String accessToken;
  final String baseUrl;
  final String recipientId;
  final String senderName;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  ChatState _state = ChatState.disconnected;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  Timer? _typingDebounceTimer;
  bool _disposed = false;

  final _pendingMessages = <Map<String, dynamic>>[];

  final _stateController = StreamController<ChatState>.broadcast();
  final _messageController = StreamController<ChatMessage>.broadcast();
  final _messageDeletedController = StreamController<String>.broadcast();
  final _diaryAccessChanged = StreamController<String>.broadcast();
  final _typingController = StreamController<bool>.broadcast();
  final _presenceController = StreamController<ChatPresence>.broadcast();

  Stream<ChatState> get stateStream => _stateController.stream;
  Stream<ChatMessage> get messageStream => _messageController.stream;
  Stream<String> get messageDeletedStream => _messageDeletedController.stream;
  Stream<String> get diaryAccessChangedStream => _diaryAccessChanged.stream;
  Stream<bool> get typingStream => _typingController.stream;
  Stream<ChatPresence> get presenceStream => _presenceController.stream;

  ChatState get currentState => _state;

  void connect() {
    if (_disposed || _channel != null) return;
    _reconnectTimer?.cancel();
    _updateState(ChatState.connecting);
    unawaited(_openConnection());
  }

  Future<void> _openConnection() async {
    WebSocketChannel? channel;
    try {
      final wsScheme = baseUrl.startsWith('https') ? 'wss' : 'ws';
      final base = baseUrl.replaceFirst(RegExp(r'^https?'), wsScheme);
      final uri = Uri.parse('$base/v1/realtime/ws?access_token=$accessToken');

      channel = WebSocketChannel.connect(uri);
      _channel = channel;

      _subscription = channel.stream.listen(
        (data) {
          if (_channel == channel) _onData(data);
        },
        onError: (_) => _handleDisconnect(channel!),
        onDone: () => _handleDisconnect(channel!),
        cancelOnError: true,
      );

      await channel.ready;
      if (_disposed || _channel != channel) return;
      _updateState(ChatState.connected);
      _reconnectAttempt = 0;
      _startPing();
      _flushPendingMessages();
    } on Object catch (_) {
      if (channel != null) {
        _handleDisconnect(channel);
      } else {
        _updateState(ChatState.disconnected);
        _scheduleReconnect();
      }
    }
  }

  void _onData(dynamic data) {
    if (_disposed) return;
    try {
      final decoded = jsonDecode(data as String) as Map<String, dynamic>;
      final type = decoded['type']?.toString() ?? '';
      final eventData = decoded['data'];

      switch (type) {
        case 'chat_message':
          if (eventData is Map<String, dynamic>) {
            final sender = eventData['sender_id']?.toString();
            final recipient = eventData['recipient_id']?.toString();
            if (!((sender == recipientId && recipient == userId) ||
                (sender == userId && recipient == recipientId))) break;
            final msg = ChatMessage.fromJson(
              eventData,
              currentUserId: userId,
            );
            _messageController.add(msg);
          }
        case 'chat_message_deleted':
          if (eventData is Map<String, dynamic>) {
            final patient = eventData['patient_id'];
            final professional = eventData['professional_id'];
            final id = eventData['id'];
            if (id is String &&
                id.isNotEmpty &&
                ((patient == userId && professional == recipientId) ||
                    (patient == recipientId && professional == userId))) {
              _messageDeletedController.add(id);
            }
          }
        case 'diary_access_changed':
          if (eventData is Map<String, dynamic> &&
              eventData['patient_id'] == recipientId &&
              eventData['professional_id'] == userId &&
              eventData['diary_id'] is String) {
            _diaryAccessChanged.add(eventData['diary_id'] as String);
          }
        case 'typing_indicator':
          if (eventData is Map<String, dynamic>) {
            final senderId = eventData['sender_id']?.toString() ?? '';
            final isTyping = eventData['typing'] == true;
            if (senderId == recipientId) {
              _typingController.add(isTyping);
            }
          }
        case 'realtime.connected':
          break;
        case 'presence':
          if (eventData is Map<String, dynamic>) {
            if (eventData['user_id'] != recipientId ||
                eventData['online'] is! bool) break;
            final presence = ChatPresence(
              userId: recipientId,
              isOnline: eventData['online'] == true,
            );
            _presenceController.add(presence);
          }
          break;
        default:
          break;
      }
    } on Object {
      // ignore malformed messages
    }
  }

  void _handleDisconnect(WebSocketChannel channel) {
    if (_disposed || _channel != channel) return;
    _channel = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _updateState(ChatState.disconnected);
    _stopPing();
    _scheduleReconnect();
  }

  void _updateState(ChatState newState) {
    if (_state == newState) return;
    _state = newState;
    if (!_stateController.isClosed) {
      _stateController.add(newState);
    }
  }

  void _startPing() {
    _stopPing();
    _pingTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (_channel != null && _state == ChatState.connected) {
        try {
          _channel!.sink.add(jsonEncode({'type': 'ping'}));
        } on Object {
          // connection likely dead
        }
      }
    });
  }

  void _stopPing() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();

    final delay = Duration(
      seconds: (1 << _reconnectAttempt).clamp(1, 60),
    );
    _reconnectAttempt++;

    _reconnectTimer = Timer(delay, connect);
  }

  void sendMessage(String text,
      {String kind = 'text', Map<String, dynamic>? metadata}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty && metadata == null) return;

    final event = {
      'type': 'chat_message',
      'data': {
        'id': 'msg_${wibNow().millisecondsSinceEpoch}',
        'sender_id': userId,
        'sender_name': senderName,
        'recipient_id': recipientId,
        'text': trimmed,
        'kind': kind,
        if (metadata != null) 'metadata': metadata,
        'timestamp': wibIso(wibNow()),
      },
    };

    if (_state == ChatState.connected && _channel != null) {
      _channel!.sink.add(jsonEncode(event));
    } else {
      _pendingMessages.add(event);
    }
  }

  void _flushPendingMessages() {
    if (_pendingMessages.isEmpty) return;
    final toSend = List<Map<String, dynamic>>.from(_pendingMessages);
    _pendingMessages.clear();
    for (final event in toSend) {
      if (_channel != null && _state == ChatState.connected) {
        _channel!.sink.add(jsonEncode(event));
      } else {
        _pendingMessages.add(event);
      }
    }
  }

  void acknowledgeDisplayed(ChatMessage message) {
    final channel = _channel;
    if (_state != ChatState.connected ||
        channel == null ||
        message.isMine ||
        message.senderId != recipientId ||
        message.id.isEmpty) return;
    try {
      channel.sink.add(jsonEncode({
        'type': 'chat_displayed',
        'data': {'id': message.id, 'sender_id': message.senderId},
      }));
    } on Object {
      // The server can still deliver the push if the socket closed.
    }
  }

  void startTyping() {
    _typingDebounceTimer?.cancel();
    _sendTyping(true);
  }

  void stopTyping() {
    _typingDebounceTimer?.cancel();
    _typingDebounceTimer = Timer(const Duration(seconds: 2), () {
      _sendTyping(false);
    });
  }

  void _sendTyping(bool isTyping) {
    if (_state != ChatState.connected || _channel == null) return;
    final event = {
      'type': 'typing_indicator',
      'data': {
        'sender_id': userId,
        'recipient_id': recipientId,
        'typing': isTyping,
      },
    };
    _channel!.sink.add(jsonEncode(event));
  }

  void disconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopPing();
    _typingDebounceTimer?.cancel();
    final channel = _channel;
    _channel = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(channel?.sink.close());
    _updateState(ChatState.disconnected);
  }

  void dispose() {
    _disposed = true;
    disconnect();
    _stateController.close();
    _messageController.close();
    _messageDeletedController.close();
    _diaryAccessChanged.close();
    _typingController.close();
    _presenceController.close();
  }
}
