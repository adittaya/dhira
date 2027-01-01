import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/models/models.dart';
import 'package:dhira/widgets/composer.dart';
import 'package:dhira/widgets/messaging.dart';
import 'package:dhira/widgets/send_stop_button.dart';

bool _hasContainerBorder(Widget widget) {
  if (widget is! Container) return false;
  final decoration = widget.decoration;
  return decoration is BoxDecoration && decoration.border != null;
}

void main() {
  testWidgets('wide Composer uses looping stop button as the only stop control', (tester) async {
    final controller = TextEditingController();
    var sent = 0;
    var stopped = 0;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Composer(
          controller: controller,
          onSend: () => sent++,
          onAddContext: () {},
          sending: true,
          canStop: true,
          onStop: () => stopped++,
        ),
      ),
    ));
    expect(find.byTooltip('Stop generating'), findsOneWidget);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byWidgetPredicate(_hasContainerBorder), findsNothing);
    await tester.tap(find.byTooltip('Stop generating'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(stopped, 1);
    expect(sent, 0);
  });

  testWidgets('mobile MessagingComposer and suggestion chips are borderless with stop in send button', (tester) async {
    final controller = TextEditingController(text: 'Plan the launch');
    var sent = 0;
    var stopped = 0;
    String? chosen;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            SuggestionChips(
              suggestions: const ['Summarize this conversation', 'Show a checklist'],
              onTap: (value) => chosen = value,
            ),
            MessagingComposer(
              controller: controller,
              onSend: () => sent++,
              onToggleMenu: () {},
              onChanged: (_) {},
              sending: true,
              canStop: true,
              onStop: () => stopped++,
            ),
            UserMessageBubble(message: ChatMessage(
              id: 'm1', chatId: 'c1', role: 'user', content: 'Plan the launch',
            )),
          ],
        ),
      ),
    ));
    expect(find.byTooltip('Stop generating'), findsOneWidget);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byWidgetPredicate(_hasContainerBorder), findsNothing);
    expect(find.text('Summarize this conversation'), findsOneWidget);
    expect(find.text('Show a checklist'), findsOneWidget);
    await tester.tap(find.text('Show a checklist'));
    expect(chosen, 'Show a checklist');
    await tester.tap(find.byTooltip('Stop generating'));
    expect(stopped, 1);
    expect(sent, 0);
  });

  testWidgets('SendStopButton loops while sending without stopping', (tester) async {
    final controller = TextEditingController();
    var sent = 0;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SendStopButton(
          onSend: () => sent++,
          enabled: true,
          sending: true,
        ),
      ),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Send message'), findsOneWidget);
    await tester.tap(find.byTooltip('Send message'));
    expect(sent, 0);
  });
}
