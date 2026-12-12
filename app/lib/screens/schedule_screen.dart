// Главный экран расписания занятий
import 'dart:async';
import '../services/push_service.dart';
import '../services/schedule_data.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/models.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';
import '../services/widget_service.dart';
import '../widgets/para_card.dart';
import '../widgets/sliding_selector.dart';
import '../widgets/teacher_modal_sheet.dart';
import 'bells_screen.dart';
import '../widgets/exam_schedule_sheet.dart';
import 'group_picker_screen.dart';
import 'settings_screen.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/notification_service.dart';

class ScheduleScreen extends StatefulWidget {
  final StorageService storage;
  final ApiService api;

  const ScheduleScreen({
    super.key,
    required this.storage,
    required this.api,
  });

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen>
    with WidgetsBindingObserver {
  late UserProfile _profile;
  Map<String, dynamic>? _scheduleJson;
  bool _isLoading = true;
  bool _isOffline = false;

  int _selectedWeek = 1;
  int _selectedDay = 1;
  bool _userSelectedManually = false;
  Timer? _statusTimer;
  Timer? _bgUpdateTimer;

  final List<String> _dayNames = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _profile = widget.storage.getUserProfile();

    // Первичная инициализация дня и недели на основе текущего времени
    final rTime = _getRubtsovskTime();
    final realWeekday = rTime.weekday; // 1=Пн .. 6=Сб, 7=Вс
    if (realWeekday > 6) {
      // Воскресенье: настраиваемся на понедельник
      _selectedDay = 1;
      _selectedWeek = 1;
    } else {
      _selectedDay = realWeekday;
      _selectedWeek = 1;
    }

    _initSchedule();

    // Обновляем статус времени и проверяем расписание каждую минуту
    _statusTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) {
        _tick();
      }
    });

    // Фоновая проверка обновлений каждые 15 минут
    _bgUpdateTimer = Timer.periodic(const Duration(minutes: 15), (_) {
      _checkPeriodicUpdate();
    });

    // Фоновая тихая проверка обновлений и запрос разрешения на уведомления
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPeriodicUpdate(isStartup: true);
      NotificationService.requestPermission();
      _checkScheduleNotifications();
      _syncDeviceProfile();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tick(resumed: true);
      _syncDeviceProfile();
      final lastCheck =
          widget.storage.prefs.getInt('last_bg_update_check_time') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      // Если прошло 15 минут или более с последней проверки
      if (now - lastCheck >= 15 * 60 * 1000) {
        _checkPeriodicUpdate();
      }
    }
  }

  // Фоновая периодическая проверка обновлений каждые 15 минут с отправкой системного уведомления
  Future<void> _checkPeriodicUpdate({bool isStartup = false}) async {
    final notifSettings = widget.storage.getNotificationSettings();
    if (!notifSettings.bgUpdateCheck) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    await widget.storage.prefs.setInt('last_bg_update_check_time', now);

    try {
      final update = await widget.api.checkAppUpdate(
        currentBuild: AppInfo.versionCode,
        currentVersion: AppInfo.versionName,
      );

      if (update != null && update.hasUpdate) {
        final lastNotified =
            widget.storage.prefs.getInt('last_notified_update_build') ?? 0;
        if (update.latestBuild > lastNotified) {
          await widget.storage.prefs
              .setInt('last_notified_update_build', update.latestBuild);

          // Отправка системного push-уведомления
          await NotificationService.showNotification(
            title: 'Доступно обновление РИИ',
            message:
                'Вышла новая версия v${update.latestVersion} (сборка ${update.latestBuild}). Нажмите для скачивания.',
          );
        }

        final lastPrompted =
            widget.storage.prefs.getInt('last_prompted_update_build') ?? 0;
        if (mounted && isStartup && update.latestBuild > lastPrompted) {
          await widget.storage.prefs
              .setInt('last_prompted_update_build', update.latestBuild);
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  'Доступна новая версия приложения (v${update.latestVersion})'),
              duration: const Duration(seconds: 8),
              action: SnackBarAction(
                label: 'Обновить',
                onPressed: () => _openUpdateUrl(update.downloadUrl),
              ),
            ),
          );
        }
      }
    } catch (_) {}
  }

  // Проверка расписания на сегодня и отправка системных уведомлений о парах и переменах
  Future<void> _checkScheduleNotifications() =>
      NotificationService.refresh(widget.storage);

  int _request = 0;
  DateTime _lastDate = instituteNow();
  bool _pending = false;
  void _tick({bool resumed = false}) {
    final now = instituteNow();
    if (!DateUtils.isSameDay(now, _lastDate)) {
      _lastDate = now;
      _userSelectedManually = false;
      _initSchedule();
    } else {
      setState(() {});
      if (!_pending && (resumed || _isOffline)) _fetchFreshSchedule();
      _checkScheduleNotifications();
    }
  }

  Future<void> _openUpdateUrl(String url) async {
    try {
      final uri = Uri.parse(url);
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(uri, mode: LaunchMode.platformDefault);
      }
    } catch (_) {
      try {
        await launchUrl(
          Uri.parse(
              'https://github.com/yearningss/rii-schedule-bot/releases/latest'),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _statusTimer?.cancel();
    _bgUpdateTimer?.cancel();
    super.dispose();
  }

  DateTime _getRubtsovskTime() {
    final now = DateTime.now().toUtc();
    return now.add(const Duration(hours: 7));
  }

  Future<void> _syncDeviceProfile() async {
    try {
      final deviceId = widget.storage.getDeviceId();
      final clientUserId = widget.storage.getClientUserId();
      final notif = widget.storage.getNotificationSettings();
      final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
      await widget.api.syncDeviceUser(
        deviceId: deviceId,
        clientUserId: clientUserId,
        platform: isIOS ? 'ios' : 'android',
        groupId: _profile.groupId,
        groupName: _profile.groupName,
        subgroup: _profile.subgroup,
        notificationsEnabled: notif.enabled,
        notifyBeforeMins: notif.beforeMins,
        notifyLessonStart: notif.lessonStart,
        notifyBreaks: notif.breaks,
        notifyChanges: notif.changes,
        appVersion: AppInfo.versionName,
        authToken: _profile.authToken,
      );
    } catch (_) {}
  }

  Future<void> _initSchedule() async {
    final id = _profile.groupId;
    if (id == null) return;
    final cached = widget.storage.getScheduleCache(id);
    setState(() {
      _scheduleJson = null;
      _isLoading = cached == null;
      _isOffline = false;
    });
    if (cached != null) {
      _applyScheduleData(cached);
    } else {
      WidgetService.updateWidgetData(profile: _profile);
      _checkScheduleNotifications();
    }
    await _fetchFreshSchedule();
  }

  Future<void> _fetchFreshSchedule() async {
    final id = _profile.groupId;
    if (id == null) return;
    final request = ++_request;
    bool current() =>
        mounted &&
        request == _request &&
        id == _profile.groupId &&
        widget.storage.getUserProfile().groupId == id;
    _pending = true;
    try {
      final fresh = await widget.api.getSchedule(id);
      if (!current()) return;
      if (fresh['scheduleData'] is! Map) {
        throw const FormatException('Нет расписания');
      }
      await widget.storage.saveScheduleCache(id, fresh);
      if (!current()) return;
      _isOffline = false;
      _applyScheduleData(widget.storage.getScheduleCache(id) ?? fresh);
      PushService.retryAudience(widget.storage);
      _syncDeviceProfile();
    } catch (_) {
      if (current()) {
        setState(() {
          _isOffline = true;
          _isLoading = false;
        });
      }
    } finally {
      if (request == _request) _pending = false;
    }
  }

  void _applyScheduleData(Map<String, dynamic> data) {
    final siteWeek = int.tryParse(data['weekNumber']?.toString() ?? '1') ?? 1;
    final rTime = _getRubtsovskTime();
    final realWeekday = rTime.weekday; // 1 = Monday .. 6 = Saturday, 7 = Sunday

    setState(() {
      _scheduleJson = data;
      _isLoading = false;
      if (!_userSelectedManually) {
        if (realWeekday > 6) {
          // Воскресенье: открываем расписание на понедельник следующей учебной недели
          _selectedDay = 1;
          _selectedWeek = (siteWeek == 1) ? 2 : 1;
        } else {
          _selectedDay = realWeekday;
          _selectedWeek = siteWeek;
        }
      }
    });

    WidgetService.updateWidgetData(profile: _profile, scheduleJson: data);
    _checkScheduleNotifications();
  }

  Future<void> _changeGroup() async {
    final selected = await Navigator.push<GroupItem>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            GroupPickerScreen(storage: widget.storage, api: widget.api),
      ),
    );

    if (selected != null && mounted) {
      setState(() {
        _profile =
            _profile.copyWith(groupId: selected.id, groupName: selected.name);
        _isLoading = true;
        _scheduleJson = null;
        _isOffline = false;
        _request++;
      });
      await widget.storage.saveUserProfile(_profile);
      if (!mounted || selected.id != _profile.groupId) return;

      // Фоновая синхронизация с ботом при наличии авторизации
      if (_profile.authToken != null) {
        widget.api.syncProfile(
          authToken: _profile.authToken!,
          groupId: selected.id,
          groupName: selected.name,
        );
      }
      _syncDeviceProfile();

      await _initSchedule();
    }
  }

  void _setSubgroup(int sg) {
    setState(() {
      _profile = _profile.copyWith(subgroup: sg);
    });
    widget.storage
        .saveSubgroup(sg)
        .then((_) => NotificationService.refresh(widget.storage));

    if (_profile.authToken != null) {
      widget.api.syncProfile(
        authToken: _profile.authToken!,
        subgroup: sg,
      );
    }
    _syncDeviceProfile();

    WidgetService.updateWidgetData(
        profile: _profile, scheduleJson: _scheduleJson);
  }

  String _calculateLiveStatus(
      Map<String, dynamic> dayMap, Map<String, dynamic> paraTimes) {
    final rTime = _getRubtsovskTime();
    final curMins = rTime.hour * 60 + rTime.minute;

    final sortedKeys = dayMap.keys
        .map((k) => int.tryParse(k) ?? 0)
        .where((n) => n > 0)
        .toList()
      ..sort();
    if (sortedKeys.isEmpty) return 'Пар на сегодня нет';

    ParaTime? ongoing;
    int? ongoingNum;
    ParaTime? next;
    int? nextNum;

    for (var pNum in sortedKeys) {
      final t = ParaTime.parse(paraTimes[pNum.toString()], pNum);
      if (t.startMinutes <= curMins && curMins < t.endMinutes) {
        ongoing = t;
        ongoingNum = pNum;
        break;
      } else if (curMins < t.startMinutes && next == null) {
        next = t;
        nextNum = pNum;
      }
    }

    if (ongoing != null) {
      final rem = ongoing.endMinutes - curMins;
      return 'Идет $ongoingNum пара (до ${ongoing.endStr}, осталось $rem мин)';
    } else if (next != null) {
      final firstNum = sortedKeys.first;
      final firstTime =
          ParaTime.parse(paraTimes[firstNum.toString()], firstNum);
      if (curMins < firstTime.startMinutes) {
        final rem = firstTime.startMinutes - curMins;
        return 'Занятия не начались. $firstNum пара в ${firstTime.startStr} (через $rem мин)';
      } else {
        final rem = next.startMinutes - curMins;
        return 'Перемена (до ${next.startStr}, осталось $rem мин). След: $nextNum пара';
      }
    } else {
      return 'Все пары на сегодня завершены';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final exams = (_scheduleJson?['exams'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final scheduleMap = _scheduleJson?['scheduleData'] as Map<String, dynamic>?;
    final weekMap =
        scheduleMap?[_selectedWeek.toString()] as Map<String, dynamic>?;
    final dayMap =
        lessonsFor(weekMap?[_selectedDay.toString()], _profile.subgroup);
    final paraTimes =
        _scheduleJson?['paraTimes'] as Map<String, dynamic>? ?? {};

    final rTime = _getRubtsovskTime();
    final realWeekday = rTime.weekday; // 1=Пн .. 6=Сб, 7=Вс
    final siteWeek =
        int.tryParse(_scheduleJson?['weekNumber']?.toString() ?? '1') ?? 1;
    final isToday = (realWeekday <= 6 &&
        _selectedWeek == siteWeek &&
        _selectedDay == realWeekday);
    final isSunday = (realWeekday == 7);
    final isSaturday = (realWeekday == 6);

    final curMins = rTime.hour * 60 + rTime.minute;
    final sortedKeys = dayMap.keys
        .map((k) => int.tryParse(k) ?? 0)
        .where((n) => n > 0)
        .toList()
      ..sort();

    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: InkWell(
          onTap: _changeGroup,
          borderRadius: BorderRadius.circular(28),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                    child: Text(
                  _profile.groupName ?? 'Выбрать группу',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 18),
                )),
                const SizedBox(width: 4),
                const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
              ],
            ),
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  child: SlidingSelector(
                    labels: const ['I нед', 'II нед'],
                    selectedIndex: _selectedWeek - 1,
                    onSelected: (index) => setState(() {
                      _selectedWeek = index + 1;
                      _userSelectedManually = true;
                    }),
                  ),
                )),
          ),
        ),
        actions: [
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.people_alt_outlined),
            tooltip: 'Преподаватели',
            onPressed: () => _showTeachersCatalogModal(context),
          ),
          IconButton(
            icon: const Icon(Icons.access_time_rounded),
            tooltip: 'Звонки',
            onPressed: () {
              Navigator.push(
                  context, MaterialPageRoute(builder: (_) => const BellsScreen()));
            },
          ),
          IconButton(
            icon: const Icon(Icons.settings_rounded),
            tooltip: 'Настройки и профиль',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      SettingsScreen(storage: widget.storage, api: widget.api),
                ),
              );
              if (mounted) {
                final updated = widget.storage.getUserProfile();
                if (updated.groupId != _profile.groupId ||
                    updated.subgroup != _profile.subgroup) {
                  setState(() {
                    _profile = updated;
                    _isLoading = true;
                  });
                  _initSchedule();
                } else {
                  setState(() {
                    _profile = updated;
                  });
                }
              }
            },
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: Column(
            children: [
              if (exams.isNotEmpty)
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextButton.icon(
                      icon: const Icon(Icons.event_note_rounded),
                      label: Text('Сессия · ${exams.length}'),
                      onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        useSafeArea: true,
                        showDragHandle: true,
                        builder: (_) => ExamScheduleSheet(exams: exams),
                      ),
                    ),
                  ),
                ),
              // Полоса выбора дней недели
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: List.generate(6, (idx) {
                    final dayNum = idx + 1;
                    final isSelected = _selectedDay == dayNum;
                    final isCurrentRealDay = (realWeekday == dayNum);

                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: InkWell(
                          onTap: () => setState(() {
                            _selectedDay = dayNum;
                            _userSelectedManually = true;
                          }),
                          borderRadius:
                              BorderRadius.circular(isSelected ? 12 : 24),
                          child: AnimatedContainer(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 300),
                            curve: Curves.easeOutCubic,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? Theme.of(context).colorScheme.primary
                                  : (Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerLow),
                              borderRadius:
                                  BorderRadius.circular(isSelected ? 12 : 24),
                              border: Border.all(
                                color: isSelected
                                    ? Theme.of(context).colorScheme.primary
                                    : (Theme.of(context)
                                        .colorScheme
                                        .outlineVariant),
                              ),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  _dayNames[idx],
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: isSelected
                                        ? Theme.of(context)
                                            .colorScheme
                                            .onPrimary
                                        : (isDark
                                            ? Colors.grey[300]
                                            : Colors.grey[800]),
                                  ),
                                ),
                                if (isCurrentRealDay) ...[
                                  const SizedBox(height: 3),
                                  Container(
                                    width: 4,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isSelected
                                          ? Theme.of(context)
                                              .colorScheme
                                              .onPrimary
                                          : Theme.of(context)
                                              .colorScheme
                                              .primary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),

              // Предупреждение об офлайн-режиме работы
              if (_isOffline && _scheduleJson != null)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .tertiary
                        .withOpacity(0.14),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                        color: Theme.of(context)
                            .colorScheme
                            .tertiary
                            .withOpacity(0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.wifi_off_rounded,
                          size: 18,
                          color: Theme.of(context).colorScheme.tertiary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Офлайн · сохранено ${_scheduleJson?['_savedAt']?.toString().substring(0, 16).replaceFirst('T', ' ') ?? ''}",
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.tertiary,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _fetchFreshSchedule,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Повторить',
                            style:
                                TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),

              // Плашка статуса для сегодняшнего дня или выходных
              if (isToday && _scheduleJson != null)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.primary.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _calculateLiveStatus(dayMap, paraTimes),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else if (_scheduleJson != null && isSunday && _selectedDay == 1)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .tertiary
                        .withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.weekend_rounded,
                          size: 18,
                          color: Theme.of(context).colorScheme.tertiary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Сегодня воскресенье (выходной) • Показан понедельник (${_selectedWeek == 2 ? 'II' : 'I'} нед)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.tertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else if (_scheduleJson != null && isSaturday && _selectedDay == 6 && sortedKeys.isEmpty)
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .tertiary
                        .withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.event_available_rounded,
                          size: 18,
                          color: Theme.of(context).colorScheme.tertiary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Сегодня суббота • По расписанию пар нет (выходной день)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.tertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Список пар на выбранный день
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _scheduleJson == null
                        ? Center(
                            child: SingleChildScrollView(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                const Text('Не удалось загрузить расписание',
                                    textAlign: TextAlign.center),
                                FilledButton.icon(
                                    onPressed: () {
                                      setState(() => _isLoading = true);
                                      _fetchFreshSchedule();
                                    },
                                    icon: const Icon(Icons.refresh),
                                    label: const Text('Повторить'))
                              ])))
                        : sortedKeys.isEmpty
                            ? RefreshIndicator(
                                onRefresh: _fetchFreshSchedule,
                                child: LayoutBuilder(
                                  builder: (context, constraints) =>
                                      SingleChildScrollView(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                          minHeight: constraints.maxHeight),
                                      child: Center(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(Icons.event_busy_rounded,
                                                size: 54,
                                                color: Colors.grey[400]),
                                            const SizedBox(height: 12),
                                            Text(
                                              _selectedDay == 6
                                                  ? 'В субботу занятий нет (выходной)'
                                                  : 'В этот день занятий нет',
                                              style: const TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.bold),
                                            ),
                                            if (_selectedDay == 6) ...[
                                              const SizedBox(height: 12),
                                              OutlinedButton.icon(
                                                onPressed: () {
                                                  setState(() {
                                                    _selectedDay = 1;
                                                    _selectedWeek =
                                                        (_selectedWeek == 1)
                                                            ? 2
                                                            : 1;
                                                    _userSelectedManually =
                                                        true;
                                                  });
                                                },
                                                icon: const Icon(
                                                    Icons
                                                        .calendar_today_rounded,
                                                    size: 16),
                                                label: const Text(
                                                    'Открыть понедельник'),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            : RefreshIndicator(
                                onRefresh: _fetchFreshSchedule,
                                child: ListView.builder(
                                  padding:
                                      const EdgeInsets.only(top: 6, bottom: 16),
                                  itemCount: sortedKeys.length,
                                  itemBuilder: (context, idx) {
                                    final pNum = sortedKeys[idx];
                                    final itemJson = dayMap[pNum.toString()]
                                        as Map<String, dynamic>;
                                    final item =
                                        ParaItem.fromJson(pNum, itemJson);
                                    final timeInfo = ParaTime.parse(
                                        paraTimes[pNum.toString()], pNum);

                                    bool isOngoing = false;
                                    bool isNext = false;
                                    bool isCompleted = false;

                                    if (isToday) {
                                      if (curMins >= timeInfo.endMinutes) {
                                        isCompleted = true;
                                      } else if (timeInfo.startMinutes <=
                                              curMins &&
                                          curMins < timeInfo.endMinutes) {
                                        isOngoing = true;
                                      } else if (curMins <
                                              timeInfo.startMinutes &&
                                          (idx == 0 ||
                                              curMins >=
                                                  ParaTime.parse(
                                                          paraTimes[sortedKeys[
                                                                  idx - 1]
                                                              .toString()],
                                                          sortedKeys[idx - 1])
                                                      .endMinutes)) {
                                        isNext = true;
                                      }
                                    }

                                    return ParaCard(
                                      item: item,
                                      timeInfo: timeInfo,
                                      isOngoing: isOngoing,
                                      isNext: isNext,
                                      isCompleted: isCompleted,
                                      activeSubgroup: _profile.subgroup,
                                      onTeacherTap: (teacher, post) =>
                                          _showTeacherModal(
                                              context, teacher, post),
                                    );
                                  },
                                ),
                              ),
              ),

              // Переключатель подгруппы внизу с учетом безопасного отступа iOS и Android
              Container(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                child: SafeArea(
                  top: false,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                    ),
                    child: SlidingSelector(
                      labels: const ['Все подгруппы', '1 п/г', '2 п/г'],
                      selectedIndex: _profile.subgroup,
                      onSelected: _setSubgroup,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showTeacherModal(BuildContext context, String teacher, String? post) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => TeacherModalSheet(
        teacher: teacher,
        post: post,
        api: widget.api,
      ),
    );
  }

  void _showTeachersCatalogModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => TeachersCatalogSheet(
        api: widget.api,
        onTeacherSelected: (teacher, post) {
          Navigator.of(ctx).pop();
          _showTeacherModal(context, teacher, post);
        },
      ),
    );
  }
}
