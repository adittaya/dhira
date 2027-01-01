import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/models/models.dart';
import 'package:dhira/widgets/composer.dart';
import 'package:dhira/widgets/messaging.dart';
import 'package:dhira/widgets/model_thinking_controls.dart';

const _models = <ActivatedModel>[
  ActivatedModel(
    id: '1',
    provider: 'gemini',
    providerDisplayName: 'Gemini',
    modelId: 'gemini-2.5-pro',
    displayName: 'Pro',
  ),
  ActivatedModel(
    id: '2',
    provider: 'gemini',
    providerDisplayName: 'Gemini',
    modelId: 'gemini-2.5-flash',
    displayName: 'Flash',
  ),
  ActivatedModel(
    id: '3',
    provider: 'openai',
    providerDisplayName: 'OpenAI',
    modelId: 'gpt-5',
    displayName: 'GPT-5',
  ),
];

void main() {
  testWidgets('ModelSelector groups activated models by provider and reports selection', (tester) async {
    ActivatedModel? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ModelSelector(
          models: _models,
          selectedProvider: 'gemini',
          selectedModel: 'gemini-2.5-pro',
          onChanged: (model) => selected = model,
        ),
      ),
    ));

    expect(find.text('Gemini · gemini-2.5-pro'), findsOneWidget);
    await tester.tap(find.byTooltip('Choose an activated model'));
    await tester.pumpAndSettle();
    expect(find.text('GEMINI'), findsOneWidget);
    expect(find.text('OPENAI'), findsOneWidget);
    expect(find.text('Pro (gemini-2.5-pro)'), findsOneWidget);
    expect(find.text('Flash (gemini-2.5-flash)'), findsOneWidget);
    expect(find.text('GPT-5 (gpt-5)'), findsOneWidget);

    await tester.tap(find.text('GPT-5 (gpt-5)'));
    await tester.pumpAndSettle();
    expect(selected?.provider, 'openai');
    expect(selected?.modelId, 'gpt-5');
  });

  testWidgets('ModelSelector explains when no models are activated', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ModelSelector(
          models: const <ActivatedModel>[],
          selectedProvider: null,
          selectedModel: null,
          onChanged: (_) => fail('should not select'),
        ),
      ),
    ));

    expect(find.text('No models'), findsOneWidget);
    expect(find.byTooltip('No models activated by admin'), findsOneWidget);
  });

  testWidgets('ThinkingSelector maps displayed variants to canonical levels', (tester) async {
    String? selected = 'low';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ThinkingSelector(
            value: selected,
            onChanged: (value) => setState(() => selected = value),
          ),
        ),
      ),
    ));

    expect(find.text('Thinking · Low'), findsOneWidget);
    await tester.tap(find.byTooltip('Thinking variant'));
    await tester.pumpAndSettle();
    for (final label in thinkingVariants.map((entry) => entry.value)) {
      expect(find.text(label), findsOneWidget);
    }

    await tester.tap(find.text('Maximum'));
    await tester.pumpAndSettle();
    expect(selected, 'xhigh');
    expect(find.text('Thinking · Maximum'), findsOneWidget);

    await tester.tap(find.byTooltip('Thinking variant'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Default'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(find.text('Thinking'), findsOneWidget);
  });

  testWidgets('Composer renders model and thinking controls when callbacks are supplied', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    ActivatedModel? chosenModel;
    String? chosenThinking;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Composer(
          controller: controller,
          onSend: () {},
          onAddContext: () {},
          activatedModels: _models,
          selectedProvider: 'gemini',
          selectedModel: 'gemini-2.5-pro',
          onModelChanged: (model) => chosenModel = model,
          thinkingLevel: 'medium',
          onThinkingChanged: (value) => chosenThinking = value,
        ),
      ),
    ));

    expect(find.byType(ModelSelector), findsOneWidget);
    expect(find.byType(ThinkingSelector), findsOneWidget);
    expect(find.text('Gemini · gemini-2.5-pro'), findsOneWidget);
    expect(find.text('Thinking · Medium'), findsOneWidget);

    await tester.tap(find.byTooltip('Choose an activated model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Flash (gemini-2.5-flash)'));
    await tester.pumpAndSettle();
    expect(chosenModel?.modelId, 'gemini-2.5-flash');

    await tester.tap(find.byTooltip('Thinking variant'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(chosenThinking, 'high');
  });

  testWidgets('compact ThinkingSelector shows active level and MessagingComposer renders file chips', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    String? removedChip;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessagingComposer(
          controller: controller,
          onSend: () {},
          onToggleMenu: () {},
          onChanged: (_) {},
          chips: const ['notes.md'],
          onRemoveChip: (chip) => removedChip = chip,
          activatedModels: _models,
          selectedProvider: 'gemini',
          selectedModel: 'gemini-2.5-pro',
          onModelChanged: (_) {},
          thinkingLevel: 'high',
          onThinkingChanged: (_) {},
        ),
      ),
    ));

    expect(find.text('Gemini · gemini-2.5-pro'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pump();
    expect(removedChip, 'notes.md');
  });
}
