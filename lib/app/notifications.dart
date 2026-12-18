import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Local notifications for incoming mesh messages. Nothing is sent to any
/// server: notifications are created on the phone.
class MessageNotifier {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _channel = AndroidNotificationDetails(
    'mesh_messages',
    'Messages radio',
    channelDescription: 'Messages reçus par ta radio',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.message,
  );

  /// SOS received: shown even for a muted conversation, on its own
  /// channel so it can ring through "do not disturb" if the user allows it.
  static const _alertChannel = AndroidNotificationDetails(
    'mesh_alerts',
    'Alertes SOS',
    channelDescription: 'Appels à l’aide reçus par ta radio',
    importance: Importance.max,
    priority: Priority.max,
    category: AndroidNotificationCategory.alarm,
    enableVibration: true,
    playSound: true,
  );

  Future<void> alert({required String conversation, required String title, required String body}) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: _idFor('alert:$conversation'),
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(android: _alertChannel),
        payload: conversation,
      );
    } catch (_) {}
  }

  Future<void> init() async {
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      );
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  /// Asks for the notification permission (Android 13+). Called once,
  /// after the first successful radio connection, never at app start.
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

  Future<void> clear(String conversation) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id: _idFor(conversation));
    } catch (_) {}
  }
}
