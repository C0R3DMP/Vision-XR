import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../loop/orion_assistant.dart';

/// Maps the assistant phase to the control bar's state.
OrionState orionStateOf(AssistantPhase p) => switch (p) {
      AssistantPhase.noKey => OrionState.off,
      AssistantPhase.idle => OrionState.idle,
      AssistantPhase.listening => OrionState.listening,
      AssistantPhase.thinking => OrionState.thinking,
      AssistantPhase.acting => OrionState.thinking,
      AssistantPhase.speaking => OrionState.speaking,
    };

/// The assistant's glass panel: the Orion mark with its state, the
/// transcript, the streaming reply, a mic button for push to talk and a
/// text field for typed commands. With no key it says so and offers the way
/// to the key screen (keys are typed on the phone's flat screen, not here).
class AssistantPanel extends StatefulWidget {
  const AssistantPanel({
    super.key,
    required this.assistant,
    this.width = 420,
    this.height = 360,
    this.onClose,
    this.onOpenSetup,
    this.textController,
    this.hoverKeyPrefix = 'orion',
  });

  final OrionAssistant assistant;
  final double width;

  /// The whole box, window bar included (the shell gives the panel a tight
  /// box of this size).
  final double height;
  final VoidCallback? onClose;

  /// Opens the key screen on the phone (provider, key and model).
  final VoidCallback? onOpenSetup;

  /// The command field's controller. Pass one shared instance when the panel
  /// is built once per eye, so both copies show the same typed text.
  final TextEditingController? textController;

  /// Shares the hover of the panel's controls between the two eye copies.
  final Object? hoverKeyPrefix;

  @override
  State<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends State<AssistantPanel> {
  TextEditingController? _ownText;
  TextEditingController get _text => widget.textController ?? (_ownText ??= TextEditingController());
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.assistant.addListener(_changed);
  }

  @override
  void dispose() {
    widget.assistant.removeListener(_changed);
    _ownText?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _send(String v) {
    final t = v.trim();
    if (t.isEmpty) return;
    _text.clear();
    widget.assistant.handleCommand(t);
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final a = widget.assistant;
    final state = orionStateOf(a.phase);
    return GlassWindow(
      size: Size(widget.width, widget.height - GlassWindow.barExtent),
      title: 'Orion',
      onClose: widget.onClose,
      resizable: false,
      hoverKeyPrefix: widget.hoverKeyPrefix,
      headerTrailing: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Text(
          state.label,
          style: theme.typography.caption.copyWith(
            color: switch (state) {
              OrionState.off => theme.palette.textTertiary,
              OrionState.idle => null,
              _ => OrionBrand.cyan,
            },
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (a.phase == AssistantPhase.noKey) _noKey(theme),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: EdgeInsets.zero,
                children: <Widget>[
                  for (final e in a.transcript) _line(theme, e),
                  ValueListenableBuilder<String>(
                    valueListenable: a.streamingText,
                    builder: (context, v, _) =>
                        v.isEmpty ? const SizedBox.shrink() : _bubble(theme, v, orion: true, dim: true),
                  ),
                  ValueListenableBuilder<String>(
                    valueListenable: a.partialSpeech,
                    builder: (context, v, _) =>
                        v.isEmpty ? const SizedBox.shrink() : _bubble(theme, v, orion: false, dim: true),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                HoverTarget(
                  hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/mic',
                  onPressChanged: (pressed) {
                    if (pressed) {
                      a.pttDown();
                    } else {
                      a.pttUp();
                    }
                  },
                  builder: (context, s, _) => HoverAnimator(
                    state: s,
                    builder: (context, raise, press, scale) => Transform.scale(
                      scale: scale,
                      child: ValueListenableBuilder<double>(
                        valueListenable: a.micLevel,
                        builder: (context, level, _) => GlassSurface(
                          shape: const GlassShape.capsule(),
                          raise: raise,
                          press: press,
                          repaintBoundary: false,
                          backdrop: GlassBackdropMode.tintOnly,
                          tint: a.phase == AssistantPhase.listening
                              ? OrionBrand.cyan.withValues(alpha: 0.16 + 0.3 * level)
                              : null,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Center(
                              child: GlassIcon(
                                a.phase == AssistantPhase.listening ? GlassIcons.mic : GlassIcons.mic,
                                size: 20,
                                color: a.phase == AssistantPhase.listening ? OrionBrand.cyan : theme.palette.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: GlassTextField(
                    controller: _text,
                    placeholder: 'Ask Orion or hold the mic',
                    onSubmitted: _send,
                    trailing: GlassIconButton(
                      icon: GlassIcons.send,
                      size: 30,
                      hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/send',
                      onPressed: () => _send(_text.text),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _noKey(GlassThemeData theme) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: GlassSurface(
          shape: GlassShape(theme.radii.card),
          backdrop: GlassBackdropMode.tintOnly,
          tint: OrionBrand.cyan.withValues(alpha: 0.06),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('No API key', style: theme.typography.windowTitle),
              const SizedBox(height: 4),
              Text(
                'Orion needs a language model key to think. Add it on the phone screen. Windows, hands and the keyboard work without it.',
                style: theme.typography.caption,
              ),
              if (widget.onOpenSetup != null) ...<Widget>[
                const SizedBox(height: 8),
                GlassButton(
                  label: 'Add keys',
                  height: 38,
                  hoverKey: widget.hoverKeyPrefix == null ? null : '${widget.hoverKeyPrefix}/setup',
                  onPressed: widget.onOpenSetup,
                ),
              ],
            ],
          ),
        ),
      );

  Widget _line(GlassThemeData theme, TranscriptEntry e) => switch (e.kind) {
        TranscriptKind.user => _bubble(theme, e.text, orion: false),
        TranscriptKind.orion => _bubble(theme, e.text, orion: true),
        TranscriptKind.action => Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: <Widget>[
                const OrionMark(size: 12, glow: false),
                const SizedBox(width: 6),
                Expanded(child: Text(e.text, style: theme.typography.caption)),
              ],
            ),
          ),
        TranscriptKind.error => Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(e.text, style: theme.typography.caption.copyWith(color: const Color(0xFFE8A0A0))),
          ),
      };

  Widget _bubble(GlassThemeData theme, String text, {required bool orion, bool dim = false}) => Align(
        alignment: orion ? Alignment.centerLeft : Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.width * 0.78),
            child: GlassSurface(
              shape: GlassShape(theme.radii.card * 0.8),
              backdrop: GlassBackdropMode.tintOnly,
              specular: orion,
              repaintBoundary: false,
              tint: orion ? null : OrionBrand.cyan.withValues(alpha: 0.1),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                text,
                style: theme.typography.body.copyWith(color: dim ? theme.palette.textSecondary : null),
              ),
            ),
          ),
        ),
      );
}
