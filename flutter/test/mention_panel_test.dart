import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/features/chat/mentions/mention_models.dart';
import 'package:dhira/features/chat/mentions/mention_panel.dart';
import 'package:dhira/widgets/composer.dart';

void main() {
  const items = <MentionItem>[
    MentionItem(
      type: MentionType.skill,
      source: 'skill',
      id: 's1',
      label: 'Quantitative Analysis',
      subtitle: 'Build revenue models',
      ref: 'skill:s1',
      category: 'Analysis',
      status: 'active',
      provider: '',
      insertText: '@Quantitative Analysis',
    ),
    MentionItem(
      type: MentionType.agent,
      source: 'agent',
      id: 'a1',
      label: 'Launch Planner',
      subtitle: 'Plans launches',
      ref: 'agent:a1',
      category: 'Agent',
      status: 'active',
      provider: '',
      insertText: '@Launch Planner',
    ),
    MentionItem(
      type: MentionType.connector,
      source: 'managed_mcp',
      id: 'm1',
      label: 'Colab Sandbox',
      subtitle: 'Run Python',
      ref: 'managed:google_colab:m1',
      category: 'Universal MCP',
      status: 'active',
      provider: 'google_colab',
      insertText: '@Colab Sandbox',
    ),
  ];

  testWidgets('mention panel groups items and filters by type', (tester) async {
    MentionType? filter;
    MentionItem? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => MentionAutocompletePanel(
            items: filter == null ? items : items.where((i) => i.type == filter).toList(),
            query: '',
            loading: false,
            error: null,
            selectedIndex: 0,
            filter: filter,
            selectedKeys: const <String>{},
            onFilterChanged: (value) => setState(() => filter = value),
            onSelect: (item) => selected = item,
            onClose: () {},
            onRetry: () {},
          ),
        ),
      ),
    ));

    expect(find.text('Skills'), findsWidgets);
    expect(find.text('Agents'), findsWidgets);
    expect(find.text('Connectors'), findsWidgets);
    expect(find.text('Quantitative Analysis'), findsOneWidget);
    expect(find.text('Launch Planner'), findsOneWidget);
    expect(find.text('Colab Sandbox'), findsOneWidget);

    await tester.tap(find.text('Agents').first);
    await tester.pump();
    expect(find.text('Quantitative Analysis'), findsNothing);
    expect(find.text('Launch Planner'), findsOneWidget);
    expect(find.text('Colab Sandbox'), findsNothing);

    await tester.tap(find.text('Launch Planner'));
    expect(selected?.key, 'agent:a1');
  });

  testWidgets('composer renders and removes mention chips', (tester) async {
    final controller = TextEditingController(text: '@Qua');
    MentionChip? removed;
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Composer(
          controller: controller,
          onSend: () {},
          onAddContext: () {},
          mentionChips: [MentionChip.fromItem(items.first)],
          onRemoveMention: (chip) => removed = chip,
        ),
      ),
    ));

    expect(find.text('@Quantitative Analysis'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pump();
    expect(removed?.key, 'skill:s1');
  });
}
