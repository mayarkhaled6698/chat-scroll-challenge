import 'dart:async';
import 'package:cross_cache/cross_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart' hide InMemoryChatController;
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:flyer_chat_image_message/flyer_chat_image_message.dart';
import 'package:flyer_chat_text_message/flyer_chat_text_message.dart';
import 'package:flyer_chat_text_stream_message/flyer_chat_text_stream_message.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import 'gemini_stream_manager.dart';
import 'in_memory_chat_controller.dart';

const Duration _kChunkAnimationDuration = Duration(milliseconds: 350);

class GeminiChatScreen extends StatefulWidget {
  final String geminiApiKey;
  const GeminiChatScreen({super.key, required this.geminiApiKey});

  @override
  State<GeminiChatScreen> createState() => _GeminiChatScreenState();
}

class _GeminiChatScreenState extends State<GeminiChatScreen> {
  // --- Core dependencies ---
  final _uuid = const Uuid();
  final _crossCache = CrossCache();
  final _scrollController = ScrollController();
  final _chatController = InMemoryChatController();

  final _currentUser = const User(id: 'me');
  final _agent = const User(id: 'agent');

  late final GenerativeModel _model;
  late final ChatSession _chatSession;
  late final GeminiStreamManager _streamManager;

  // --- Streaming state ---
  bool _isStreaming = false;
  StreamSubscription? _currentStreamSubscription;
  String? _currentStreamId;

  // --- Auto-scroll control ---
  bool _userScrolling = false;

  @override
  void initState() {
    super.initState();

    _scrollController.addListener(_handleScroll);
    _streamManager = GeminiStreamManager(chatController: _chatController, chunkAnimationDuration: _kChunkAnimationDuration);

    _model = GenerativeModel(model: 'gemini-2.5-flash-lite', apiKey: widget.geminiApiKey, safetySettings: [SafetySetting(HarmCategory.dangerousContent, HarmBlockThreshold.none)]);

    _chatSession = _model.startChat();
  }

  @override
  void dispose() {
    _currentStreamSubscription?.cancel();
    _streamManager.dispose();
    _chatController.dispose();
    _scrollController.dispose();
    _crossCache.dispose();
    super.dispose();
  }

  // ---------------- Auto-scroll ----------------
  void _handleScroll() {
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    _userScrolling = (maxScroll - currentScroll) > 50;
  }

  void _scrollToBottom({bool animated = true}) {
    if (_userScrolling || !_scrollController.hasClients) return;

    final position = _scrollController.position.maxScrollExtent;
    if (animated) {
      _scrollController.animateTo(position, duration: const Duration(milliseconds: 25), curve: Curves.easeOut);
    } else {
      _scrollController.jumpTo(position);
    }
  }

  bool _isNearBottom() {
    if (!_scrollController.hasClients) return true;
    return (_scrollController.position.maxScrollExtent - _scrollController.offset) <= 100.0;
  }

  // ---------------- Message sending ----------------
  void _handleMessageSend(String text) async {
    // Insert local message immediately
    await _chatController.insertMessage(
      TextMessage(id: _uuid.v4(), authorId: _currentUser.id, createdAt: DateTime.now().toUtc(), text: text, metadata: isOnlyEmoji(text) ? {'isOnlyEmoji': true} : null),
    );

    _sendContent(text);

    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _stopCurrentStream() {
    if (_currentStreamSubscription != null && _currentStreamId != null) {
      _currentStreamSubscription!.cancel();
      _currentStreamSubscription = null;

      _streamManager.errorStream(_currentStreamId!, 'Stream stopped by user');

      setState(() => _isStreaming = false);
      _currentStreamId = null;
    }
  }

  // ------  mock response function -------
  // Future<void> _sendMockResponse(String userText) async {
  //   final streamId = _uuid.v4();
  //
  //   final streamMessage = TextStreamMessage(id: streamId, authorId: _agent.id, createdAt: DateTime.now().toUtc(), streamId: streamId);
  //
  //   await _chatController.insertMessage(streamMessage);
  //   _streamManager.startStream(streamId, streamMessage);
  //
  //   const originalChunks = ["Hi there! ", "This is a mock response ", "because API quota was exceeded.\n"];
  //   final mockChunks = List.generate(100, (_) => originalChunks).expand((e) => e).toList();
  //
  //   for (final chunk in mockChunks) {
  //     _streamManager.addChunk(streamId, chunk);
  //     WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  //     await Future.delayed(const Duration(milliseconds: 15));
  //   }
  //
  //   await _streamManager.completeStream(streamId);
  //   if (mounted) setState(() => _isStreaming = false);
  // }

  Future<void> _sendContent(String userText) async {
    final streamId = _uuid.v4();
    _currentStreamId = streamId;
    TextStreamMessage? streamMessage;
    var messageInserted = false;

    setState(() => _isStreaming = true);

    Future<void> createAndInsertMessage() async {
      if (messageInserted || !mounted) return;
      messageInserted = true;

      streamMessage = TextStreamMessage(id: streamId, authorId: _agent.id, createdAt: DateTime.now().toUtc(), streamId: streamId);

      await _chatController.insertMessage(streamMessage!);
      _streamManager.startStream(streamId, streamMessage!);

      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }

    try {
      final content = Content.text(userText);
      final response = _chatSession.sendMessageStream(content);

      _currentStreamSubscription = response.listen(
        (chunk) async {
          if (chunk.text == null || chunk.text!.isEmpty) return;

          if (!messageInserted) await createAndInsertMessage();
          if (streamMessage == null) return;

          _streamManager.addChunk(streamId, chunk.text!);
          if (_isNearBottom()) WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        },
        onDone: () async {
          if (streamMessage != null) await _streamManager.completeStream(streamId);
          setState(() => _isStreaming = false);
          _currentStreamSubscription = null;
          _currentStreamId = null;
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        },
        onError: (error) async {
          if (error.toString().contains("Quota exceeded")) {
            await _sendContent(userText);
          } else {
            _handleStreamError(streamId, error, streamMessage);
          }
        },
      );
    } catch (error) {
      _handleStreamError(streamId, error, streamMessage);
    }
  }

  void _handleStreamError(String streamId, dynamic error, TextStreamMessage? streamMessage) async {
    debugPrint('Generation error for $streamId: $error');
    if (streamMessage != null) await _streamManager.errorStream(streamId, error);
    if (mounted) setState(() => _isStreaming = false);
    _currentStreamSubscription = null;
    _currentStreamId = null;
  }

  // ---------------- UI ----------------
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Gemini Chat')),
      body: ChangeNotifierProvider.value(
        value: _streamManager,
        child: Chat(
          chatController: _chatController,
          crossCache: _crossCache,
          currentUserId: _currentUser.id,
          theme: ChatTheme.fromThemeData(theme),
          onMessageSend: _handleMessageSend,
          onAttachmentTap: _handleAttachmentTap,
          resolveUser: (id) => Future.value(switch (id) {
            'me' => _currentUser,
            'agent' => _agent,
            _ => null,
          }),
          builders: Builders(
            chatAnimatedListBuilder: (context, itemBuilder) {
              return Padding(
                padding: EdgeInsets.only(bottom: 50),
                child: ChatAnimatedList(scrollController: _scrollController, itemBuilder: itemBuilder),
              );
            },
            imageMessageBuilder: (context, message, index, {required bool isSentByMe, MessageGroupStatus? groupStatus}) =>
                FlyerChatImageMessage(message: message, index: index, showTime: false, showStatus: false),
            textMessageBuilder: (context, message, index, {required bool isSentByMe, MessageGroupStatus? groupStatus}) => FlyerChatTextMessage(
              message: message,
              index: index,
              showTime: false,
              showStatus: false,
              receivedBackgroundColor: Colors.transparent,
              padding: message.authorId == _agent.id ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
            textStreamMessageBuilder: (context, message, index, {required bool isSentByMe, MessageGroupStatus? groupStatus}) {
              final streamState = context.watch<GeminiStreamManager>().getState(message.streamId);
              return FlyerChatTextStreamMessage(
                message: message,
                index: index,
                streamState: streamState,
                chunkAnimationDuration: _kChunkAnimationDuration,
                showTime: false,
                showStatus: false,
                receivedBackgroundColor: Colors.transparent,
                padding: message.authorId == _agent.id ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              );
            },
            composerBuilder: (context) => _Composer(isStreaming: _isStreaming, onStop: _stopCurrentStream),
          ),
        ),
      ),
    );
  }

  // ---------------- Attachments ----------------
  void _handleAttachmentTap() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;

    await _crossCache.downloadAndSave(image.path);
    await _chatController.insertMessage(ImageMessage(id: _uuid.v4(), authorId: _currentUser.id, createdAt: DateTime.now().toUtc(), source: image.path));

    final bytes = await _crossCache.get(image.path);
    try {
      final content = Content.data('image/jpeg', bytes);
      final streamId = _uuid.v4();
      _currentStreamId = streamId;

      _currentStreamSubscription = _chatSession
          .sendMessageStream(content)
          .listen(
            (chunk) {
              // Handle streaming chunks if needed
            },
            onDone: () {
              _currentStreamSubscription = null;
              _currentStreamId = null;
            },
            onError: (error) {
              _handleStreamError(streamId, error, null);
            },
          );
    } catch (error) {
      _handleStreamError(_currentStreamId ?? '', error, null);
    }
  }
}

// ---------------- Composer ----------------
class _Composer extends StatefulWidget {
  final bool isStreaming;
  final VoidCallback? onStop;

  const _Composer({this.isStreaming = false, this.onStop});

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _key = GlobalKey();
  late final TextEditingController _textController;
  late final FocusNode _focusNode;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController();
    _focusNode = FocusNode();
    _focusNode.onKeyEvent = _handleKeyEvent;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomSafeArea = MediaQuery.of(context).padding.bottom;
    final onAttachmentTap = context.read<OnAttachmentTapCallback?>();
    //final theme = Theme.of(context);
    final theme = context.select(
      (ChatTheme t) => (bodyMedium: t.typography.bodyMedium, onSurface: t.colors.onSurface, surfaceContainerHigh: t.colors.surfaceContainerHigh, surfaceContainerLow: t.colors.surfaceContainerLow),
    );

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: ClipRect(
        child: Container(
          key: _key,
          color: theme.surfaceContainerLow,
          padding: EdgeInsets.only(bottom: 8, left: 8, right: 8, top: 8),
          child: Row(
            children: [
              if (onAttachmentTap != null) IconButton(icon: const Icon(Icons.attachment), onPressed: onAttachmentTap, color: theme.onSurface.withOpacity(0.6)),
              Expanded(
                child: TextField(
                  controller: _textController,
                  focusNode: _focusNode,
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.newline,
                  autocorrect: true,
                  autofocus: false,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: 'Type a message',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                    filled: true,
                    fillColor: theme.surfaceContainerHigh.withOpacity(0.3),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                  style: theme.bodyMedium.copyWith(color: theme.onSurface),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: widget.isStreaming ? const Icon(Icons.stop_circle) : const Icon(Icons.send),
                onPressed: widget.isStreaming ? widget.onStop : () => _handleSubmitted(_textController.text),
                color: theme.onSurface.withOpacity(0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _handleSubmitted(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _isSending) return;

    _isSending = true;
    context.read<OnMessageSendCallback?>()?.call(trimmed);
    _textController.clear();

    WidgetsBinding.instance.addPostFrameCallback((_) => _isSending = false);
  }
}
