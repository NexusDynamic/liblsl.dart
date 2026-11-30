import 'package:material_ui/material_ui.dart';
import 'package:peer_coordinator/websocket.dart';
// Re-exports peer_coordinator itself, so `ITransportConfig` comes from here
// too and there is nothing to import twice.
import 'package:webrtc_coordinator_flutter/webrtc_coordinator_flutter.dart';

import '../chat/chat_session.dart';
import '../p2p/invite_codec.dart';
import '../p2p/p2p_room.dart';
import 'answer_page.dart';
import 'chat_page.dart';

/// Offer only [_Transport.serverless]. Set for the copy hosted on GitHub
/// Pages, which has no hub to point anyone at:
/// `--dart-define=CHAT_SERVERLESS_ONLY=true`.
const bool serverlessOnly = bool.fromEnvironment('CHAT_SERVERLESS_ONLY');

/// How messages actually travel between peers.
///
/// The first two need a hub — discovery and election run through it either
/// way, and [_Transport.direct] additionally uses it to carry the WebRTC offers
/// and answers, because two peers that have never met cannot exchange an offer
/// over the connection the offer is for. [_Transport.serverless] has no hub
/// process at all: the host's own page is the hub, and people carry the offers
/// and answers by hand, as invite links and answer codes.
enum _Transport {
  /// Every message goes to the hub and back out: two hops, always reliable and
  /// ordered.
  relay('Relay', 'Messages go via the hub — two hops, works anywhere'),

  /// Messages go straight to the peer over a data channel; the hub sees only
  /// signalling. One hop, and the only mode that could offer unreliable
  /// delivery for a latency-critical stream.
  direct(
    'Direct',
    'Peer-to-peer data channels — one hop, needs reachable peers',
  ),

  /// No server at all. The host's page runs the hub; each guest reaches it
  /// over a data channel set up with an invite link and an answer code.
  serverless(
    'Serverless',
    'No server at all: the host\'s page is the hub, and guests connect to it '
        'directly with an invite link',
  );

  const _Transport(this.label, this.blurb);

  final String label;
  final String blurb;
}

/// Collects everything needed to build a [ChatSession], then joins.
///
/// On a hub, the user says whether they are starting the room or joining it
/// ([ChatRole.host] or [ChatRole.guest]) rather than leaving it to an
/// election. An election works without that agreement, but the first node in
/// has to wait out discovery's whole timeout to learn that nobody else is
/// there. Failures land inline rather than in a dialog.
class ConnectPage extends StatefulWidget {
  const ConnectPage({this.initialInvite, super.key});

  /// An invite code the page was opened with, which selects serverless mode
  /// and fills in the invite.
  final String? initialInvite;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _hubController = TextEditingController(text: 'ws://127.0.0.1:8080');
  final _roomController = TextEditingController(text: 'lounge');

  /// The hub's session name and shared secret.
  ///
  /// Both are set when the hub starts, and everyone joining needs the same
  /// pair. The secret is the whole access boundary — it is never sent over the
  /// wire (it is an HMAC key), but anyone holding it is a full member of the
  /// session, so it is shared like a door key, not like a username.
  final _sessionController = TextEditingController(text: 'lounge-session');
  final _secretController = TextEditingController();

  /// STUN servers for the direct transport, whitespace or comma separated.
  ///
  /// Empty by default, and that is the interesting default: with no ICE
  /// servers the only candidates are host candidates, so a direct connection
  /// on a LAN involves no third party at all. A STUN server is what makes the
  /// same session work across NATs, and it still only reflects an address —
  /// the data never touches it.
  final _stunController = TextEditingController();

  /// STUN servers for serverless rooms. Filled in by default, unlike
  /// [_stunController]: a serverless room is mostly used across the internet,
  /// where without STUN two peers behind NATs never find each other.
  final _p2pStunController = TextEditingController(
    text: defaultStunServers.join(', '),
  );

  /// An optional TURN relay for serverless rooms. Off by default: see
  /// [_turnWarning] for what turning it on gives away.
  bool _useTurn = false;
  final _turnUrlController = TextEditingController();
  final _turnUserController = TextEditingController();
  final _turnPasswordController = TextEditingController();

  /// The relay the form describes, or null when it is off.
  TurnServer? get _turn => _useTurn
      ? TurnServer(
          url: _turnUrlController.text.trim(),
          username: _turnUserController.text.trim(),
          credential: _turnPasswordController.text,
        )
      : null;

  /// A serverless invite, as the link or the bare code. Empty means host.
  late final _inviteController = TextEditingController(
    text: widget.initialInvite ?? '',
  );

  late _Transport _transport = serverlessOnly || widget.initialInvite != null
      ? _Transport.serverless
      : _Transport.relay;

  /// On a hub: start the room (coordinate) or join it (never coordinate).
  ///
  /// Join is the default because it is the safe mistake: joining a room
  /// nobody has started fails and says so, whereas two people both starting
  /// one would each get a room of their own under the same name.
  bool _startRoom = false;
  bool _connecting = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _hubController.dispose();
    _roomController.dispose();
    _sessionController.dispose();
    _secretController.dispose();
    _stunController.dispose();
    _p2pStunController.dispose();
    _inviteController.dispose();
    _turnUrlController.dispose();
    _turnUserController.dispose();
    _turnPasswordController.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_transport == _Transport.serverless) {
      return _inviteController.text.trim().isEmpty ? _host() : _joinInvite();
    }
    setState(() {
      _connecting = true;
      _error = null;
    });

    final session = ChatSession(
      displayName: _nameController.text.trim(),
      roomName: _roomController.text.trim(),
      transportConfig: _transportConfig(Uri.parse(_hubController.text.trim())),
      role: _startRoom ? ChatRole.host : ChatRole.guest,
    );

    final joined = await session.connect();
    if (!mounted) {
      session.dispose();
      return;
    }
    if (!joined) {
      setState(() {
        _connecting = false;
        _error = session.failureReason ?? 'Could not reach the hub.';
      });
      session.dispose();
      return;
    }

    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => ChatPage(session: session)));
    session.dispose();
    if (mounted) setState(() => _connecting = false);
  }

  /// Opens a serverless room with this node as its host and hub.
  ///
  /// Joins before anyone is invited, as the coordinator without an election —
  /// the host has to be, since the room is its page, and an election with
  /// nobody to find would only wait out its timeout to learn that.
  Future<void> _host() async {
    setState(() {
      _connecting = true;
      _error = null;
    });
    final host = P2pHost(
      room: _roomController.text.trim(),
      stunServers: _splitServers(_p2pStunController.text).toList(),
      turn: _turn,
    );
    final session = ChatSession(
      displayName: _nameController.text.trim(),
      roomName: host.room,
      transportConfig: host.transportConfig,
      role: ChatRole.host,
    );
    final joined = await session.connect();
    if (!mounted || !joined) {
      if (mounted) {
        setState(() {
          _connecting = false;
          _error = session.failureReason ?? 'Could not open the room.';
        });
      }
      session.dispose();
      await host.close();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatPage(session: session, host: host),
      ),
    );
    session.dispose();
    await host.close();
    if (mounted) setState(() => _connecting = false);
  }

  /// Joins a serverless room from an invite: makes the answer code, waits for
  /// the host to accept it, then joins.
  Future<void> _joinInvite() async {
    final RoomInvite invite;
    try {
      invite = RoomInvite.decode(_inviteController.text);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    setState(() {
      _connecting = true;
      _error = null;
    });
    final joined = await Navigator.of(context).push<(ChatSession, P2pGuest)>(
      MaterialPageRoute(
        builder: (_) => AnswerPage(
          invite: invite,
          displayName: _nameController.text.trim(),
          stunServers: _splitServers(_p2pStunController.text).toList(),
          turn: _turn,
        ),
      ),
    );
    if (!mounted) {
      joined?.$1.dispose();
      await joined?.$2.close();
      return;
    }
    if (joined != null) {
      final (session, guest) = joined;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => ChatPage(session: session)),
      );
      session.dispose();
      await guest.close();
    }
    if (mounted) setState(() => _connecting = false);
  }

  /// The only line in this app that differs between the hub transports.
  ///
  /// `ChatSession` takes an `ITransportConfig` and never asks which one it got
  /// — the whole point of the abstraction — so switching medium changes
  /// nothing else here.
  ITransportConfig _transportConfig(Uri hubUri) => switch (_transport) {
    _Transport.serverless => throw StateError('Built by P2pHost/P2pGuest'),
    _Transport.relay => WebSocketTransportConfig(
      hubUri: hubUri,
      credentials: _credentials(),
    ),
    _Transport.direct => RtcTransportConfig(
      hubUri: hubUri,
      // Needed on this transport too: the hub never carries the data, but it
      // does carry discovery and the offer/answer exchange that sets the
      // direct connection up.
      credentials: _credentials(),
      adapterFactory: flutterWebrtcAdapterFactory,
      iceServers: _iceServers(),
    ),
  };

  HubCredentials _credentials() => HubCredentials(
    session: _sessionController.text.trim(),
    secret: _secretController.text,
  );

  /// The STUN field, in the `{'urls': ...}` form `RtcTransportConfig` wants.
  ///
  /// Empty means host candidates only: no STUN, no TURN, no third party, which
  /// covers devices on one LAN and is the default this example ships with.
  /// Crossing a NAT needs a STUN server, which only tells a peer what its own
  /// public address looks like — the data still goes peer to peer. TURN would
  /// put a relay back on the data path, which is the thing this mode exists to
  /// remove, so [_validateIceServers] turns it away.
  ///
  /// One entry per URL rather than one entry with every URL: the `urls` list on
  /// a single entry means "one server, reachable these ways", which is not what
  /// a list of different servers is.
  List<Map<String, Object?>> _iceServers() => [
    for (final url in _splitServers(_stunController.text)) {'urls': url},
  ];

  /// Splits on commas or whitespace, so a pasted list works however it came.
  static Iterable<String> _splitServers(String value) => value
      .split(RegExp(r'[,\s]+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty);

  /// What the globe button fills in. A well-known public STUN server, so
  /// testing across the internet does not start with finding one.
  static const String _publicStun = 'stun:stun.l.google.com:19302';

  /// Rejects what `RtcTransportConfig` would accept but this mode should not.
  ///
  /// Only reachable while [_Transport.direct] or [_Transport.serverless] is
  /// selected — the field is not in the tree otherwise, so the form never runs
  /// this for a relay session.
  String? _validateIceServers(String? value) {
    final text = value?.trim() ?? '';
    // Empty is the LAN case, and the default: host candidates only.
    if (text.isEmpty) return null;
    for (final url in _splitServers(text)) {
      final scheme = url.split(':').first.toLowerCase();
      if (scheme == 'turn' || scheme == 'turns') {
        // Not a validation technicality: a TURN-relayed connection sends the
        // bytes through someone else's server. In direct mode that makes it
        // peer-to-peer in name only, and Relay mode is the honest way to have
        // a relay. A serverless room can have one, but in its own field, with
        // the warning that goes with it.
        return _transport == _Transport.serverless
            ? 'TURN goes in the relay field below'
            : 'TURN relays the data — use Relay mode instead';
      }
      if (scheme != 'stun' && scheme != 'stuns') {
        return 'Must start with stun: — e.g. $_publicStun';
      }
      if (url.length <= scheme.length + 1) return 'No host after "$scheme:"';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('peer_coordinator chat')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: _nameController,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Display name',
                      helperText: 'Shown to everyone else in the room',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) =>
                        (value?.trim().isEmpty ?? true) ? 'Pick a name' : null,
                  ),
                  const SizedBox(height: 16),
                  if (!serverlessOnly)
                    SegmentedButton<_Transport>(
                      segments: [
                        for (final option in _Transport.values)
                          ButtonSegment(
                            value: option,
                            label: Text(option.label),
                          ),
                      ],
                      selected: {_transport},
                      onSelectionChanged: _connecting
                          ? null
                          : (selection) => setState(() {
                              _transport = selection.first;
                              _error = null;
                            }),
                    ),
                  if (!serverlessOnly) const SizedBox(height: 8),
                  Text(
                    _transport.blurb,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (_transport == _Transport.serverless)
                    ..._serverlessFields()
                  else
                    ..._hubFields(),
                  if (!(_transport == _Transport.serverless && _joining)) ...[
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _roomController,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _connecting ? null : _join(),
                      decoration: InputDecoration(
                        labelText: 'Room',
                        helperText: _transport == _Transport.serverless
                            ? 'A name for your room, shown to guests'
                            : 'Nodes only find each other within a room',
                        border: const OutlineInputBorder(),
                      ),
                      validator: (value) => (value?.trim().isEmpty ?? true)
                          ? 'Pick a room'
                          : null,
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _connecting ? null : _join,
                    child: _connecting
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(switch (_transport) {
                            _Transport.serverless when _joining => 'Join room',
                            _Transport.serverless => 'Host a new room',
                            _ when _startRoom => 'Start room',
                            _ => 'Join room',
                          }),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 32),
                  if (_transport == _Transport.serverless)
                    ..._serverlessNotes(theme)
                  else
                    ..._hubNotes(theme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Whether serverless mode is joining someone's room rather than hosting.
  bool get _joining => _inviteController.text.trim().isNotEmpty;

  List<Widget> _serverlessFields() => [
    const SizedBox(height: 16),
    TextFormField(
      controller: _inviteController,
      textInputAction: TextInputAction.next,
      onChanged: (_) => setState(() => _error = null),
      decoration: const InputDecoration(
        labelText: 'Invite link (to join a room)',
        helperText: 'Leave empty to host a room of your own',
        border: OutlineInputBorder(),
      ),
    ),
    const SizedBox(height: 16),
    TextFormField(
      controller: _p2pStunController,
      textInputAction: TextInputAction.next,
      decoration: const InputDecoration(
        labelText: 'STUN servers',
        helperText: 'Needed across the internet; empty works on one network',
        border: OutlineInputBorder(),
      ),
      validator: _validateIceServers,
    ),
    const SizedBox(height: 8),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Use a TURN relay'),
      subtitle: const Text('Only if a direct connection is impossible'),
      value: _useTurn,
      onChanged: _connecting ? null : (on) => setState(() => _useTurn = on),
    ),
    if (_useTurn) ...[
      _turnWarning(Theme.of(context)),
      const SizedBox(height: 16),
      TextFormField(
        controller: _turnUrlController,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: 'TURN server',
          hintText: 'turn:turn.example.com:3478',
          border: OutlineInputBorder(),
        ),
        validator: _validateTurnUrl,
      ),
      const SizedBox(height: 16),
      TextFormField(
        controller: _turnUserController,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: 'TURN username',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 16),
      TextFormField(
        controller: _turnPasswordController,
        textInputAction: TextInputAction.next,
        obscureText: true,
        decoration: const InputDecoration(
          labelText: 'TURN password',
          border: OutlineInputBorder(),
        ),
      ),
    ],
  ];

  /// What a relay costs, said before anyone relies on it.
  ///
  /// Accurate on both counts, which is why it is worded this way: the content
  /// is end-to-end encrypted (DTLS between the browsers, keys checked against
  /// fingerprints the relay never sees), but the relay necessarily learns the
  /// metadata, since it is the one forwarding the packets.
  Widget _turnWarning(ThemeData theme) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: theme.colorScheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.info_outline,
          size: 20,
          color: theme.colorScheme.onTertiaryContainer,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'This lets you connect through networks that otherwise block it, '
            'but when the relay is used, all of the room\'s messages pass '
            'through that server. They stay end-to-end encrypted, so its '
            'operator cannot read them, but it can see who is talking to '
            'whom, when, and how much. It is only used when no direct route '
            'works.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onTertiaryContainer,
            ),
          ),
        ),
      ],
    ),
  );

  String? _validateTurnUrl(String? value) {
    final url = value?.trim() ?? '';
    if (url.isEmpty) return 'Required while the relay is on';
    final scheme = url.split(':').first.toLowerCase();
    if (scheme != 'turn' && scheme != 'turns') {
      return 'Must start with turn: or turns:';
    }
    if (url.length <= scheme.length + 1) return 'No host after "$scheme:"';
    return null;
  }

  List<Widget> _serverlessNotes(ThemeData theme) {
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return [
      Text('How this works', style: theme.textTheme.labelLarge),
      const SizedBox(height: 8),
      Text(
        'The host\'s page is the room. Each guest connects straight to it '
        'over WebRTC: the host sends an invite link, the guest sends back an '
        'answer code, and that is the whole setup. Messages go guest → host → '
        'everyone, and never through a server.',
        style: muted,
      ),
      const SizedBox(height: 8),
      Text(
        'Nothing is stored. The room exists only while the host\'s page is '
        'open; when the host leaves, it ends for everyone. STUN servers only '
        'tell each device its own public address. Without a TURN relay, some '
        'networks (strict firewalls, some mobile carriers) cannot connect; '
        'either side adding one is enough.',
        style: muted,
      ),
    ];
  }

  List<Widget> _hubFields() => [
    const SizedBox(height: 16),
    SegmentedButton<bool>(
      segments: const [
        ButtonSegment(
          value: false,
          label: Text('Join a room'),
          icon: Icon(Icons.login),
        ),
        ButtonSegment(
          value: true,
          label: Text('Start a room'),
          icon: Icon(Icons.add),
        ),
      ],
      selected: {_startRoom},
      onSelectionChanged: _connecting
          ? null
          : (selection) => setState(() {
              _startRoom = selection.first;
              _error = null;
            }),
    ),
    const SizedBox(height: 4),
    Text(
      _startRoom
          ? 'You host the room; it closes for everyone when you leave. One '
                'person per room starts it.'
          : 'Joins a room someone has already started.',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
    const SizedBox(height: 16),
    TextFormField(
      controller: _hubController,
      textInputAction: TextInputAction.next,
      decoration: const InputDecoration(
        labelText: 'Hub URL',
        helperText: 'Discovery and signalling, on both transports',
        border: OutlineInputBorder(),
      ),
      validator: _validateHubUri,
    ),
    const SizedBox(height: 16),
    TextFormField(
      controller: _sessionController,
      textInputAction: TextInputAction.next,
      decoration: const InputDecoration(
        labelText: 'Session',
        helperText: 'Must match the hub\'s --session',
        border: OutlineInputBorder(),
      ),
      validator: (value) => (value?.trim().isEmpty ?? true) ? 'Required' : null,
    ),
    const SizedBox(height: 16),
    TextFormField(
      controller: _secretController,
      textInputAction: TextInputAction.next,
      obscureText: true,
      autofillHints: const [AutofillHints.password],
      decoration: const InputDecoration(
        labelText: 'Session secret',
        helperText: 'Shared with everyone in the session',
        border: OutlineInputBorder(),
      ),
      validator: (value) => (value?.isEmpty ?? true) ? 'Required' : null,
    ),
    if (_transport == _Transport.direct) ...[
      const SizedBox(height: 16),
      TextFormField(
        controller: _stunController,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: 'STUN servers (optional)',
          helperText: 'Leave empty on a LAN — no third party',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            tooltip: 'Use a public STUN server',
            icon: const Icon(Icons.public),
            onPressed: _connecting
                ? null
                : () => setState(() => _stunController.text = _publicStun),
          ),
        ),
        validator: _validateIceServers,
      ),
    ],
  ];

  List<Widget> _hubNotes(ThemeData theme) => [
    Text('Start a hub first:', style: theme.textTheme.labelLarge),
    const SizedBox(height: 8),
    SelectableText(
      'dart run peer_coordinator:hub \\\n'
      '  --session lounge-session --secret-file ./hub.secret',
      style: theme.textTheme.bodySmall?.copyWith(
        fontFamily: 'monospace',
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
    const SizedBox(height: 8),
    Text(
      'The hub binds loopback by default. To reach it from '
      'another machine, put it behind the reverse proxy in '
      'peer_coordinator/deploy/ and connect to wss:// — do not '
      'expose the hub port directly.',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
  ];

  /// Mirrors what both transport configs will reject, so the user finds out
  /// before a join attempt rather than after one. They agree on the hub URI —
  /// `RtcTransportConfig` needs the same socket for signalling.
  String? _validateHubUri(String? value) {
    final uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null || !uri.hasAuthority) return 'Not a URL';
    if (uri.scheme != 'ws' && uri.scheme != 'wss') {
      return 'Must start with ws:// or wss://';
    }
    return null;
  }
}
