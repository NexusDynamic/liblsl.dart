import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../chat/chat_session.dart';
import '../p2p/invite_codec.dart';
import '../p2p/p2p_room.dart';
import 'widgets/code_box.dart';

/// A guest's side of a serverless invite: make the answer code, wait for the
/// host to paste it, then join.
///
/// Pops with the joined session and its guest connection, or with null if
/// the user backs out or it fails and they give up.
class AnswerPage extends StatefulWidget {
  const AnswerPage({
    required this.invite,
    required this.displayName,
    required this.stunServers,
    this.turn,
    super.key,
  });

  final RoomInvite invite;
  final String displayName;
  final List<String> stunServers;
  final TurnServer? turn;

  @override
  State<AnswerPage> createState() => _AnswerPageState();
}

enum _Stage { preparing, waiting, joining, failed }

class _AnswerPageState extends State<AnswerPage> {
  late final P2pGuest _guest = P2pGuest(
    widget.invite,
    stunServers: widget.stunServers,
    turn: widget.turn,
  );
  _Stage _stage = _Stage.preparing;
  String? _answer;
  String? _error;
  bool _handedOff = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    if (!_handedOff) _guest.close();
    super.dispose();
  }

  Future<void> _run() async {
    try {
      final answer = await _guest.answer();
      if (!mounted) return;
      setState(() {
        _answer = answer;
        _stage = _Stage.waiting;
      });
      await _guest.opened;
      if (!mounted) return;
      setState(() => _stage = _Stage.joining);

      final session = ChatSession(
        displayName: widget.displayName,
        roomName: widget.invite.room,
        transportConfig: _guest.transportConfig,
      );
      final joined = await session.connect();
      if (!mounted) {
        session.dispose();
        return;
      }
      if (!joined) {
        session.dispose();
        _fail(session.failureReason ?? 'Could not join the room.');
        return;
      }
      _handedOff = true;
      Navigator.of(context).pop((session, _guest));
    } catch (e) {
      _fail(e is P2pException ? e.message : '$e');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _error = message;
    });
  }

  Future<void> _copy() async {
    final answer = _answer;
    if (answer == null) return;
    await Clipboard.setData(ClipboardData(text: answer));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Answer code copied')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Scaffold(
      appBar: AppBar(title: Text('Joining ${widget.invite.room}')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: switch (_stage) {
                _Stage.preparing => [
                  const Center(child: CircularProgressIndicator()),
                  const SizedBox(height: 16),
                  Text(
                    'Preparing your answer code…',
                    textAlign: TextAlign.center,
                    style: muted,
                  ),
                ],
                _Stage.waiting => [
                  Text(
                    'Send this answer code back to whoever invited you',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Use the same app you got the invite through. You join as '
                    'soon as they paste it. Keep this page open until then.',
                    style: muted,
                  ),
                  const SizedBox(height: 16),
                  CodeBox(code: _answer!),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _copy,
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy answer code'),
                  ),
                  const SizedBox(height: 24),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  Text('Waiting for the host…', style: muted),
                  const SizedBox(height: 16),
                  Text(
                    'There is no time limit on this page. If the host pastes '
                    'your code and their page says the connection failed, '
                    'this page cannot tell: go back and ask for a new invite.',
                    style: muted,
                  ),
                ],
                _Stage.joining => [
                  const Center(child: CircularProgressIndicator()),
                  const SizedBox(height: 16),
                  Text(
                    'Connected. Joining the room…',
                    textAlign: TextAlign.center,
                    style: muted,
                  ),
                ],
                _Stage.failed => [
                  Text(
                    _error ?? 'Something went wrong.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Back'),
                  ),
                ],
              },
            ),
          ),
        ),
      ),
    );
  }
}
