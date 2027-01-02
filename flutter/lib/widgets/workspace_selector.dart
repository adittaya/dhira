import 'package:flutter/material.dart';

import '../core/app_scope.dart';
import '../models/models.dart';

/// Compact dropdown used to switch the active workspace without stealing focus
/// from the surrounding header.
class WorkspaceSelector extends StatelessWidget {
  const WorkspaceSelector({
    required this.workspace,
    required this.workspaces,
    this.maxWidth = 240,
    super.key,
  });

  final Workspace? workspace;
  final List<Workspace> workspaces;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    if (workspaces.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, minHeight: 44),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: workspace?.id,
          isDense: true,
          itemHeight: 48,
          borderRadius: BorderRadius.circular(14),
          dropdownColor: const Color(0xFF222226),
          icon: const Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: Colors.white70,
          ),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
          items: workspaces
              .map(
                (ws) => DropdownMenuItem<String>(
                  value: ws.id,
                  child: Text(
                    ws.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              )
              .toList(),
          onChanged: (value) {
            if (value == null) return;
            for (final ws in workspaces) {
              if (ws.id == value) {
                context.app.selectWorkspace(ws);
                break;
              }
            }
          },
        ),
      ),
    );
  }
}

/// Shared workspace context bar shown above project and chat surfaces.
class WorkspaceHeader extends StatelessWidget {
  const WorkspaceHeader({
    required this.workspace,
    required this.workspaces,
    this.padding = const EdgeInsets.fromLTRB(20, 8, 20, 6),
    super.key,
  });

  final Workspace? workspace;
  final List<Workspace> workspaces;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (workspaces.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: Row(
        children: [
          const Text(
            'Workspace',
            style: TextStyle(
              color: Color(0xFF9A9AA5),
              fontSize: 12,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: WorkspaceSelector(
                workspace: workspace,
                workspaces: workspaces,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
