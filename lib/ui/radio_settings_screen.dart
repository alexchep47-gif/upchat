import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../app/settings_schema.dart';
import '../mesh/proto/config_fields.dart';
import '../mesh/proto/messages.dart';
import 'design/tokens.dart';
import 'design/widgets.dart';

const _icons = <String, IconData>{
  'cell_tower': Icons.cell_tower_rounded,
  'memory': Icons.memory_rounded,
  'my_location': Icons.my_location_rounded,
  'battery_charging_full': Icons.battery_charging_full_rounded,
  'wifi': Icons.wifi_rounded,
  'smartphone': Icons.smartphone_rounded,
  'bluetooth': Icons.bluetooth_rounded,
  'lock': Icons.lock_rounded,
  'cloud': Icons.cloud_rounded,
  'monitor_heart': Icons.monitor_heart_rounded,
  'hub': Icons.hub_rounded,
  'inventory_2': Icons.inventory_2_rounded,
  'straighten': Icons.straighten_rounded,
  'notifications_active': Icons.notifications_active_rounded,
  'sms': Icons.sms_rounded,
  'cable': Icons.cable_rounded,
  'sensors': Icons.sensors_rounded,
  'groups': Icons.groups_rounded,
  'lightbulb': Icons.lightbulb_rounded,
  'mic': Icons.mic_rounded,
  'settings_remote': Icons.settings_remote_rounded,
  'short_text': Icons.short_text_rounded,
  'traffic': Icons.traffic_rounded,
  'shield': Icons.shield_rounded,
};

const _colors = [
  Color(0xFFF59E2E), Color(0xFF8E8E93), Color(0xFF34C759), Color(0xFF30B0C7), Color(0xFF007AFF),
  Color(0xFF5856D6), Color(0xFF0A84FF), Color(0xFFE8505B), Color(0xFF6C5CE7), Color(0xFFFF9500),
];

IconData _iconOf(SettingsSection s) => _icons[s.icon] ?? Icons.tune_rounded;
Color _colorOf(SettingsSection s) => _colors[(s.number + (s.isModule ? 3 : 0)) % _colors.length];

MeshConfig? _current(MeshController mesh, SettingsSection s) =>
    s.isModule ? mesh.client.moduleConfigs[s.number] : mesh.client.configs[s.number];

/// Every setting of the radio, by section, each with what it does.
class RadioSettingsScreen extends StatelessWidget {
  const RadioSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    Widget row(SettingsSection s) {
      final cfg = _current(mesh, s);
      String? state;
      // Modules whose first setting is their on/off switch show it.
      if (s.isModule && cfg != null && s.fields.isNotEmpty && s.fields.first.number == 1 &&
          s.fields.first.kind == FieldKind.toggle) {
        state = ConfigFields(cfg.raw).boolean(1) ? 'Activé' : 'Désactivé';
      }
      return InsetRow(
        key: Key('settings-${s.key}'),
        icon: _iconOf(s),
        iconColor: _colorOf(s),
        title: s.title,
        subtitle: s.summary,
        value: state,
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SectionSettingsScreen(section: s))),
      );
    }

    return Scaffold(
      body: UpPage(
        title: 'Réglages de la radio',
        leading: const UpBackButton(),
        slivers: [
          SliverList.list(children: [
            if (!mesh.isReady)
              const InsetGroup(children: [
                InsetRow(icon: Icons.link_off_rounded, title: 'Aucune radio connectée', subtitle: 'Connecte une radio pour voir et changer ses réglages.'),
              ]),
            InsetGroup(
              header: 'Radio',
              footer: 'Ces réglages sont enregistrés dans la radio elle-même. Après un changement, elle redémarre puis se reconnecte seule.',
              children: [for (final s in radioSections) row(s)],
            ),
            InsetGroup(
              header: 'Modules',
              footer: 'Fonctions en plus du chat. Laisse désactivé ce que tu n’utilises pas : la batterie et les ondes s’en portent mieux.',
              children: [for (final s in moduleSections) row(s)],
            ),
            const SizedBox(height: 24),
          ]),
        ],
      ),
    );
  }
}

/// Reads one section from the radio and lets you change any of its settings.
/// Settings this screen does not show are sent back exactly as they were.
class SectionSettingsScreen extends StatefulWidget {
  const SectionSettingsScreen({super.key, required this.section});
  final SettingsSection section;

  @override
  State<SectionSettingsScreen> createState() => _SectionSettingsScreenState();
}

class _SectionSettingsScreenState extends State<SectionSettingsScreen> {
  ConfigFields? _fields;
  String? _original;
  String? _loadError;
  bool _loading = false;
  bool _saving = false;
  bool _showAdvanced = false;

  SettingsSection get s => widget.section;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool fromRadio = false}) async {
    final mesh = context.read<MeshController>();
    var cfg = fromRadio ? null : _current(mesh, s);
    if (cfg == null) {
      if (!mesh.isReady) {
        setState(() => _loadError = 'Aucune radio connectée.');
        return;
      }
      setState(() {
        _loading = true;
        _loadError = null;
      });
      try {
        cfg = s.isModule ? await mesh.client.fetchModuleConfig(s.number) : await mesh.client.fetchConfig(s.number);
      } catch (e) {
        if (mounted) {
          setState(() {
            _loading = false;
            _loadError = 'Lecture impossible : $e';
          });
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadError = null;
      _fields = ConfigFields(cfg!.raw);
      _original = base64Encode(cfg.raw);
    });
  }

  bool get _changed => _fields != null && base64Encode(_fields!.encode()) != _original;

  Future<void> _save() async {
    final mesh = context.read<MeshController>();
    final cfg = MeshConfig(s.number, _fields!.encode());
    setState(() => _saving = true);
    try {
      await mesh.client.applySettings(
        configs: s.isModule ? const [] : [cfg],
        moduleConfigs: s.isModule ? [cfg] : const [],
      );
      if (!mounted) return;
      _original = base64Encode(cfg.raw);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${s.title} : réglages envoyés. La radio redémarre puis se reconnecte.')),
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Échec de l’envoi : $e')));
    }
  }

  Future<bool> _confirmDiscard() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Abandonner les changements ?'),
        content: const Text('Ils n’ont pas été envoyés à la radio.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Continuer')),
          TextButton(key: const Key('discard-changes'), onPressed: () => Navigator.pop(c, true), child: const Text('Abandonner')),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final f = _fields;
    final main = s.fields.where((x) => !x.advanced).toList();
    final advanced = s.fields.where((x) => x.advanced).toList();

    final List<Widget> body;
    if (f == null) {
      body = [
        if (_loading || _loadError == null)
          const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator.adaptive()))
        else
          InsetGroup(
            footer: _loadError,
            children: [
              InsetRow(
                key: const Key('settings-retry'),
                icon: Icons.refresh_rounded,
                title: 'Réessayer',
                onTap: () => _load(fromRadio: true),
              ),
            ],
          ),
      ];
    } else {
      body = [
        InsetGroup(
          footer: s.summary,
          children: [for (final field in main) _row(field, f)],
        ),
        if (advanced.isNotEmpty)
          InsetGroup(
            header: 'Avancé',
            footer: _showAdvanced ? null : 'Câblage de la carte et réglages rarement utiles.',
            children: [
              InsetRow(
                key: const Key('settings-advanced'),
                title: _showAdvanced ? 'Masquer' : 'Afficher ${advanced.length} réglage(s)',
                trailing: Icon(_showAdvanced ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                onTap: () => setState(() => _showAdvanced = !_showAdvanced),
              ),
              if (_showAdvanced) ...[for (final field in advanced) _row(field, f)],
            ],
          ),
        const SizedBox(height: 32),
      ];
    }

    return PopScope(
      canPop: !_changed || _saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) {
          setState(() => _fields = ConfigFields(base64Decode(_original!)));
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        body: UpPage(
          title: s.title,
          leading: const UpBackButton(),
          actions: [
            if (_saving)
              const Padding(padding: EdgeInsets.all(12), child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)))
            else
              TextButton(
                key: const Key('settings-save'),
                onPressed: _changed && mesh.isReady ? _save : null,
                child: const Text('Enregistrer', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
          ],
          slivers: [SliverList.list(children: body)],
        ),
      ),
    );
  }

  Widget _row(SettingField field, ConfigFields f) {
    final key = Key('field-${field.number}');
    final help = field.help.isEmpty ? null : field.help;
    switch (field.kind) {
      case FieldKind.toggle:
        return InsetRow(
          key: key,
          title: field.label,
          subtitle: help,
          trailing: Switch.adaptive(
            value: f.boolean(field.number),
            onChanged: (v) => setState(() => f.setBool(field.number, v)),
          ),
          onTap: () => setState(() => f.setBool(field.number, !f.boolean(field.number))),
        );
      case FieldKind.choice:
        final v = f.uint(field.number);
        final current = field.choices.where((c) => c.value == v).firstOrNull;
        return InsetRow(
          key: key,
          title: field.label,
          subtitle: [current?.label ?? 'Valeur $v', ?help].join('\n'),
          onTap: () => _pickChoice(field, f),
        );
      case FieldKind.number:
      case FieldKind.signed:
      case FieldKind.decimal:
      case FieldKind.text:
      case FieldKind.secret:
        return InsetRow(
          key: key,
          title: field.label,
          subtitle: help,
          value: _display(field, f),
          onTap: () => _editValue(field, f),
        );
    }
  }

  String _display(SettingField field, ConfigFields f) {
    switch (field.kind) {
      case FieldKind.number:
        return _withUnit(f.uint(field.number), field.unit);
      case FieldKind.signed:
        return _withUnit(f.int32(field.number), field.unit);
      case FieldKind.decimal:
        final d = f.float(field.number);
        final text = d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toStringAsPrecision(6).replaceFirst(RegExp(r'0+$'), '');
        return field.unit == null ? text : '$text ${field.unit}';
      case FieldKind.text:
        final t = f.string(field.number);
        return t.isEmpty ? '—' : (t.length > 18 ? '${t.substring(0, 17)}…' : t);
      case FieldKind.secret:
        return f.string(field.number).isEmpty ? '—' : '••••••';
      case FieldKind.toggle:
      case FieldKind.choice:
        return '';
    }
  }

  static String _withUnit(int v, String? unit) {
    if (unit == 's' && v >= 60) {
      if (v % 86400 == 0) return '${v ~/ 86400} j';
      if (v % 3600 == 0) return '${v ~/ 3600} h';
      if (v % 60 == 0) return '${v ~/ 60} min';
    }
    return unit == null ? '$v' : '$v $unit';
  }

  Future<void> _pickChoice(SettingField field, ConfigFields f) async {
    final v = f.uint(field.number);
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) {
        final t = UpTokens.of(c);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.75),
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text(field.label, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                ),
                if (field.help.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(field.help, style: TextStyle(color: t.textSecondary)),
                  ),
                for (final c2 in field.choices)
                  ListTile(
                    key: Key('choice-${c2.value}'),
                    title: Text(c2.label),
                    trailing: c2.value == v ? const Icon(Icons.check_rounded, color: UpTokens.accent) : null,
                    onTap: () => Navigator.pop(c, c2.value),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null) setState(() => f.setUint(field.number, picked));
  }

  Future<void> _editValue(SettingField field, ConfigFields f) async {
    final initial = switch (field.kind) {
      FieldKind.number => '${f.uint(field.number)}',
      FieldKind.signed => '${f.int32(field.number)}',
      FieldKind.decimal => _display(field.copyWithoutUnit, f),
      _ => f.string(field.number),
    };
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _ValueDialog(field: field, initial: initial),
    );
    if (result == null) return;
    setState(() {
      switch (field.kind) {
        case FieldKind.number:
          f.setUint(field.number, int.parse(result));
        case FieldKind.signed:
          f.setInt32(field.number, int.parse(result));
        case FieldKind.decimal:
          f.setFloat(field.number, double.parse(result.replaceAll(',', '.')));
        case FieldKind.text:
        case FieldKind.secret:
          f.setString(field.number, result);
        case FieldKind.toggle:
        case FieldKind.choice:
          break;
      }
    });
  }
}

extension on SettingField {
  SettingField get copyWithoutUnit => SettingField(number, kind, label, help);
}

/// Checks a typed value before it is kept: range for numbers, size in bytes
/// for text (the radio stores fixed-size strings).
String? validateSettingValue(SettingField field, String text) {
  switch (field.kind) {
    case FieldKind.number:
      final v = int.tryParse(text.trim());
      final max = field.max ?? 0xFFFFFFFF;
      if (v == null || v < 0) return 'Nombre entier positif attendu';
      if (v > max) return 'Maximum $max';
      return null;
    case FieldKind.signed:
      final v = int.tryParse(text.trim());
      if (v == null) return 'Nombre entier attendu';
      if (v < -0x80000000 || v > (field.max ?? 0x7FFFFFFF)) return 'Valeur hors limites';
      return null;
    case FieldKind.decimal:
      final v = double.tryParse(text.trim().replaceAll(',', '.'));
      if (v == null || v.isNaN || v.isInfinite) return 'Nombre attendu';
      return null;
    case FieldKind.text:
    case FieldKind.secret:
      final limit = field.maxBytes;
      if (limit != null && utf8.encode(text).length > limit) return 'Trop long : $limit octets maximum';
      return null;
    case FieldKind.toggle:
    case FieldKind.choice:
      return null;
  }
}

class _ValueDialog extends StatefulWidget {
  const _ValueDialog({required this.field, required this.initial});
  final SettingField field;
  final String initial;

  @override
  State<_ValueDialog> createState() => _ValueDialogState();
}

class _ValueDialogState extends State<_ValueDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);
  late bool _hidden = widget.field.kind == FieldKind.secret;
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _submit() {
    final error = validateSettingValue(widget.field, _c.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, widget.field.kind == FieldKind.text || widget.field.kind == FieldKind.secret ? _c.text : _c.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final field = widget.field;
    final numeric = field.kind == FieldKind.number || field.kind == FieldKind.signed || field.kind == FieldKind.decimal;
    return AlertDialog(
      title: Text(field.label),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (field.help.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(field.help)),
          TextField(
            key: const Key('setting-value'),
            controller: _c,
            autofocus: true,
            obscureText: _hidden,
            keyboardType: numeric
                ? TextInputType.numberWithOptions(signed: field.kind != FieldKind.number, decimal: field.kind == FieldKind.decimal)
                : TextInputType.text,
            inputFormatters: field.kind == FieldKind.number ? [FilteringTextInputFormatter.digitsOnly] : null,
            decoration: InputDecoration(
              suffixText: field.unit,
              errorText: _error,
              suffixIcon: field.kind == FieldKind.secret
                  ? IconButton(
                      tooltip: _hidden ? 'Afficher' : 'Masquer',
                      icon: Icon(_hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                      onPressed: () => setState(() => _hidden = !_hidden),
                    )
                  : null,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        TextButton(key: const Key('setting-ok'), onPressed: _submit, child: const Text('OK')),
      ],
    );
  }
}
