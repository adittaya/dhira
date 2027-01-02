import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Analytics Dashboard - Token usage, costs, performance metrics.
class AnalyticsDashboardScreen extends StatefulWidget {
  const AnalyticsDashboardScreen({super.key});

  @override
  State<AnalyticsDashboardScreen> createState() => _AnalyticsDashboardScreenState();
}

class _AnalyticsDashboardScreenState extends State<AnalyticsDashboardScreen> {
  Map<String, dynamic> _analytics = <String, dynamic>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAnalytics();
  }

  Future<void> _loadAnalytics() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final data = await context.app.api.get(
        '/api/v1/analytics',
        query: {'workspace_id': workspace.id},
      ) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _analytics = data;
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.conversationBackground,
      appBar: AppBar(
        backgroundColor: AppColors.conversationBackground,
        leading: const BackButton(),
        title: const Text('Analytics Dashboard', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _error != null
          ? Center(child: Text('Error: $_error', style: const TextStyle(color: AppColors.error)))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Key metrics cards
                  Row(
                    children: [
                      Expanded(
                        child: _metricCard(
                          'Total Runs',
                          '${_analytics['total_runs'] ?? 0}',
                          Icons.auto_awesome,
                          AppColors.accentBlue,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _metricCard(
                          'Tokens Used',
                          '${_analytics['total_tokens'] ?? 0}',
                          Icons.memory,
                          AppColors.accentTeal,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _metricCard(
                          'Total Cost',
                          '\$${(_analytics['total_cost'] ?? 0).toStringAsFixed(4)}',
                          Icons.attach_money,
                          AppColors.success,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _metricCard(
                          'Avg Response Time',
                          '${(_analytics['avg_response_time_ms'] ?? 0) / 1000}s',
                          Icons.timer,
                          Colors.amber,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Usage chart placeholder
                  _chartCard('Token Usage Over Time', _analytics['token_usage'] ?? []),
                  const SizedBox(height: 16),

                  // Top agents
                  _chartCard('Top Agents by Usage', _analytics['top_agents'] ?? []),
                  const SizedBox(height: 16),

                  // Error rate
                  _chartCard('Error Rate by Agent', _analytics['error_rate'] ?? []),
                ],
              ),
            ),
    );
  }

  Widget _metricCard(String title, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppShapes.cardRadius),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _chartCard(String title, dynamic data) {
    final items = (data as List?) ?? <dynamic>[];
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppShapes.cardRadius),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
          ),
          const SizedBox(height: 16),
          if (items.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('No data available', style: TextStyle(color: AppColors.textMuted)),
              ),
            )
          else
            SizedBox(
              height: 200,
              child: ListView.builder(
                itemCount: items.length.clamp(0, 8),
                itemBuilder: (context, index) {
                  final item = items[index] as Map<String, dynamic>?;
                  final label = item?['label'] ?? 'Item $index';
                  final value = item?['value'] ?? 0;
                  final allValues = items.map((e) => (e as Map?)?['value'] ?? 0).toList();
                  final max = allValues.isNotEmpty ? allValues.reduce((a, b) => (a as num) > (b as num) ? a : b).toDouble() : 1.0;
                  final pct = max > 0 ? (value as num) / max : 0.0;
                  return _barRow(label, value as num, pct);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _barRow(String label, num value, double pct) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label.length > 20 ? '${label.substring(0, 17)}...' : label,
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            child: Column(
              children: [
                Container(
                  height: 8,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceSelected,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      height: 8,
                      width: pct.clamp(0.0, 1.0) * double.infinity,
                      decoration: BoxDecoration(
                        color: AppColors.accentBlue,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value.toString(),
                  style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}