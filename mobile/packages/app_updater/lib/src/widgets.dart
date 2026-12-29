import 'dart:async';

import 'package:flutter/material.dart';

import 'app_updater.dart';
import 'release_info.dart';

// Everything takes its colours, shapes and text styles from the app's own theme.

String _size(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

/// Rebuilds with the installed version, which the release workflow sets.
class InstalledVersion extends StatelessWidget {
  const InstalledVersion(this.updater, {super.key, required this.builder});

  final AppUpdater updater;
  final Widget Function(BuildContext context, String version) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) => builder(context, updater.installed?.versionName ?? '—'),
  );
}

/// One line that says there is an update. Takes no space otherwise.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner(this.updater, {super.key, this.belowStatusBar = false});

  final AppUpdater updater;

  /// For a place at the very top of the screen.
  final bool belowStatusBar;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final release = updater.available;
      if (release == null || !updater.showsBanner) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final color = theme.colorScheme.onSecondaryContainer;
      final banner = Semantics(
        container: true,
        liveRegion: true,
        child: Material(
          color: theme.colorScheme.secondaryContainer,
          child: InkWell(
            onTap: () => showUpdateDialog(context, updater),
            child: Padding(
              padding: const EdgeInsets.only(left: 16, top: 2, bottom: 2),
              child: Row(
                children: [
                  Icon(Icons.system_update_rounded, size: 18, color: color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'New Update Available · ${release.versionName}',
                      style: theme.textTheme.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: () => showUpdateDialog(context, updater),
                    child: Text(
                      'Update',
                      style: TextStyle(color: color, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Later',
                    onPressed: updater.later,
                    icon: Icon(Icons.close_rounded, size: 18, color: color),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return belowStatusBar ? SafeArea(bottom: false, child: banner) : banner;
    },
  );
}

Future<void> showUpdateDialog(BuildContext context, AppUpdater updater) =>
    showDialog<void>(context: context, builder: (_) => _UpdateDialog(updater));

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog(this.updater);

  final AppUpdater updater;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final release = updater.available;
      final theme = Theme.of(context);
      return AlertDialog(
        icon: const Icon(Icons.system_update_rounded),
        title: const Text('New Update Available'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (release != null) ...[
                  _Fact('Latest version', release.versionName),
                  _Fact('Current version', updater.installed?.versionName ?? '—'),
                  _Fact('Download size', _size(release.apkSize)),
                  if (release.releaseNotes.trim().isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text("What's new", style: theme.textTheme.titleSmall),
                    const SizedBox(height: 6),
                    Text(release.releaseNotes.trim(), style: theme.textTheme.bodySmall?.copyWith(height: 1.45)),
                  ],
                ],
                _UpdateStatus(updater),
              ],
            ),
          ),
        ),
        actions: [
          if (updater.phase == UpdatePhase.downloading)
            TextButton(onPressed: updater.cancelDownload, child: const Text('Cancel'))
          else
            TextButton(
              onPressed: () {
                unawaited(updater.later());
                Navigator.of(context).pop();
              },
              child: const Text('Later'),
            ),
          if (release != null) _UpdateButton(updater),
        ],
      );
    },
  );
}

/// The "App Updates" part of a settings page, without a frame: each app puts it in its own card.
class UpdatePanel extends StatefulWidget {
  const UpdatePanel(this.updater, {super.key});

  final AppUpdater updater;

  @override
  State<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<UpdatePanel> {
  late (UpdatePhase, UpdateProblem?) _shown;

  AppUpdater get updater => widget.updater;
  (UpdatePhase, UpdateProblem?) get _state => (updater.phase, updater.problem);

  @override
  void initState() {
    super.initState();
    _shown = _state;
    updater.addListener(_keepInView);
  }

  @override
  void didUpdateWidget(UpdatePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updater == updater) return;
    oldWidget.updater.removeListener(_keepInView);
    updater.addListener(_keepInView);
  }

  @override
  void dispose() {
    updater.removeListener(_keepInView);
    super.dispose();
  }

  /// A new message makes the panel taller. At the end of a settings page that would push the
  /// button it talks about off the screen.
  void _keepInView() {
    if (_state == _shown) return;
    _shown = _state;
    if (updater.phase == UpdatePhase.checking || (updater.phase == UpdatePhase.idle && updater.problem == null)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 200),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final release = updater.available;
      final checked = updater.lastChecked;
      final installed = updater.installed;
      final texts = MaterialLocalizations.of(context);
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Fact('Installed version', installed?.versionName ?? '—'),
            _Fact('Latest version', release?.versionName ?? (checked == null ? 'Not checked yet' : 'Up to date')),
            _Fact(
              'Last checked',
              checked == null
                  ? 'Never'
                  : '${texts.formatShortMonthDay(checked)}, ${texts.formatTimeOfDay(TimeOfDay.fromDateTime(checked))}',
            ),
            _UpdateStatus(updater),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                if (updater.phase == UpdatePhase.downloading)
                  TextButton(onPressed: updater.cancelDownload, child: const Text('Cancel'))
                else
                  OutlinedButton(
                    onPressed: updater.isWorking ? null : updater.check,
                    child: Text(updater.phase == UpdatePhase.checking ? 'Checking…' : 'Check for Updates'),
                  ),
                if (release != null) ...[
                  TextButton(onPressed: () => showUpdateDialog(context, updater), child: const Text("What's New")),
                  _UpdateButton(updater),
                ],
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _UpdateButton extends StatelessWidget {
  const _UpdateButton(this.updater);

  final AppUpdater updater;

  @override
  Widget build(BuildContext context) => switch (updater.phase) {
    UpdatePhase.needsPermission => FilledButton(
      onPressed: updater.openInstallSettings,
      child: const Text('Open Settings'),
    ),
    UpdatePhase.ready => FilledButton(onPressed: _update, child: const Text('Install')),
    UpdatePhase.idle => FilledButton(onPressed: _update, child: const Text('Update Now')),
    _ => const FilledButton(onPressed: null, child: Text('Update Now')),
  };

  VoidCallback? get _update => updater.busyReason?.call() == null ? updater.update : null;
}

/// What is happening, or what went wrong.
class _UpdateStatus extends StatelessWidget {
  const _UpdateStatus(this.updater);

  final AppUpdater updater;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final release = updater.available;
    final busy = release == null ? null : updater.busyReason?.call();
    final (String? text, bool isError) = switch (updater.phase) {
      UpdatePhase.downloading => (
        'Downloading ${(updater.progress * 100).floor()}% · '
            '${_size(updater.receivedBytes)} of ${_size(release!.apkSize)}',
        false,
      ),
      UpdatePhase.verifying => ('Checking the downloaded file…', false),
      UpdatePhase.needsPermission => (
        'Android asks for your permission first. In the settings, turn on "Allow from this source" for '
            '${updater.config.appName}, then come back.',
        false,
      ),
      UpdatePhase.installing => (
        'Confirm the installation in the Android window. The app closes while it is updated; your data stays.',
        false,
      ),
      _ when updater.problem != null => (updater.problem!.message, updater.problem != UpdateProblem.cancelled),
      _ when busy != null => (busy, false),
      UpdatePhase.ready => ('Downloaded and checked. Ready to install.', false),
      _ => (null, false),
    };
    if (text == null) return const SizedBox.shrink();
    return Semantics(
      liveRegion: updater.phase != UpdatePhase.downloading,
      child: Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (updater.phase == UpdatePhase.downloading || updater.phase == UpdatePhase.verifying) ...[
              LinearProgressIndicator(
                value: updater.phase == UpdatePhase.downloading ? updater.progress : null,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: isError ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 12),
          Text(value, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
