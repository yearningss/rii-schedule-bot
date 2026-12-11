import 'package:flutter/material.dart';

// Сессия общая для обеих недель и не фильтруется по подгруппам.
class ExamScheduleSheet extends StatelessWidget {
  final List<Map<String, dynamic>> exams;

  const ExamScheduleSheet({super.key, required this.exams});

  String _sortKey(Map<String, dynamic> exam) {
    final parts = (exam['date'] ?? '').toString().split('.');
    final date = parts.length == 3
        ? '${parts[2].length == 2 ? '20${parts[2]}' : parts[2]}-${parts[1].padLeft(2, '0')}-${parts[0].padLeft(2, '0')}'
        : '9999';
    return '$date ${(exam['time'] ?? '').toString().padLeft(5, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final sorted = [...exams]
      ..sort((a, b) => _sortKey(a).compareTo(_sortKey(b)));
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Column(
          children: [
            ListTile(
              title: Text('Сессия',
                  style: Theme.of(context).textTheme.headlineSmall),
              trailing: IconButton(
                tooltip: 'Закрыть',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: sorted.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (context, index) {
                  final exam = sorted[index];
                  final date = exam['date'] ?? 'Дата уточняется';
                  final time = exam['time'] ?? 'Время уточняется';
                  final room = (exam['aud'] ?? '').toString();
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('$date · $time',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            )),
                        const SizedBox(height: 8),
                        Text((exam['subj'] ?? 'Предмет уточняется').toString(),
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 4),
                        Text([
                          exam['type'],
                          room.isEmpty ? 'Аудитория уточняется' : 'ауд. $room'
                        ]
                            .where((value) =>
                                value != null && value.toString().isNotEmpty)
                            .join(' · ')),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
