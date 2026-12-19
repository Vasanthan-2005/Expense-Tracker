import 'package:flutter/material.dart';

import '../../services/sync_service.dart';

/// Shows, record by record, whether everything on this phone is safely in the
/// cloud, and offers recovery actions. Nothing here ever deletes data.
class SyncHealthScreen extends StatefulWidget {
  const SyncHealthScreen({super.key});

  @override
  State<SyncHealthScreen> createState() => _SyncHealthScreenState();
}

class _SyncHealthScreenState extends State<SyncHealthScreen> {
  IntegrityReport? _report;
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
      await SyncService.instance.flushPending(ignoreBackoff: true);
      final r = await SyncService.instance.integrityReport();
      if (mounted) setState(() => _report = r);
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Re-sent $n record${n == 1 ? '' : 's'} to the cloud.')));
    await _verify();
  }

  Widget _row(String label, String value, {Color? color, IconData? icon}) {
    return ListTile(
      dense: true,
      leading: Icon(icon ?? Icons.circle_outlined, color: color, size: 20),
      title: Text(label),
      trailing: Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _report;
    final ok = const Color(0xFF10B981);
    final warn = const Color(0xFFF59E0B);
    final bad = theme.colorScheme.error;
    return Scaffold(
      appBar: AppBar(title: const Text('Cloud backup health')),
      body: RefreshIndicator(
        onRefresh: _verify,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ListenableBuilder(
              listenable: SyncService.instance,
              builder: (_, __) {
                final s = SyncService.instance.status;
                return Card(
                  child: ListTile(
                    leading: Icon(s.pendingCount == 0 && s.failedCount == 0 ? Icons.cloud_done_rounded : Icons.cloud_upload_outlined,
                        color: s.pendingCount == 0 && s.failedCount == 0 ? ok : warn),
                    title: Text(s.label),
                    subtitle: Text(s.lastSyncAt == null
                        ? 'Never synced'
                        : 'Last successful sync ${s.lastSyncAt!.toLocal().toString().substring(0, 16)}'),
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
                  title: const Text("Couldn't reach the server to verify"),
                  subtitle: Text('$_error\nEverything stays saved on this phone.'),
                ),
              ),
            if (r != null) ...[
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(r.healthy ? Icons.verified_rounded : Icons.report_problem_rounded, color: r.healthy ? ok : warn),
                      title: Text(r.healthy ? 'Everything on this phone is in the cloud' : 'Some records need attention'),
                      subtitle: Text('Checked ${r.generatedAt.toLocal().toString().substring(0, 16)}'),
                    ),
                    const Divider(height: 1),
                    _row('Records on this phone', '${r.localRecords}', icon: Icons.phone_android_rounded),
                    _row('Records in the cloud', '${r.serverRecords}', icon: Icons.cloud_outlined),
                    _row('Verified identical', '${r.verified}', color: ok, icon: Icons.check_circle_outline),
                    _row('Waiting to upload', '${r.pending}', color: r.pending > 0 ? warn : null, icon: Icons.schedule_rounded),
                    _row('Rejected by server', '${r.failed}', color: r.failed > 0 ? bad : null, icon: Icons.block_rounded),
                    _row('Missing from cloud', '${r.missingOnServer.length}', color: r.missingOnServer.isNotEmpty ? bad : null, icon: Icons.cloud_off_rounded),
                    _row('Duplicates', '${r.duplicateUids}', color: r.duplicateUids > 0 ? bad : null, icon: Icons.content_copy_rounded),
                    _row('Newer version elsewhere', '${r.versionMismatch.length}', icon: Icons.sync_problem_rounded),
                    _row('Only in the cloud (will download)', '${r.serverOnly.length}', icon: Icons.cloud_download_outlined),
                  ],
                ),
              ),
              if (r.v1ClearAllPending)
                Card(
                  child: ListTile(
                    leading: Icon(Icons.info_outline, color: warn),
                    title: const Text('An old "Clear all data" was never uploaded'),
                    subtitle: const Text('For safety it was not applied to the cloud. Your cloud data is unchanged.'),
                  ),
                ),
              const SizedBox(height: 12),
              if (r.missingOnServer.isNotEmpty)
                FilledButton.icon(
                  onPressed: _busy ? null : _recover,
                  icon: const Icon(Icons.cloud_upload_rounded),
                  label: Text('Re-send ${r.missingOnServer.length} missing record${r.missingOnServer.length == 1 ? '' : 's'}'),
                ),
              if (r.failed > 0)
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await SyncService.instance.retryFailed();
                          await _verify();
                        },
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry rejected records'),
                ),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _verify,
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('Verify again'),
            ),
          ],
        ),
      ),
    );
  }
}
