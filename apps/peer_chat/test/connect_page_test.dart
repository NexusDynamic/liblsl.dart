/// The connect screen's one piece of real logic: which ICE servers a direct
/// session is given, and what it refuses to be given.
///
/// Worth a test because the field is the difference between a session that
/// crosses a NAT and one that quietly gathers no usable candidates, and
/// because the TURN rule is a design decision rather than a typo guard.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peer_chat/src/ui/connect_page.dart';

void main() {
  const stunLabel = 'STUN servers (optional)';

  /// Pumps the page with the direct transport selected.
  Future<void> pumpDirect(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: ConnectPage()));
    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
  }

  testWidgets('the STUN field belongs to the direct transport alone', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ConnectPage()));
    // Relay goes through the hub, so ICE servers would mean nothing.
    expect(find.text(stunLabel), findsNothing);

    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
    expect(find.text(stunLabel), findsOneWidget);
  });

  testWidgets('empty is valid — that is the LAN case', (tester) async {
    await pumpDirect(tester);
    await tester.enterText(find.widgetWithText(TextFormField, stunLabel), '');
    await tester.ensureVisible(find.text('Join room'));
    await tester.tap(find.text('Join room'));
    await tester.pump();

    expect(find.textContaining('stun:'), findsNothing);
  });

  testWidgets(
    'TURN is refused, because it puts a relay back on the data path',
    (tester) async {
      await pumpDirect(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, stunLabel),
        'turn:turn.example.com:3478',
      );
      await tester.ensureVisible(find.text('Join room'));
      await tester.tap(find.text('Join room'));
      await tester.pump();

      expect(
        find.text('TURN relays the data — use Relay mode instead'),
        findsOneWidget,
      );
    },
  );

  testWidgets('anything that is not a STUN URL is refused', (tester) async {
    await pumpDirect(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, stunLabel),
      'stun.l.google.com:19302',
    );
    await tester.ensureVisible(find.text('Join room'));
    await tester.tap(find.text('Join room'));
    await tester.pump();

    expect(find.textContaining('Must start with stun:'), findsOneWidget);
  });

  testWidgets('the globe button fills in a usable server', (tester) async {
    await pumpDirect(tester);
    await tester.ensureVisible(find.byIcon(Icons.public));
    await tester.tap(find.byIcon(Icons.public));
    await tester.pumpAndSettle();

    expect(find.text('stun:stun.l.google.com:19302'), findsOneWidget);
  });

  group('serverless TURN', () {
    Future<void> pumpServerless(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: ConnectPage()));
      await tester.tap(find.text('Serverless'));
      await tester.pumpAndSettle();
    }

    Future<void> submit(WidgetTester tester) async {
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Display name'),
        'ana',
      );
      await tester.ensureVisible(find.text('Host a new room'));
      await tester.tap(find.text('Host a new room'));
      await tester.pump();
    }

    testWidgets('is off by default, and warns as soon as it is on', (
      tester,
    ) async {
      await pumpServerless(tester);
      expect(find.text('TURN server'), findsNothing);
      expect(find.textContaining('pass through that server'), findsNothing);

      await tester.ensureVisible(find.text('Use a TURN relay'));
      await tester.tap(find.text('Use a TURN relay'));
      await tester.pumpAndSettle();
      expect(find.text('TURN server'), findsOneWidget);
      expect(find.textContaining('pass through that server'), findsOneWidget);
      expect(find.textContaining('end-to-end encrypted'), findsOneWidget);
    });

    testWidgets('wants a turn: URL in its own field', (tester) async {
      await pumpServerless(tester);
      await tester.ensureVisible(find.text('Use a TURN relay'));
      await tester.tap(find.text('Use a TURN relay'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'TURN server'),
        'stun:stun.l.google.com:19302',
      );
      await submit(tester);
      expect(find.text('Must start with turn: or turns:'), findsOneWidget);
    });

    testWidgets('in the STUN field, points at the relay field', (tester) async {
      await pumpServerless(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'STUN servers'),
        'turn:turn.example.com:3478',
      );
      await submit(tester);
      expect(find.text('TURN goes in the relay field below'), findsOneWidget);
    });
  });
}
