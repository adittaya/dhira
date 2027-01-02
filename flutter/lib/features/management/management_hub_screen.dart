import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';
import 'agent_management_screen.dart';
import 'analytics_dashboard_screen.dart';
import 'automation_management_screen.dart';
import 'knowledge_management_screen.dart';
import 'mcp_management_screen.dart';
import 'secrets_management_screen.dart';

/// Management Hub - Central control panel for all DHIRA workspace management.
class ManagementHubScreen extends StatefulWidget {
  const ManagementHubScreen({super.key});

  @override
  State<ManagementHubScreen> createState() => _ManagementHubScreenState();
}

class _ManagementHubScreenState extends State<ManagementHubScreen> {
  int _selectedIndex = 0;

  final List<Map<String, dynamic>> _sections = [
    {
      'title': 'Agents',
      'icon': Icons.auto_awesome,
      'color': AppColors.accentBlue,
      'description': 'Create, configure, and deploy AI agents',
      'screen': AgentManagementScreen(),
    },
    {
      'title': 'Tools & MCP',
      'icon': Icons.extension,
      'color': AppColors.accentTeal,
      'description': 'Connect external tools and services',
      'screen': McpManagementScreen(),
    },
    {
      'title': 'Knowledge Base',
      'icon': Icons.library_books,
      'color': AppColors.accentBlue,
      'description': 'Upload documents for RAG context',
      'screen': KnowledgeManagementScreen(),
    },
    {
      'title': 'Automation',
      'icon': Icons.auto_awesome,
      'color': AppColors.accentBlue,
      'description': 'Scheduled tasks and background workflows',
      'screen': AutomationManagementScreen(),
    },
    {
      'title': 'Secrets',
      'icon': Icons.vpn_key,
      'color': AppColors.accentBlue,
      'description': 'Secure API keys and credentials',
      'screen': SecretsManagementScreen(),
    },
    {
      'title': 'Analytics',
      'icon': Icons.analytics,
      'color': AppColors.accentTeal,
      'description': 'Usage, costs, and performance metrics',
      'screen': AnalyticsDashboardScreen(),
    },
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.conversationBackground,
      appBar: AppBar(
        backgroundColor: AppColors.conversationBackground,
        leading: const BackButton(),
        title: const Text('DHIRA Management', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        centerTitle: false,
      ),
      body: Column(
        children: [
          // Quick stats header
          Container(
            padding: const EdgeInsets.all(16),
            color: AppColors.surfaceElevated,
            child: Row(
              children: [
                _quickStat('Agents', '${_sectionItemCount(0)}', Icons.auto_awesome),
                const SizedBox(width: 16),
                _quickStat('Connectors', '${_sectionItemCount(1)}', Icons.extension),
                const SizedBox(width: 16),
                _quickStat('Knowledge', '${_sectionItemCount(2)}', Icons.library_books),
                const SizedBox(width: 16),
                _quickStat('Automations', '${_sectionItemCount(3)}', Icons.auto_awesome),
              ],
            ),
          ),
          const Divider(height: 1, color: AppColors.border),
          // Management sections list
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _sections.length,
              itemBuilder: (context, index) {
                final section = _sections[index];
                final isSelected = _selectedIndex == index;
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: isSelected ? AppColors.accentBlue.withValues(alpha: 0.15) : AppColors.surfaceElevated,
                    border: Border.all(
                      color: isSelected ? AppColors.accentBlue : AppColors.border,
                      width: isSelected ? 2 : 1,
                    ),
                    borderRadius: BorderRadius.circular(AppShapes.cardRadius),
                  ),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: section['color'].withValues(alpha: 0.15),
                      child: Icon(section['icon'], color: section['color'], size: 20),
                    ),
                    title: Text(
                      section['title'],
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      section['description'],
                      style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${_sectionItemCount(index)} items',
                          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                        ),
                        const SizedBox(width: 8),
                        const Icon(Icons.chevron_right, color: AppColors.textMuted, size: 18),
                      ],
                    ),
                    onTap: () {
                      setState(() {
                        _selectedIndex = index;
                      });
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => section['screen'] as Widget,
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _quickStat(String label, String value, IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.accentBlue.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          border: Border.all(color: AppColors.accentBlue.withValues(alpha: 0.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: AppColors.accentBlue, size: 16),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: const TextStyle(fontSize: 10, color: AppColors.textMuted, fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  int _sectionItemCount(int index) {
    switch (index) {
      case 0:
        return context.app.agents.length;
      case 1:
        return context.app.connectors.length;
      case 2:
        return context.app.knowledgeSources.length;
      case 3:
        return context.app.automations.length;
      default:
        return 0;
    }
  }
}