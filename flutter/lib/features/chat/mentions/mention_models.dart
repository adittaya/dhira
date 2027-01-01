import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

enum MentionType {
  skill,
  agent,
  connector;

  String get wireName => name;

  String get label => switch (this) {
        MentionType.skill => 'Skills',
        MentionType.agent => 'Agents',
        MentionType.connector => 'Connectors',
      };

  IconData get icon => switch (this) {
        MentionType.skill => Icons.auto_stories_outlined,
        MentionType.agent => Icons.smart_toy_outlined,
        MentionType.connector => Icons.hub_outlined,
      };

  static MentionType? fromWire(String value) {
    for (final item in values) {
      if (item.wireName == value.toLowerCase()) return item;
    }
    return null;
  }
}

class MentionItem {
  const MentionItem({
    required this.type,
    required this.source,
    required this.id,
    required this.label,
    required this.subtitle,
    required this.ref,
    required this.category,
    required this.status,
    required this.provider,
    required this.insertText,
  });

  factory MentionItem.fromJson(Map<String, dynamic> json) => MentionItem(
        type: MentionType.fromWire(json['type']?.toString() ?? '') ?? MentionType.connector,
        source: json['source']?.toString() ?? '',
        id: json['id']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        subtitle: json['subtitle']?.toString() ?? '',
        ref: json['ref']?.toString() ?? '',
        category: json['category']?.toString() ?? '',
        status: json['status']?.toString() ?? '',
        provider: json['provider']?.toString() ?? '',
        insertText: json['insert_text']?.toString() ?? '',
      );

  final MentionType type;
  final String source;
  final String id;
  final String label;
  final String subtitle;
  final String ref;
  final String category;
  final String status;
  final String provider;
  final String insertText;

  String get key => '$source:$id';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type.wireName,
        'source': source,
        'id': id,
        'label': label,
        'subtitle': subtitle,
        'ref': ref,
        'category': category,
        'status': status,
        'provider': provider,
        'insert_text': insertText,
      };

  bool matches(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return true;
    return [label, subtitle, category, provider, ref]
        .any((field) => field.toLowerCase().contains(needle));
  }
}

class MentionChip {
  const MentionChip({
    required this.key,
    required this.label,
    required this.type,
  });

  factory MentionChip.fromItem(MentionItem item) => MentionChip(
        key: item.key,
        label: item.label,
        type: item.type,
      );

  final String key;
  final String label;
  final MentionType type;

  IconData get icon => type.icon;

  Color accent(BuildContext context) => type == MentionType.connector
      ? AppColors.accent
      : Theme.of(context).colorScheme.primary;
}
