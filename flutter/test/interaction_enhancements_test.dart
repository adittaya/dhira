import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/features/chat/dynamic_ui/widgets/upload_support.dart';
import 'package:dhira/features/chat/rich/content_blocks.dart';
import 'package:dhira/models/models.dart';
import 'package:dhira/widgets/messaging.dart';
import 'package:dhira/widgets/run_activity_timeline.dart';

void main() {
  testWidgets('activity timeline compact by default and expands with statuses', (tester) async {
    final entries = <RunActivityEntry>[
      const RunActivityEntry(id: 'run', label: 'Working on your request', status: RunActivityStatus.running),
      const RunActivityEntry(id: 'tool', label: 'Using Python', status: RunActivityStatus.completed, kind: 'tool'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RunActivityTimeline(entries: entries, active: true),
      ),
    ));

    expect(find.text('Using Python'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
    expect(find.text('2'), findsOneWidget);
    await tester.tap(find.byType(InkWell).first);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
  });

  testWidgets('prompt block expands and copies', (tester) async {
    final copied = <String>[];
    tester.testTextInput.register();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    final longPrompt = List.generate(20, (i) => 'Line ${i + 1}').join('\n');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PromptBlock(content: longPrompt)),
    ));

    expect(find.text('Show full prompt'), findsOneWidget);
    expect(find.textContaining('Line 1\nLine 2'), findsOneWidget);
    expect(find.textContaining('Line 20'), findsNothing);
    await tester.tap(find.text('Show full prompt'));
    await tester.pump();
    expect(find.textContaining('Line 20'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied.single, longPrompt);
    expect(find.text('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('message bubbles expose edit and regenerate actions', (tester) async {
    var edited = false;
    var regenerated = false;
    final user = ChatMessage(id: 'u1', chatId: 'c1', role: 'user', content: 'Hello');
    final assistant = ChatMessage(id: 'a1', chatId: 'c1', role: 'assistant', content: 'Hi there');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            UserMessageBubble(message: user, onEdit: () => edited = true),
            AssistantMessageBlock(
              message: assistant,
              onMore: () {},
              onRegenerate: () => regenerated = true,
              isLatest: true,
            ),
          ],
        ),
      ),
    ));

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.tap(find.byIcon(Icons.refresh));
    expect(edited, isTrue);
    expect(regenerated, isTrue);
  });

  testWidgets('AssistantMessageBlock toggles thumbs feedback and renders ContextSheet attachments', (tester) async {
    String? feedback;
    final assistant = ChatMessage(
      id: 'a2',
      chatId: 'c1',
      role: 'assistant',
      content: '**Summary**\n- Item one',
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            children: [
              AssistantMessageBlock(
                message: assistant,
                onMore: () {},
                onFeedback: (value) => feedback = value,
              ),
              ContextSheet(
                attachedFiles: [
                  StagedFile(
                    name: 'brief.pdf',
                    mimeType: 'application/pdf',
                    size: 1024,
                  ),
                ],
                contextLabels: const ['Q4 Launch'],
                onAction: (_) {},
              ),
              ChatSettingsSheet(onAction: (_) {}),
            ],
          ),
        ),
      ),
    ));

    await tester.tap(find.byTooltip('Good response'));
    await tester.pump();
    expect(feedback, 'up');
    expect(find.byIcon(Icons.thumb_up_alt), findsOneWidget);

    await tester.tap(find.byTooltip('Good response'));
    await tester.pump();
    expect(feedback, isNull);
    expect(find.byIcon(Icons.thumb_up_off_alt), findsOneWidget);

    expect(find.text('brief.pdf'), findsOneWidget);
    expect(find.text('Q4 Launch'), findsOneWidget);
    expect(find.text('Free daily chat allowance'), findsNothing);
    expect(find.text('5 left'), findsNothing);
  });
}
