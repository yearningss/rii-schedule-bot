// Единые правила отбора занятий для экрана, напоминаний и виджетов.
Map<String, dynamic> lessonsFor(Map? day, int subgroup,
    {bool compact = false}) {
  final result = <String, dynamic>{};
  day?.forEach((key, raw) {
    if (raw is! Map || (int.tryParse('$key') ?? 0) <= 0) return;
    if (raw['isDouble'] != true) {
      result['$key'] = raw;
      return;
    }
    final slots = [1, 2]
        .where((i) =>
            (subgroup == 0 || subgroup == i) &&
            ['subj', 'aud'].any((field) =>
                (raw['$field$i']?.toString().trim() ?? '').isNotEmpty))
        .toList();
    if (slots.isEmpty) return;
    if (!compact) {
      result['$key'] = raw;
      return;
    }
    result['$key'] = <String, dynamic>{
      'isDouble': false,
      for (final field in ['subj', 'aud', 'teacher', 'type'])
        '${field}1': slots
            .map((i) {
              final text = raw['$field$i']?.toString().trim() ?? '';
              if (text.isEmpty && field != 'subj') return '';
              final value = text.isEmpty ? 'Занятие' : text;
              return subgroup == 0 ? '$i п/г: $value' : value;
            })
            .where((s) => s.isNotEmpty)
            .join(' · ')
    };
  });
  return result;
}

DateTime instituteNow() => DateTime.now().toUtc().add(const Duration(hours: 7));

Map<String, dynamic> datedSchedule(Map<String, dynamic> data, DateTime now) {
  final stamp = DateTime.tryParse(data['_savedAt']?.toString() ?? '');
  if (stamp == null) return data;
  DateTime monday(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day - d.weekday + 1);
  final weeks = monday(now).difference(monday(stamp)).inDays ~/ 7;
  final week = int.tryParse(
          data['_originalWeek']?.toString() ?? data['weekNumber'].toString()) ??
      1;
  return {
    ...data,
    '_originalWeek': week,
    'weekNumber': weeks.isOdd ? 3 - week : week
  };
}
