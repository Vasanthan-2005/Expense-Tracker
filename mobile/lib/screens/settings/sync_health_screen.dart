import 'dart:convert';

import 'package:flutter/material.dart';

import '../../services/sync_service.dart';
import '../../sync/historical_migration.dart';
import '../../core/database/database_helper.dart';

/// Phase 14 Accuracy-First Synchronisation Verification Dashboard:
/// Displays genuine backend verification metrics (never hardcoded),
/// historical migration progress, explicit conflict reconciliation,
/// quarantine inspection, and dead-letter retry controls.
class SyncHealthScreen extends StatefulWidget {
  const SyncHealthScreen({super.key});

  @override
  State<SyncHealthScreen> createState() => _SyncHealthScreenState();
}

class _SyncHealthScreenState extends State<SyncHealthScreen> {
  IntegrityReport? _report;
  List<Map<String, dynamic>> _conflicts = [];
  List<Map<String, dynamic>> _quarantined = [];
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _verify();
  }

  Future<void> _verify() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pushOutcome = await SyncService.instance.flushPendingDetailed(ignoreBackoff: true);
      if (pushOutcome.sessionExpired) {
        if (mounted) {
          setState(() => _error = pushOutcome.message);
        }
        return;
      }
      final r = await SyncService.instance.integrityReport();
      final db = await DatabaseHelper.instance.database;
      final conflicts = await SyncService.instance.listOpenConflicts();
      final quarantined = await HistoricalMigrationService.getQuarantinedRecords(db);
      if (mounted) {
        setState(() {
          _report = r;
          _conflicts = conflicts;
          _quarantined = quarantined;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recover() async {
    final r = _report;
    if (r == null) return;
    setState(() => _busy = true);
    final n = await SyncService.instance.recoverMissing(r);
    await SyncService.instance.flushPending(ignoreBackoff: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Re-queued $n missing record${n == 1 ? '' : 's'} for upload.')),
    );
    await _verify();
  }

  Future<void> _runMigration() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final sum = await SyncService.instance.runHistoricalMigration();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Scanned ${sum.totalIdentified} records · Queued ${sum.queuedForCloudSync} · Quarantined ${sum.quarantinedCount}',
          ),
        ),
      );
      await _verify();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reconcile() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await SyncService.instance.reconcileWithCloud();
      if (!mounted) return;
      final status = res['status'] ?? 'completed';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Full bidirectional reconciliation finished ($status).')),
      );
      await _verify();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resolveConflict(String conflictId, String strategy) async {
    setState(() => _busy = true);
    try {
      await SyncService.instance.resolveConflict(conflictId, strategy: strategy);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Conflict resolved ($strategy).')),
      );
      await _verify();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not resolve conflict: $e')),
        );
        setState(() => _busy = false);
      }
    }
  }

  Widget _row(String label, String value, {Color? color, IconData? icon}) {
    return ListTile(
      dense: true,
      leading: Icon(icon ?? Icons.circle_outlined, color: color, size: 20),
      title: Text(label),
      trailing: Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
    );
  }

  String _fmtDate(DateTime? dt) => dt == null ? 'Never' : dt.toLocal().toString().substring(0, 16);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _report;
    const ok = Color(0xFF10B981);
    const warn = Color(0xFFF59E0B);
    final bad = theme.colorScheme.error;

    return Scaffold(
      appBar: AppBar(title: const Text('Cloud Sync Verification')),
      body: RefreshIndicator(
        onRefresh: _verify,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ListenableBuilder(
              listenable: SyncService.instance,
              builder: (_, __) {
                final s = SyncService.instance.status;
                final pct = s.completionPercent;
                final isFull = s.phase == SyncPhase.fullySynchronised;
                final iconColor = s.phase == SyncPhase.failed
                    ? bad
                    : (isFull ? ok : warn);
                return Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Icon(
                          isFull
                              ? Icons.verified_rounded
                              : (s.phase == SyncPhase.failed ? Icons.error_outline_rounded : Icons.cloud_sync_rounded),
                          color: iconColor,
                        ),
                        title: Text('${s.statusText} (${pct.toStringAsFixed(pct == 100.0 || pct == 0.0 ? 0 : 1)}%)'),
                        subtitle: Text(
                          'Last sync: ${_fmtDate(s.lastSyncAt)}\n'
                          'Last full reconciliation: ${_fmtDate(s.lastReconciledAt)}',
                        ),
                      ),
                      LinearProgressIndicator(
                        value: (pct / 100.0).clamp(0.0, 1.0),
                        color: iconColor,
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Card(
                child: ListTile(
                  leading: Icon(Icons.error_outline, color: bad),
                  title: const Text("Couldn't verify against the cloud database"),
                  subtitle: Text('$_error\nAll local changes remain safely saved on this phone.'),
                ),
              ),
            if (r != null) ...[
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                        r.healthy ? Icons.verified_user_rounded : Icons.report_problem_rounded,
                        color: r.healthy ? ok : warn,
                      ),
                      title: Text(
                        r.healthy
                            ? '100% SHA-256 & Version Verified'
                            : 'Verification checks require attention',
                      ),
                      subtitle: Text('Checked ${_fmtDate(r.generatedAt)}'),
                    ),
                    const Divider(height: 1),
                    _row('Local records', '${r.localRecords}', icon: Icons.phone_android_rounded),
                    _row('Cloud records', '${r.serverRecords}', icon: Icons.cloud_outlined),
                    _row('Verified records', '${r.verified}', color: ok, icon: Icons.check_circle_outline),
                    _row('Pending records', '${r.pending}', color: r.pending > 0 ? warn : null, icon: Icons.schedule_rounded),
                    _row('Missing records', '${r.missingOnServer.length}', color: r.missingOnServer.isNotEmpty ? bad : null, icon: Icons.cloud_off_rounded),
                    _row('Conflicting records', '${r.openConflicts}', color: r.openConflicts > 0 ? bad : null, icon: Icons.merge_type_rounded),
                    _row('Failed / dead-lettered', '${r.failed + r.deadLettered}', color: (r.failed + r.deadLettered) > 0 ? bad : null, icon: Icons.block_rounded),
                    _row('Duplicate records', '${r.duplicateUids}', color: r.duplicateUids > 0 ? bad : null, icon: Icons.content_copy_rounded),
                    _row('Checksum mismatches', '${r.checksumMismatch.length}', color: r.checksumMismatch.isNotEmpty ? bad : null, icon: Icons.fingerprint_rounded),
                    _row('Version mismatches', '${r.versionMismatch.length}', color: r.versionMismatch.isNotEmpty ? warn : null, icon: Icons.sync_problem_rounded),
                    _row('Cloud-only records', '${r.serverOnly.length}', icon: Icons.cloud_download_outlined),
                    _row('Quarantined malformed', '${r.quarantinedLocal}', color: r.quarantinedLocal > 0 ? warn : null, icon: Icons.warning_amber_rounded),
                    const Divider(height: 1),
                    _row(
                      'Historical migration',
                      r.migrationTotalIdentified > 0
                          ? '${r.migrationVerifiedCount}/${r.migrationTotalIdentified} (${r.migrationStatus ?? 'unknown'})'
                          : (r.migrationStatus ?? 'Not needed'),
                      icon: Icons.history_rounded,
                    ),
                  ],
                ),
              ),
              if (r.v1ClearAllPending)
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.info_outline, color: warn),
                    title: Text('An old "Clear all data" was never uploaded'),
                    subtitle: Text('For safety it was not applied to the cloud. Your cloud data is unchanged.'),
                  ),
                ),
              if (_conflicts.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Competing Versions (${_conflicts.length})', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                for (final c in _conflicts)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${c['entity']} · ${c['uid']}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Reason: ${c['reason']} · Local v${c['local_version'] ?? 0} vs Cloud v${c['server_version'] ?? 0}',
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              OutlinedButton(
                                onPressed: _busy ? null : () => _resolveConflict('${c['conflict_id']}', 'keep_local'),
                                child: const Text('Keep Local'),
                              ),
                              OutlinedButton(
                                onPressed: _busy ? null : () => _resolveConflict('${c['conflict_id']}', 'keep_cloud'),
                                child: const Text('Keep Cloud'),
                              ),
                              if (c['entity'] != 'setting')
                                FilledButton.tonal(
                                  onPressed: _busy ? null : () => _resolveConflict('${c['conflict_id']}', 'keep_both'),
                                  child: const Text('Keep Both'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              if (_quarantined.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Quarantined Records (${_quarantined.length})', style: theme.textTheme.titleMedium),
                for (final q in _quarantined)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.report_gmailerrorred_rounded, color: warn),
                      title: Text('${q['entity']} #${q['raw_id']} (${q['reason']})'),
                      subtitle: Text(() {
                        try {
                          return jsonDecode('${q['payload_json']}').toString();
                        } catch (_) {
                          return '${q['payload_json']}';
                        }
                      }()),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              if (r.missingOnServer.isNotEmpty)
                FilledButton.icon(
                  onPressed: _busy ? null : _recover,
                  icon: const Icon(Icons.cloud_upload_rounded),
                  label: Text('Re-send ${r.missingOnServer.length} missing record${r.missingOnServer.length == 1 ? '' : 's'}'),
                ),
              if (r.failed + r.deadLettered > 0) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await SyncService.instance.retryFailed();
                          await _verify();
                        },
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry Failed / Dead-Lettered'),
                ),
              ],
            ],
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _reconcile,
              icon: const Icon(Icons.compare_arrows_rounded),
              label: const Text('Run Full Bidirectional Reconciliation'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _runMigration,
              icon: const Icon(Icons.history_rounded),
              label: const Text('Scan & Migrate Historical Local Data'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _verify,
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('Verify Cloud Persistence Now'),
            ),
          ],
        ),
      ),
    );
  }
}
