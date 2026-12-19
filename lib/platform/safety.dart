import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android features for the SOS, contacts and invitations ("upchat/safety").
/// Off Android every call answers "not available".
class Safety {
  static const _ch = MethodChannel('upchat/safety');
  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    if (!supported) return null;
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Battery left, in percent.
  static Future<int?> battery() => _call<int>('battery');

  /// Android's contact picker: name and number of the contact chosen.
  static Future<({String name, String phone})?> pickContact() async {
    final m = await _call<Map<dynamic, dynamic>>('pickContact');
    if (m == null) return null;
    final name = '${m['name'] ?? ''}'.trim();
    final phone = '${m['phone'] ?? ''}'.trim();
    if (name.isEmpty && phone.isEmpty) return null;
    return (name: name.isEmpty ? phone : name, phone: phone);
  }

  /// Sends [text] by SMS to each number (the SMS permission is asked
  /// before). Returns how many went.
  static Future<({int sent, List<String> errors})> sendSms(List<String> numbers, String text) async {
    final m = await _call<Map<dynamic, dynamic>>('sendSms', {'numbers': numbers, 'text': text});
    return (sent: (m?['sent'] as int?) ?? 0, errors: [for (final e in (m?['errors'] as List?) ?? const []) '$e']);
  }

  /// Opens the SMS app with [text] for [number].
  static Future<bool> composeSms(String number, String text) async => await _call<bool>('composeSms', {'number': number, 'text': text}) ?? false;

  /// Opens the phone app on [number].
  static Future<bool> dial(String number) async => await _call<bool>('call', {'number': number}) ?? false;

  /// UpChat may lock the screen (the SOS countdown).
  static Future<bool> lockAllowed() async => await _call<bool>('lockAllowed') ?? false;
  static Future<bool> allowLock() async => await _call<bool>('allowLock') ?? false;
  static Future<bool> lockNow() async => await _call<bool>('lockNow') ?? false;

  /// Shares UpChat's own APK (Bluetooth, Quick Share, messaging apps).
  static Future<bool> shareApp(String text) async => await _call<bool>('shareApp', {'text': text}) ?? false;
}
