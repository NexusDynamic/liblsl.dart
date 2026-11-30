import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../p2p/invite_codec.dart';
import '../p2p/p2p_room.dart';
import 'widgets/code_box.dart';

/// Where an invite link points when this app is not itself a web page: the
/// hosted copy, which a guest can open in any browser.
const String hostedChatUrl = 'https://nexusdynamic.org/liblsl.dart/chat/';

/// The host's side of a serverless room: make invites, paste answers.
///
/// One invite admits one guest, because it carries the offer for one peer
/// connection. Several can be outstanding at once.
class InvitePage extends StatefulWidget {
  const InvitePage({required this.host, super.key});

  final P2pHost host;

  @override
  State<InvitePage> createState() => _InvitePageState();
}

class _InvitePageState extends State<InvitePage> {
  bool _creating = false;
  String? _error;

  Future<void> _newInvite() async {
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      await widget.host.createInvite();
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _creating = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Invite people')),
      body: ValueListenableBuilder<List<PendingInvite>>(
        valueListenable: widget.host.invites,
        builder: (context, invites, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Each invite lets one person in. Send them the link, then paste '
              'the answer code they send back. Anyone holding an invite and '
              'whose answer you accept is a full member of the room.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _creating ? null : _newInvite,
              icon: _creating
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.person_add),
              label: Text(_creating ? 'Preparing invite…' : 'New invite'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            for (final invite in invites.reversed) ...[
              const SizedBox(height: 16),
              _InviteCard(host: widget.host, invite: invite),
            ],
          ],
        ),
      ),
    );
  }
}

class _InviteCard extends StatefulWidget {
  const _InviteCard({required this.host, required this.invite});

  final P2pHost host;
  final PendingInvite invite;

  @override
  State<_InviteCard> createState() => _InviteCardState();
}

class _InviteCardState extends State<_InviteCard> {
  final _answerController = TextEditingController();
  String? _answerError;

  @override
  void dispose() {
    _answerController.dispose();
    super.dispose();
  }

  String get _link => inviteLink(
    kIsWeb ? Uri.base : Uri.parse(hostedChatUrl),
    widget.invite.code,
  ).toString();

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _link));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Invite link copied')));
  }

  void _accept() {
    try {
      widget.host.acceptAnswer(widget.invite, _answerController.text);
      setState(() => _answerError = null);
    } on FormatException catch (e) {
      setState(() => _answerError = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ValueListenableBuilder<InviteStatus>(
          valueListenable: widget.invite.status,
          builder: (context, status, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Invite ${widget.invite.id + 1}',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
              ...switch (status) {
                InviteStatus.awaitingAnswer => [
                  CodeBox(code: _link),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _copyLink,
                    icon: const Icon(Icons.link),
                    label: const Text('Copy invite link'),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _answerController,
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: 'Their answer code',
                      border: const OutlineInputBorder(),
                      errorText: _answerError,
                    ),
                    onSubmitted: (_) => _accept(),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _accept,
                    child: const Text('Let them in'),
                  ),
                ],
                InviteStatus.connecting => [
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  const Text('Connecting…'),
                ],
                InviteStatus.connected => [
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      const Text('Connected — they are joining the room.'),
                    ],
                  ),
                ],
                InviteStatus.failed => [
                  Text(
                    widget.invite.error ?? 'The connection failed.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'This invite is used up. Make a new one to try again.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              },
            ],
          ),
        ),
      ),
    );
  }
}
