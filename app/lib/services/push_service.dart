import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'api_service.dart';
import 'notification_service.dart';
import 'storage_service.dart';

// Объявления работают отдельно от напоминаний о парах.
class PushService {
  static StreamSubscription<String>? _refresh;
  static StreamSubscription<RemoteMessage>? _messages;
  static Future<void> _pendingSave = Future<void>.value();
  static bool _signingOut = false;

  static bool supported = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static String _credential(StorageService storage, String name) {
    final old = storage.prefs.getString(name);
    if (old != null) return old;
    final random = Random.secure();
    final value = base64UrlEncode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    storage.prefs.setString(name, value);
    return value;
  }

  static Future<void> _save(StorageService storage, String? token,
      {bool anonymous = false}) {
    final save = _pendingSave.then((_) =>
        _saveSubscription(storage, token, anonymous: anonymous || _signingOut));
    _pendingSave = save.catchError((Object _) {});
    return save;
  }

  static Future<void> _saveSubscription(StorageService storage, String? token,
      {required bool anonymous}) async {
    final profile = storage.getUserProfile();
    final auth = anonymous ? null : profile.authToken;
    await storage.prefs.setBool('push_sync_pending', true);
    final response = await http
        .post(
          Uri.parse('${ApiService.authBaseUrl}/api/push/subscription'),
          headers: {
            'Content-Type': 'application/json',
            if (auth != null && auth.isNotEmpty)
              'Authorization': 'Bearer $auth',
          },
          body: jsonEncode({
            'installation': _credential(storage, 'push_installation'),
            'secret': _credential(storage, 'push_secret'),
            'platform':
                defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
            'token': token,
            'group_id': profile.groupId,
            'check_recipient': true,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw Exception('Не удалось сохранить подписку. Попробуйте позже.');
    }
    if (storage.getUserProfile().authToken == auth &&
        storage.getUserProfile().groupId == profile.groupId) {
      await storage.prefs.remove('push_sync_pending');
    }
  }

  static Future<void> _initialize() async {
    if (!supported) {
      throw Exception('Push не поддерживается на этом устройстве.');
    }
    if (Firebase.apps.isNotEmpty) return;
    final response = await http
        .get(Uri.parse('${ApiService.authBaseUrl}/api/push/config'))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception('Сервис уведомлений временно недоступен.');
    }
    final config = jsonDecode(response.body) as Map<String, dynamic>;
    final platform =
        defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
    final options = config[platform] as Map<String, dynamic>?;
    if (options == null || options['appId'] == null) {
      throw Exception('Push для этой платформы ещё настраивается.');
    }
    await Firebase.initializeApp(
        options: FirebaseOptions(
      apiKey: options['apiKey'],
      appId: options['appId'],
      messagingSenderId: options['messagingSenderId'],
      projectId: options['projectId'],
      iosBundleId: options['iosBundleId'],
    ));
  }

  static Future<void> setEnabled(StorageService storage, bool enabled) async {
    if (!enabled) {
      await _save(storage, null);
      await storage.prefs.setBool('push_announcements', false);
      await _refresh?.cancel();
      _refresh = null;
      if (Firebase.apps.isNotEmpty) {
        try {
          await FirebaseMessaging.instance.setAutoInitEnabled(false);
          await FirebaseMessaging.instance.deleteToken();
        } catch (_) {}
      }
      return;
    }
    await _initialize();
    final messaging = FirebaseMessaging.instance;
    final permission = await messaging.requestPermission();
    if (permission.authorizationStatus != AuthorizationStatus.authorized &&
        permission.authorizationStatus != AuthorizationStatus.provisional) {
      throw Exception('Разрешите уведомления в настройках устройства.');
    }
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        await messaging.getAPNSToken() == null) {
      throw Exception('Не получен токен Apple Push. Попробуйте позже.');
    }
    await messaging.setAutoInitEnabled(true);
    final token = await messaging.getToken();
    if (token == null) {
      throw Exception('Не удалось зарегистрировать устройство.');
    }
    await _save(storage, token);
    await storage.prefs.setBool('push_announcements', true);
    await _refresh?.cancel();
    _refresh = messaging.onTokenRefresh.listen((token) async {
      if (storage.prefs.getBool('push_announcements') == true) {
        try {
          await _save(storage, token);
        } catch (_) {}
      }
    });
    await messaging.setForegroundNotificationPresentationOptions(
        alert: true, badge: true, sound: true);
    _messages ??= FirebaseMessaging.onMessage.listen((message) {
      if (storage.prefs.getBool('push_announcements') == true &&
          defaultTargetPlatform == TargetPlatform.android &&
          message.notification != null) {
        NotificationService.showNotification(
          title: message.notification!.title ?? 'РИИ Расписание',
          message: message.notification!.body ?? '',
        );
      }
    });
  }

  static Future<void> syncAudience(StorageService storage,
      {bool anonymous = false}) async {
    if (!supported || storage.prefs.getBool('push_announcements') != true) {
      return;
    }
    await storage.prefs.setBool('push_sync_pending',true);
    await _initialize();
    final token = await FirebaseMessaging.instance.getToken();
    if (token == null) {
      if (anonymous) await _save(storage, null);
      return;
    }
    await _save(storage, token, anonymous: anonymous);
  }

  static Future<void> signOut(StorageService storage) async {
    _signingOut = true;
    try {
      await storage.clearAuth();
      if (storage.prefs.getBool('push_announcements') == true) {
        await storage.prefs.setBool('push_sync_pending', true);
      }
    } finally {
      _signingOut = false;
    }
    unawaited(retryAudience(storage));
  }

  static Future<void> retryAudience(StorageService storage) async {
    if (storage.prefs.getBool('push_sync_pending') != true) return;
    try {
      await syncAudience(storage);
    } catch (_) {
      // Повторим после восстановления связи.
    }
  }

  static Future<void> restore(StorageService storage) async {
    if (supported && storage.prefs.getBool('push_announcements') == true) {
      try {
        await setEnabled(storage, true);
      } catch (_) {}
    }
  }
}
