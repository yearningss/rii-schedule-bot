// Сервис управления уведомлениями, проверки разрешений и открытия настроек
import 'package:flutter/services.dart';
import 'dart:convert';
import 'storage_service.dart';
import 'schedule_data.dart';
import 'live_schedule_service.dart';
import '../models/models.dart';

class NotificationService {
  static const MethodChannel _channel =
      MethodChannel('com.yearnings.rii/notifications');

  // Проверка статуса разрешения уведомлений
  static Future<bool> checkPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('checkPermission');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  // Запрос системного диалога разрешения отправки уведомлений
  static Future<bool> requestPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('requestPermission');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  // Открытие системных настроек уведомлений приложения
  static Future<bool> openNotificationSettings() async {
    try {
      final res = await _channel.invokeMethod<bool>('openNotificationSettings');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  // Отправка системного всплывающего уведомления
  static Future<void> showNotification({
    required String title,
    required String message,
  }) async {
    try {
      await _channel.invokeMethod('showNotification', {
        'title': title,
        'message': message,
      });
    } catch (_) {}
  }

  static Future<void> _queue = Future.value();
  static String? _lastPlan;

  // Пересчитываем план последовательно. Только успешный план запоминается.
  static Future<void> refresh(StorageService storage) {
    return _queue =
        _queue.then((_) => _refresh(storage)).catchError((Object error) {
      _lastPlan = null;
    });
  }

  static Future<void> _refresh(StorageService storage) async {
    final profile = storage.getUserProfile();
    final group = profile.groupId;
    final settings = storage.getNotificationSettings();
    final data = group == null ? null : storage.getScheduleCache(group);
    final now = instituteNow();
    final week = data?['scheduleData']?[data['weekNumber'].toString()];
    final day =
        lessonsFor(week?['${now.weekday}'], profile.subgroup, compact: true);
    final times = Map<String, dynamic>.from(data?['paraTimes'] ?? {});
    await LiveScheduleService.syncSchedule(
        storage: storage,
        dayData: day,
        paraTimesMap: times,
        userSubgroup: profile.subgroup,
        groupName: profile.groupName ?? 'РИИ');
    final plan = <Map<String, dynamic>>[];
    final nums = day.keys.map(int.parse).toList()..sort();
    ParaTime time(int n) => ParaTime.parse(times['$n']?.toString(), n);
    final midnight = DateTime.utc(now.year, now.month, now.day)
        .subtract(const Duration(hours: 7));
    void add(int id, int minutes, String title, String message) {
      final at = midnight.add(Duration(minutes: minutes));
      if (at.isAfter(DateTime.now().toUtc())) {
        plan.add({
          'id': id,
          'epochMillis': at.millisecondsSinceEpoch,
          'title': title,
          'message': message
        });
      }
    }

    if (settings.enabled) {
      for (int i = 0; i < nums.length; i++) {
        final n = nums[i], t = time(n);
        final item = day['$n'];
        final subject = item['subj1'] ?? 'Занятие';
        final room = item['aud1']?.toString() ?? '';
        final place = room.isEmpty ? '' : ' · ауд. $room';
        if (settings.beforeMins > 0) {
          add(n * 10 + 1, t.startMinutes - settings.beforeMins,
              'Скоро пара: $subject', '$n пара в ${t.startStr}$place');
        }
        if (settings.lessonStart) {
          add(n * 10 + 2, t.startMinutes, 'Началась $n пара',
              '$subject$place (${t.startStr} – ${t.endStr})');
        }
        if (settings.breaks) {
          final next = i + 1 < nums.length ? nums[i + 1] : null;
          add(
              n * 10 + 3,
              t.endMinutes,
              next == null
                  ? 'Занятия завершены'
                  : 'Перемена ${time(next).startMinutes - t.endMinutes} мин',
              next == null
                  ? 'На сегодня занятий больше нет.'
                  : '$next пара в ${time(next).startStr}: ${day['$next']['subj1']}');
        }
      }
    }
    final signature = jsonEncode([group, profile.subgroup, plan]);
    if (signature == _lastPlan) return;
    _lastPlan = null;
    final old = storage.prefs
            .getStringList('lesson_alarm_ids')
            ?.map(int.parse)
            .toSet() ??
        {
          for (var i = 1; i <= 16; i++) ...[i * 10 + 1, i * 10 + 2, i * 10 + 3]
        };
    final ids = plan.map((p) => p['id'] as int).toSet();
    await storage.prefs.setStringList(
        'lesson_alarm_ids', old.union(ids).map((id) => '$id').toList());
    if (await _channel.invokeMethod<bool>(
            'cancelLessons', {'ids': old.difference(ids).toList()}) !=
        true) {
      return;
    }
    for (final alarm in plan) {
      if (await _channel.invokeMethod<bool>('scheduleNotification', alarm) !=
          true) {
        return;
      }
    }
    await storage.prefs
        .setStringList('lesson_alarm_ids', ids.map((id) => '$id').toList());
    _lastPlan = signature;
  }
}
