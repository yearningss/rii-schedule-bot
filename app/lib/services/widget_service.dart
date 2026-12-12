// Сервис синхронизации данных виджета рабочего стола Android/iOS
import 'dart:convert';
import 'schedule_data.dart';
import 'storage_service.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';

class WidgetService {
  static const MethodChannel _channel =
      MethodChannel('com.yearnings.rii/widget');
  static const String _keyWidgetScheduleJson = 'widget_schedule_json';

  // Обновление данных виджета в SharedPreferences и вызов нативного обновления
  static Future<void> updateWidgetData({
    required UserProfile profile,
    Map<String, dynamic>? scheduleJson,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final group = profile.groupId;
      if (group == null ||
          prefs.getInt('group_id') != group ||
          (prefs.getInt('subgroup') ?? 0) != profile.subgroup) {
        return;
      }
      final data =
          scheduleJson ?? StorageService(prefs).getScheduleCache(group);
      final weeks = data?['scheduleData'];
      final jsonStr = weeks is Map
          ? jsonEncode({
              '_groupId': group,
              '_subgroup': profile.subgroup,
              '_compact': true,
              '_weekIndex': (DateTime.now().toUtc().millisecondsSinceEpoch +
                      7 * 3600000 +
                      3 * 86400000) ~/
                  604800000,
              'weekNumber': data?['weekNumber'],
              'paraTimes': data?['paraTimes'],
              'scheduleData': {
                for (final week in weeks.entries)
                  if (week.value is Map)
                    week.key: {
                      for (final day in (week.value as Map).entries)
                        day.key: lessonsFor(day.value as Map?, profile.subgroup,
                            compact: true)
                    }
              }
            })
          : '';
      await prefs.setString(_keyWidgetScheduleJson, jsonStr);
      if (prefs.getString(_keyWidgetScheduleJson) != jsonStr ||
          prefs.getInt('group_id') != group) {
        return;
      }

      // Вызов нативного метода обновления виджета (Android и iOS)
      await _channel.invokeMethod('updateWidget', {
        'group_name': profile.groupName ?? 'РИИ',
        'group_id': profile.groupId ?? 0,
        'subgroup': profile.subgroup,
        'widget_schedule_json': jsonStr,
      });
    } catch (_) {}
  }
}
