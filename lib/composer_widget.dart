import 'package:flutter/material.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart' hide InMemoryChatController;
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:provider/provider.dart';

class ComposerWidget extends StatefulWidget {
  final bool isStreaming;
  final VoidCallback? onStop;

  const ComposerWidget({super.key, this.isStreaming = false, this.onStop});

  @override
  State<ComposerWidget> createState() => ComposerWidgetState();
}

class ComposerWidgetState extends State<ComposerWidget> {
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
