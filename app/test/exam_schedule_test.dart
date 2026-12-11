import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rii_schedule/widgets/exam_schedule_sheet.dart';

void main() {
  testWidgets('Сессия сортируется по дате и сохраняет консультации', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: ExamScheduleSheet(exams: [
        {'date': '22.12.26', 'time': '9:00', 'subj': 'Экзамен', 'type': 'экзамен', 'aud': '412'},
        {'date': '21.12.26', 'time': '15:00', 'subj': 'Консультация', 'type': 'консультация'},
      ]),
    )));
    expect(tester.getTopLeft(find.text('Консультация')).dy,
        lessThan(tester.getTopLeft(find.text('Экзамен')).dy));
    expect(find.text('консультация · Аудитория уточняется'), findsOneWidget);
    expect(find.text('экзамен · ауд. 412'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
