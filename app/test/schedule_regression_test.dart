import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rii_schedule/models/models.dart';
import 'package:rii_schedule/services/schedule_data.dart';
import 'package:rii_schedule/services/storage_service.dart';
import 'package:rii_schedule/services/push_service.dart';
import 'package:rii_schedule/screens/schedule_screen.dart';
import 'material_redesign_test.dart' show FakeApi;

class DelayedApi extends FakeApi {
  final first = Completer<Map<String, dynamic>>();
  bool fail = false;
  @override
  Future<Map<String, dynamic>> getSchedule(int id) async {
    if (id == 1) return first.future;
    if (fail) throw Exception('Нет сети');
    return {...await super.getSchedule(id), 'source': id};
  }
}

void main() {
  test('Версия приложения совпадает с версией сборки', () {
    expect(File('pubspec.yaml').readAsLinesSync(),
        contains('version: ${AppInfo.versionName}+${AppInfo.versionCode}'));
  });
  test('Кэш после воскресенья меняет неделю ровно один раз', () {
    final data = {'_savedAt': '2026-12-13T23:59:00Z', 'weekNumber': 1};
    expect(datedSchedule(data, DateTime.utc(2026, 12, 14))['weekNumber'], 2);
    expect(datedSchedule(data, DateTime.utc(2026, 12, 21))['weekNumber'], 1);
  });
  test('Нет чужих аудиторий и предметов в напоминаниях и виджетах', () {
    final day = {
      '1': {
        'isDouble': true,
        'subj1': 'Физика',
        'aud1': '100',
        'subj2': 'Биология'
      },
      '2': {'isDouble': true, 'subj1': 'Алгебра'}
    };
    final selected = lessonsFor(day, 2, compact: true);
    expect(selected.keys, ['1']);
    expect(selected['1']['aud1'], '');
    expect(selected['1']['subj1'], 'Биология');
    expect(lessonsFor(day, 0, compact: true)['1']['subj1'],
        contains('2 п/г: Биология'));
  });
  test('Локальный выход без подключения', () async {
    SharedPreferences.setMockInitialValues(
        {'auth_token': 'test', 'user_id': 12, 'push_announcements': true});
    final storage = await StorageService.init();
    await PushService.signOut(storage);
    expect(storage.getUserProfile().authToken, isNull);
    expect(storage.getUserProfile().userId, isNull);
    expect(storage.prefs.getBool('push_sync_pending'), true);
  });
  for (final mode in [
    'задержка',
    'нет сети',
    'масштаб',
    'подгруппа',
    'без кэша'
  ]) {
    testWidgets(mode, (t) async {
      SharedPreferences.setMockInitialValues({
        'group_id': 1,
        'group_name': 'ИВТ-61',
        'notifications_enabled': false,
        'subgroup': 1
      });
      final storage = await StorageService.init();
      final api = DelayedApi()..fail = mode == 'нет сети';
      final data = {...await FakeApi().getSchedule(1), 'source': 1};
      if (mode == 'подгруппа') {
        data['scheduleData']['1']['1']['1'].remove('subj1');
      }
      if (mode != 'задержка' && mode != 'без кэша') api.first.complete(data);
      t.view.physicalSize = Size(320, mode == 'масштаб' ? 480 : 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(MaterialApp(
          builder: (c, w) => MediaQuery(
              data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(mode == 'масштаб' ? 1.5 : 1)),
              child: w!),
          home: ScheduleScreen(storage: storage, api: api)));
      await t.pump(const Duration(seconds: 1));
      if (mode == 'без кэша') {
        api.first.completeError(Exception('нет сети'));
        await t.pump();
        expect(find.textContaining('занятий нет'), findsNothing);
        expect(find.text('Повторить'), findsOneWidget);
      }
      if (mode == 'подгруппа') {
        await t.tap(find.text('Пн'));
        await t.pump();
        expect(find.textContaining('занятий нет'), findsOneWidget);
      }
      if (mode == 'задержка' || mode == 'нет сети') {
        await t.tap(find.text('ИВТ-61'));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await t.pump();
        await t.tap(find.text('Э-21'));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await t.pump();
        expect(storage.getUserProfile().groupId, 2);
        if (mode == 'задержка') {
          expect(storage.getScheduleCache(2)?['source'], 2);
          api.first.complete(data);
          await t.pump();
          expect(storage.getScheduleCache(2)?['source'], 2);
        } else {
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(find.text('Повторить'), findsOneWidget);
        }
      }
      await t.pumpWidget(const SizedBox());
    });
  }
}
