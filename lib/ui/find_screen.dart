import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/mesh_client.dart';
import '../platform/heading.dart';
import '../platform/permissions.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'theme.dart';

/// Points the way to a node or a shared map point, and for a node follows
/// how strongly each of its packets arrives (fox hunt).
class FindScreen extends StatefulWidget {
  const FindScreen({super.key, this.nodeNum, this.waypointId})
    : assert((nodeNum == null) != (waypointId == null), 'one target');
  final int? nodeNum;
  final int? waypointId;

  @override
  State<FindScreen> createState() => _FindScreenState();
}

/// The firmware answers position requests from the same node at most about
/// once every three minutes (measured on the lab radios).
const positionRequestCooldown = Duration(minutes: 3);

class _FindScreenState extends State<FindScreen> {
  Position? _phone;
  HeadingReading? _heading;
  bool _noCompass = false;
  bool _locationDenied = false;
  StreamSubscription<Position>? _positionSub;
  StreamSubscription<HeadingReading>? _headingSub;
  StreamSubscription<HeardSample>? _heardSub;
  final List<HeardSample> _samples = [];
  DateTime? _requestedAt;
  Timer? _tick;
  bool _headingWithDeclination = false;

  @override
  void initState() {
    super.initState();
    final mesh = context.read<MeshController>();
    if (widget.nodeNum != null) {
      _heardSub = mesh.client.heard.where((h) => h.node == widget.nodeNum).listen((h) {
        setState(() {
          _samples.add(h);
          if (_samples.length > 60) _samples.removeAt(0);
        });
      });
    }
    _listenHeading();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startLocation());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _requestedAt != null) setState(() {});
    });
  }

  void _listenHeading({double? lat, double? lon}) {
    _headingSub?.cancel();
    _headingSub = headingStream(latitude: lat, longitude: lon).listen(
      (h) => setState(() => _heading = h),
      onError: (Object _) => setState(() => _noCompass = true),
      onDone: () {
        if (_heading == null && mounted) setState(() => _noCompass = true);
      },
    );
  }

  Future<void> _startLocation() async {
    if (!mounted) return;
    bool ok;
    try {
      ok = await Permissions.location(
        context,
        reason: 'Pour savoir dans quelle direction marcher et à quelle distance tu es.',
        alternative: 'Sans ta position, la distance est calculée depuis ta radio, si elle connaît la sienne.',
      );
    } catch (_) {
      ok = false; // No location on this platform.
    }
    if (!ok) {
      if (mounted) setState(() => _locationDenied = true);
      return;
    }
    _positionSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 2),
        ).listen((p) {
          setState(() => _phone = p);
          if (!_headingWithDeclination) {
            // True north needs where we are (magnetic declination).
            _headingWithDeclination = true;
            _listenHeading(lat: p.latitude, lon: p.longitude);
          }
        }, onError: (Object _) {});
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _headingSub?.cancel();
    _heardSub?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _requestPosition(MeshController mesh) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _requestedAt = DateTime.now());
    try {
      await mesh.client.requestPosition(widget.nodeNum!);
      messenger.showSnackBar(
        const SnackBar(content: Text('Demande envoyée. Sa radio répond si elle connaît sa position.')),
      );
    } catch (e) {
      setState(() => _requestedAt = null);
      messenger.showSnackBar(SnackBar(content: Text('Demande impossible : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final t = UpTokens.of(context);

    // Target.
    String title;
    String? emoji;
    double? tLat, tLon;
    DateTime? targetFix;
    double? uncertainty;
    final node = widget.nodeNum == null ? null : mesh.client.nodes[widget.nodeNum];
    if (widget.nodeNum != null) {
      title = node?.longName ?? 'Nœud';
      final p = node?.position;
      if (p != null && p.isValid) {
        tLat = p.latitude;
        tLon = p.longitude;
        if (p.time > 0) targetFix = DateTime.fromMillisecondsSinceEpoch(p.time * 1000);
        uncertainty = p.uncertaintyMeters;
      }
    } else {
      final w = mesh.client.waypoints[widget.waypointId];
      title = w == null ? 'Point retiré' : (w.name.isEmpty ? 'Point' : w.name);
      emoji = w?.emoji ?? '📍';
      if (w != null && w.hasPosition) {
        tLat = w.latitude;
        tLon = w.longitude;
      }
    }

    // Origin: the phone, else our radio.
    double? oLat, oLon;
    String origin;
    if (_phone != null) {
      oLat = _phone!.latitude;
      oLon = _phone!.longitude;
      origin = 'Depuis ton téléphone (± ${_phone!.accuracy.round()} m)';
    } else {
      final mine = mesh.client.myNode?.position;
      if (mine != null && mine.isValid) {
        oLat = mine.latitude;
        oLon = mine.longitude;
        origin = 'Depuis la position de ta radio';
      } else {
        origin = _locationDenied ? 'Ta position est inconnue' : 'Recherche de ta position…';
      }
    }

    double? bearing, distance;
    var inside = false;
    if (tLat != null && oLat != null) {
      distance = haversine(oLat, oLon!, tLat, tLon!);
      // Inside the rounding area the direction means nothing: say so.
      inside = uncertainty != null && distance < uncertainty;
      if (!inside) bearing = bearingDegrees(oLat, oLon, tLat, tLon);
    }

    final cooldownLeft = _requestedAt == null
        ? Duration.zero
        : positionRequestCooldown - DateTime.now().difference(_requestedAt!);
    final canRequest = node != null && mesh.isReady && cooldownLeft <= Duration.zero && node.num != mesh.myNum;

    return UpPage(
      title: 'Trouver',
      largeTitle: false,
      slivers: [
        SliverList.list(
          children: [
            const SizedBox(height: 4),
            Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (node != null) NodeBadge(label: node.shortName, seed: node.num, size: 30),
                  if (emoji != null) Text(emoji, style: const TextStyle(fontSize: 26)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      title,
                      key: const Key('find-title'),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: t.text),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: SizedBox(
                width: 280,
                height: 280,
                child: _CompassDial(key: const Key('find-dial'), heading: _heading?.degrees, bearing: bearing),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              distance == null
                ? '—'
                : inside
                    ? 'Tout près'
                    : '${uncertainty == null ? '' : '≈ '}${distanceLabel(distance)}',
              key: const Key('find-distance'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 44, fontWeight: FontWeight.w700, color: t.text, letterSpacing: -1),
            ),
            if (bearing != null)
              Text(
                '${compassPoint(bearing)} · ${bearing.round()}°${_heading == null ? '' : _turnHint(bearing, _heading!.degrees)}',
                key: const Key('find-bearing'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, color: t.textSecondary),
              ),
            const SizedBox(height: 4),
            Text(
              origin,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: t.textSecondary),
            ),
            if (uncertainty != null)
            _Hint(
              icon: Icons.blur_circular_rounded,
              text: inside
                  ? 'Sa position est arrondie à ± ${distanceLabel(uncertainty)} : tu es dans cette zone. Suis la force du signal.'
                  : 'Sa position est arrondie à ± ${distanceLabel(uncertainty)} (réglage de précision de son canal).',
            ),
          if (_heading?.needsCalibration ?? false)
              const _Hint(
                icon: Icons.screen_rotation_alt_rounded,
                text: 'Boussole imprécise : décris un 8 avec le téléphone.',
              ),
            if (_noCompass)
              const _Hint(
                icon: Icons.explore_off_rounded,
                text: 'Pas de boussole ici : la flèche est orientée par rapport au nord (haut du cadran).',
              ),
            if (tLat == null)
              _Hint(
                icon: Icons.location_off_rounded,
                text: node != null
                    ? 'Sa position est inconnue. Demande-la, ou suis la force du signal ci-dessous.'
                    : 'Ce point n’a pas de position.',
              ),
            if (targetFix != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Sa position date de ${relativeTime(targetFix)}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: t.textSecondary),
                ),
              ),
            if (node != null) ...[
              InsetGroup(
                header: 'Signal reçu',
                footer:
                    'Seuls les paquets reçus en direct, sans relais, disent si tu te rapproches : '
                    'plus le RSSI monte (vers 0), plus la radio est proche.',
                children: [_SignalPanel(samples: _samples, node: node.num)],
              ),
              InsetGroup(
                footer: cooldownLeft > Duration.zero
                    ? 'Sa radio ne répond qu’une fois toutes les 3 min. Nouvelle demande dans ${_mmss(cooldownLeft)}.'
                    : 'Sa radio renvoie sa position si elle la connaît et la partage.',
                children: [
                  InsetRow(
                    key: const Key('find-request'),
                    icon: Icons.my_location_rounded,
                    iconColor: UpTokens.accent,
                    title: 'Demander sa position',
                    chevron: false,
                    onTap: canRequest ? () => _requestPosition(mesh) : null,
                  ),
                ],
              ),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ],
    );
  }

  static String _turnHint(double bearing, double heading) {
    final delta = ((bearing - heading + 540) % 360) - 180;
    if (delta.abs() < 12) return ' · droit devant';
    return delta > 0 ? ' · tourne à droite' : ' · tourne à gauche';
  }

  static String _mmss(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 18, color: UpTokens.warn),
          const SizedBox(width: 8),
          Flexible(
            child: Text(text, style: TextStyle(fontSize: 14, color: t.text)),
          ),
        ],
      ),
    );
  }
}

/// Compass rose turning with the phone, with an arrow to the target. Angles
/// are unwrapped so crossing north turns a few degrees, not a full circle.
class _CompassDial extends StatefulWidget {
  const _CompassDial({super.key, required this.heading, required this.bearing});
  final double? heading;
  final double? bearing;

  @override
  State<_CompassDial> createState() => _CompassDialState();
}

class _CompassDialState extends State<_CompassDial> {
  double _rose = 0;
  double? _arrow;

  static double _toward(double from, double target) => from + (((target - from) % 360 + 540) % 360 - 180);

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(_CompassDial old) {
    super.didUpdateWidget(old);
    _update();
  }

  void _update() {
    final h = widget.heading ?? 0;
    _rose = _toward(_rose, -h);
    final b = widget.bearing;
    _arrow = b == null ? null : _toward(_arrow ?? (b - h), b - h);
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Lifted(
      radius: 140,
      child: Glass(
        radius: 140,
        child: Stack(
          alignment: Alignment.center,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(end: _rose),
              duration: UpTokens.medium,
              curve: UpTokens.ease,
              builder: (_, a, _) => Transform.rotate(
                angle: a * pi / 180,
                child: CustomPaint(size: const Size.square(260), painter: _RosePainter(t.text, t.textSecondary)),
              ),
            ),
            if (_arrow != null)
              TweenAnimationBuilder<double>(
                tween: Tween(end: _arrow),
                duration: UpTokens.medium,
                curve: UpTokens.ease,
                builder: (_, a, _) => Transform.rotate(
                  angle: a * pi / 180,
                  child: const Icon(Icons.navigation_rounded, size: 120, color: UpTokens.accent),
                ),
              )
            else
              Icon(Icons.help_outline_rounded, size: 64, color: t.textSecondary),
          ],
        ),
      ),
    );
  }
}

class _RosePainter extends CustomPainter {
  _RosePainter(this.strong, this.soft);
  final Color strong;
  final Color soft;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    for (var d = 0; d < 360; d += 10) {
      final major = d % 90 == 0;
      final a = d * pi / 180;
      final dir = Offset(sin(a), -cos(a));
      final paint = Paint()
        ..color = major ? strong : soft.withValues(alpha: 0.6)
        ..strokeWidth = major ? 3 : 1.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(c + dir * (r - (major ? 16 : 10)), c + dir * (r - 4), paint);
    }
    const labels = {'N': 0, 'E': 90, 'S': 180, 'O': 270};
    labels.forEach((text, d) {
      final a = d * pi / 180;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(color: text == 'N' ? UpTokens.danger : strong, fontSize: 18, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final p = c + Offset(sin(a), -cos(a)) * (r - 34);
      tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
    });
  }

  @override
  bool shouldRepaint(_RosePainter old) => old.strong != strong || old.soft != soft;
}

/// Latest strength plus a bar per packet heard, direct ones in colour.
class _SignalPanel extends StatelessWidget {
  const _SignalPanel({required this.samples, required this.node});
  final List<HeardSample> samples;
  final int node;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final mesh = context.watch<MeshController>();
    final n = mesh.client.nodes[node];
    final last = samples.isEmpty ? null : samples.last;
    final rssi = last?.rssi ?? n?.rssi;
    final snr = last?.snr ?? n?.snr;
    final hops = last?.hops ?? n?.hopsAway;
    final heardAt = last?.at ?? n?.lastHeardAt;

    String trend = '';
    final direct = samples.where((s) => s.direct && s.rssi != null).toList();
    if (direct.length >= 4) {
      final half = direct.length ~/ 2;
      double avg(Iterable<HeardSample> l) => l.map((s) => s.rssi!).reduce((a, b) => a + b) / l.length;
      final diff = avg(direct.skip(half)) - avg(direct.take(half));
      if (diff >= 3) {
        trend = 'Tu te rapproches';
      } else if (diff <= -3) {
        trend = 'Tu t’éloignes';
      } else {
        trend = 'Signal stable';
      }
    }

    Widget stat(String label, String value, {Key? key}) => Expanded(
      child: Column(
        children: [
          Text(
            value,
            key: key,
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: t.text),
          ),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 12, color: t.textSecondary)),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              stat('RSSI', rssi == null ? '—' : '$rssi dBm', key: const Key('find-rssi')),
              stat('SNR', snr == null || snr == 0 ? '—' : '${snr.toStringAsFixed(1)} dB'),
              stat('Chemin', hops == null ? '—' : (hops == 0 ? 'direct' : '$hops saut${hops > 1 ? 's' : ''}')),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 56,
            child: samples.isEmpty
                ? Center(
                    child: Text(
                      'En attente de ses prochains paquets…',
                      style: TextStyle(color: t.textSecondary, fontSize: 14),
                    ),
                  )
                : CustomPaint(size: const Size(double.infinity, 56), painter: _BarsPainter(samples, t.textSecondary)),
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (trend.isNotEmpty) trend,
              if (heardAt != null) 'entendu ${relativeTime(heardAt)}',
              '${samples.length} paquet${samples.length > 1 ? 's' : ''} depuis l’ouverture',
            ].join(' · '),
            key: const Key('find-trend'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: t.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.samples, this.soft);
  final List<HeardSample> samples;
  final Color soft;

  @override
  void paint(Canvas canvas, Size size) {
    const slots = 60;
    final w = size.width / slots;
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      // RSSI −130 (far) … −30 dBm (next to it); SNR as a fallback.
      final level = s.rssi != null ? ((s.rssi! + 130) / 100).clamp(0.05, 1.0) : ((s.snr + 20) / 30).clamp(0.05, 1.0);
      final x = (slots - samples.length + i) * w;
      final h = size.height * level;
      final paint = Paint()..color = s.direct ? UpTokens.accent : soft.withValues(alpha: 0.45);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x + w * 0.15, size.height - h, w * 0.7, h), const Radius.circular(2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => true;
}
