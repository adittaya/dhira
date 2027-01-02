import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

/// Compact floating rounded menu for composer attachments and actions.
class AttachmentActionSheet extends StatelessWidget {
  const AttachmentActionSheet({
    required this.onPhotos,
    required this.onCamera,
    required this.onFiles,
    required this.onBrowser,
    required this.onMentions,
    required this.onActions,
    super.key,
  });

  final VoidCallback onPhotos;
  final VoidCallback onCamera;
  final VoidCallback onFiles;
  final VoidCallback onBrowser;
  final VoidCallback onMentions;
  final VoidCallback onActions;

  static final List<_MenuItem> _items = <_MenuItem>[
    _MenuItem(label: 'Photos', icon: Icons.photo_library, iconColor: const Color(0xFF8B5CF6), onTap: null),
    _MenuItem(label: 'Camera', icon: Icons.camera_alt, iconColor: const Color(0xFF06B6D4), onTap: null),
    _MenuItem(label: 'Files', icon: Icons.insert_drive_file, iconColor: const Color(0xFF5478F8), onTap: null),
    _MenuItem(label: 'Browser', icon: Icons.explore, iconColor: const Color(0xFF35D3C5), onTap: null),
    _MenuItem(label: 'Mentions', icon: Icons.email, iconColor: const Color(0xFFA855F7), onTap: null),
    _MenuItem(label: 'Actions', icon: Icons.play_circle, iconColor: const Color(0xFF45C68A), onTap: null),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Drag handle
        Container(
          margin: const EdgeInsets.fromLTRB(0, 6, 0, 10),
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.textMuted.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        ...List.generate(_items.length, (index) {
          final item = _items[index];
          final isLast = index == _items.length - 1;
          return Column(
            children: [
              InkWell(
                onTap: () {
                  switch (item.label) {
                    case 'Photos': onPhotos();
                    case 'Camera': onCamera();
                    case 'Files': onFiles();
                    case 'Browser': onBrowser();
                    case 'Mentions': onMentions();
                    case 'Actions': onActions();
                  }
                },
                borderRadius: BorderRadius.circular(AppShapes.iconButtonRadius),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    border: isLast
                        ? null
                        : Border(bottom: BorderSide(color: AppColors.border.withValues(alpha: 0.4))),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: item.iconColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        alignment: Alignment.center,
                        child: Icon(item.icon, size: 18, color: item.iconColor),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          item.label,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right, size: 16, color: AppColors.textMuted),
                    ],
                  ),
                ),
              ),
            ],
          );
        }),
        const SizedBox(height: 12),
      ],
    );
  }
}

class _MenuItem {
  const _MenuItem({
    required this.label,
    required this.icon,
    required this.iconColor,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final Color iconColor;
  final VoidCallback? onTap;
}