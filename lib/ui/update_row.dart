import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app/update_service.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'theme.dart';

export '../app/update_service.dart' show appVersion;

/// Latest release seen (checked quietly at launch and every few hours).
final ValueNotifier<UpdateInfo?> latestRelease = ValueNotifier(null);
DateTime? _lastCheck;
Timer? _watch;

/// Checks for a new version now if the last check is old, and tells the
/// user once per version with a notification ([notify]).
Future<void> checkForUpdateQuietly({
  UpdateService? service,
  Future<void> Function(String version)? notify,
  String? Function()? notified,
  Future<void> Function(String version)? markNotified,
}) async {
  if (kIsWeb) return;
  final now = DateTime.now();
  if (_lastCheck != null && now.difference(_lastCheck!) < const Duration(hours: 1)) return;
  _lastCheck = now;
  final info = await (service ?? UpdateService()).check();
  if (info == null) {
    _lastCheck = null; // No network: try again on the next occasion.
    return;
  }
  latestRelease.value = info;
  if (info.isNewer && notify != null && notified?.call() != info.latestVersion) {
    await notify(info.latestVersion);
    await markNotified?.call(info.latestVersion);
  }
}

/// Checks at launch, then every 6 hours while UpChat runs.
void watchForUpdates({
  required Future<void> Function(String version) notify,
  required String? Function() notified,
  required Future<void> Function(String version) markNotified,
}) {
  if (kIsWeb) return;
  Future<void> run() => checkForUpdateQuietly(notify: notify, notified: notified, markNotified: markNotified);
  unawaited(run());
  _watch?.cancel();
  _watch = Timer.periodic(const Duration(hours: 6), (_) {
    _lastCheck = null;
    unawaited(run());
  });
}

/// "Mises à jour" row of the settings: shows the installed version, and the
/// new one when a release is out; opens the update sheet.
class UpdateRow extends StatefulWidget {
  const UpdateRow({super.key});

  @override
  State<UpdateRow> createState() => _UpdateRowState();
}

class _UpdateRowState extends State<UpdateRow> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    checkForUpdateQuietly();
  }

  Future<void> _check() async {
    setState(() => _busy = true);
    final info = await UpdateService().check();
    if (!mounted) return;
    setState(() => _busy = false);
    latestRelease.value = info ?? latestRelease.value;
    if (info == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible de vérifier : il faut une connexion Internet.')),
      );
      return;
    }
    if (!info.isNewer) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('UpChat est à jour (version ${info.currentVersion}).')),
      );
      return;
    }
    await showUpdateSheet(context, info);
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return const SizedBox.shrink();
    return ValueListenableBuilder<UpdateInfo?>(
      valueListenable: latestRelease,
      builder: (context, info, _) {
        final newer = info != null && info.isNewer;
        return InsetRow(
          key: const Key('update-row'),
          icon: Icons.system_update_rounded,
          iconColor: const Color(0xFF3B83D6),
          title: 'Mises à jour',
          subtitle: newer ? 'Version ${info.latestVersion} disponible' : 'Version installée : ${appVersion.isEmpty ? '—' : appVersion}',
          trailing: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
              : newer
                  ? const CountPill(1)
                  : null,
          chevron: !_busy,
          onTap: _busy ? null : (newer ? () => showUpdateSheet(context, info) : _check),
        );
      },
    );
  }
}

Future<void> showUpdateSheet(BuildContext context, UpdateInfo info) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (_) => _UpdateSheet(info: info),
    );

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.info});
  final UpdateInfo info;

  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  final _service = UpdateService();
  double? _progress;
  String? _error;
  String? _note;

  Future<void> _go() async {
    setState(() {
      _progress = 0;
      _error = null;
      _note = null;
    });
    try {
      final path = await _service.download(widget.info, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      final outcome = await _service.install(path);
      if (!mounted) return;
      setState(() {
        _progress = null;
        _note = outcome == InstallOutcome.needsPermission
            ? 'Autorise UpChat à installer des applications dans l’écran qui vient de s’ouvrir, puis touche à nouveau « Installer ».'
            : 'Confirme l’installation dans la fenêtre d’Android.';
      });
    } on UpdateException catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final info = widget.info;
    final mb = info.apk == null ? null : (info.apk!.size / (1024 * 1024)).toStringAsFixed(1);
    final notes = info.notes.trim().split('\n').where((l) => l.trim().startsWith('-')).take(6).map((l) => '•  ${l.trim().substring(1).trim()}').join('\n');
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Glass(
          radius: 26,
          tint: t.surfaceElevated.withValues(alpha: 0.94),
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: IconTile(icon: Icons.system_update_rounded, color: UpTokens.accent, size: 56)),
              const SizedBox(height: 14),
              Text('UpChat ${info.latestVersion}',
                  textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: t.text)),
              const SizedBox(height: 4),
              Text(
                'Installée : ${info.currentVersion}${mb != null ? ' · téléchargement $mb Mo' : ''}',
                textAlign: TextAlign.center,
                style: TextStyle(color: t.textSecondary, fontSize: 14),
              ),
              if (notes.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(notes, style: TextStyle(color: t.text, fontSize: 14.5, height: 1.4)),
              ],
              const SizedBox(height: 18),
              if (_progress != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(value: _progress == 0 ? null : _progress, minHeight: 6),
                ),
                const SizedBox(height: 8),
                Text(
                  _progress == 1 ? 'Vérification de l’empreinte…' : 'Téléchargement… ${((_progress ?? 0) * 100).round()} %',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: t.textSecondary),
                ),
              ] else
                FilledButton(
                  key: const Key('update-install'),
                  onPressed: info.canInstallInApp ? _go : null,
                  child: Text(_note == null ? 'Télécharger et installer' : 'Installer'),
                ),
              if (!info.canInstallInApp)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    'Cette version n’a pas d’empreinte publiée : télécharge-la depuis ${info.releaseUrl}',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: t.textSecondary, fontSize: 13),
                  ),
                ),
              if (_note != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_note!, textAlign: TextAlign.center, style: TextStyle(color: t.text, fontSize: 14)),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: UpTokens.danger, fontSize: 14)),
                ),
              const SizedBox(height: 6),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Plus tard')),
            ],
          ),
        ),
      ),
    );
  }
}
