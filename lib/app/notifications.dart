import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Local notifications: messages received, and a new version of UpChat.
/// Nothing is sent to any server: notifications are created on the phone.
class MessageNotifier {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  /// Called with the notification's payload when the user taps it
  /// (a conversation, or [updatePayload]).
  void Function(String payload)? onOpen;

  static const updatePayload = 'update';

  /// Payload of a distress alert: `sos:<id>`.
  static String sosPayload(String id) => 'sos:$id';

  static const _sosChannelId = 'sos';

  static const _channel = AndroidNotificationDetails(
    'messages',
    'Messages',
    channelDescription: 'Messages reçus des téléphones proches',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.message,
  );

  static const _updateChannel = AndroidNotificationDetails(
    'updates',
    'Mises à jour',
    channelDescription: 'Une nouvelle version d’UpChat est disponible',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
    category: AndroidNotificationCategory.recommendation,
  );

  Future<void> init() async {
    if (kIsWeb) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: (r) {
          final p = r.payload;
          if (p != null) onOpen?.call(p);
        },
      );
      _ready = true;
      // Channels of earlier versions (radio links), gone from the system
      // settings too.
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      for (final old in const ['mesh_messages', 'mesh_alerts', 'radio_link']) {
        try {
          await android?.deleteNotificationChannel(channelId: old);
        } catch (_) {}
      }
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final p = launch?.notificationResponse?.payload;
      if ((launch?.didNotificationLaunchApp ?? false) && p != null) {
        // Let the app build first.
        Future<void>.delayed(const Duration(milliseconds: 600), () => onOpen?.call(p));
      }
    } catch (_) {
      _ready = false;
    }
  }

  /// Asks for the notification permission (Android 13+), when UpChat is
  /// switched on, never at app start.
  Future<bool> requestPermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return await android?.requestNotificationsPermission() ?? false;
  }

  int _idFor(String conversation) => conversation.hashCode & 0x7fffffff;

  Future<void> show({required String conversation, required String title, required String body}) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: _idFor(conversation),
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(android: _channel),
        payload: conversation,
      );
    } catch (_) {}
  }

  /// A new version is out.
  Future<void> showUpdate(String version) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: _idFor(updatePayload),
        title: 'UpChat $version est disponible',
        body: 'Touche pour l’installer.',
        notificationDetails: const NotificationDetails(android: _updateChannel),
        payload: updatePayload,
      );
    } catch (_) {}
  }

  /// A distress alert: who, where, battery, and the photo when it came.
  Future<void> showSos({
    required String id,
    required String title,
    required String body,
    Uint8List? photo,
    bool cancelled = false,
  }) async {
    if (!_ready) return;
    final style = photo == null
        ? BigTextStyleInformation(body)
        : BigPictureStyleInformation(ByteArrayAndroidBitmap(photo), contentTitle: title, summaryText: body, largeIcon: ByteArrayAndroidBitmap(photo));
    try {
      await _plugin.show(
        id: _idFor(sosPayload(id)),
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _sosChannelId,
            'Alertes SOS',
            channelDescription: 'Une personne proche ou lointaine demande de l’aide',
            importance: cancelled ? Importance.defaultImportance : Importance.max,
            priority: cancelled ? Priority.defaultPriority : Priority.max,
            category: AndroidNotificationCategory.alarm,
            styleInformation: style,
            onlyAlertOnce: cancelled,
            ticker: title,
          ),
        ),
        payload: sosPayload(id),
      );
    } catch (_) {}
  }

  Future<void> clear(String conversation) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id: _idFor(conversation));
    } catch (_) {}
  }
}
