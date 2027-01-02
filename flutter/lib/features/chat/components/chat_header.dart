import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

/// Compact native-style chat header matching the reference UI.
class ChatHeader extends StatelessWidget {
  const ChatHeader({
    required this.title,
    required this.onBack,
    required this.onMore,
    this.onActivityTap,
    this.activityCount,
    super.key,
  });

  final String title;
  final VoidCallback onBack;
  final VoidCallback onMore;
  final VoidCallback? onActivityTap;
  final int? activityCount;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 56,
      color: AppColors.conversationBackground,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          // Back button
          InkWell(
            onTap: onBack,
            borderRadius: BorderRadius.circular(10),
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: Icon(Icons.arrow_back, color: Colors.white, size: 20),
            ),
          ),
          const SizedBox(width: 8),
          // Conversation title
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          // Activity indicator (layers icon)
          if (activityCount != null && activityCount! > 0)
            InkWell(
              onTap: onActivityTap,
              borderRadius: BorderRadius.circular(AppShapes.buttonRadius),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.accentBlue.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppShapes.buttonRadius),
                  border: Border.all(color: AppColors.accentBlue.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.layers_outlined, color: AppColors.accentBlue, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      '$activityCount',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.accentBlue,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (activityCount != null && activityCount! > 0) const SizedBox(width: 8),
          // Overflow menu
          InkWell(
            onTap: onMore,
            borderRadius: BorderRadius.circular(10),
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: Icon(Icons.more_vert, color: Colors.white70, size: 20),
            ),
          ),
        ],
      ),
    );
  }
}