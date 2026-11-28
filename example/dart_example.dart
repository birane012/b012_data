// -----------------------------------------------------------------------------
// b012_data without Flutter (2.1.0+1): a command-line program, a server or a
// plain Dart test keeps its data in SQLite with the same DataAccess API.
//
// Run it with the `dart` command of a Flutter SDK:
//
//   dart run example/dart_example.dart
//
// b012_data depends on Flutter (for DiscData), so a standalone Dart SDK
// cannot resolve it; nothing of Flutter is loaded when the program runs.
// -----------------------------------------------------------------------------

import 'dart:io';

import 'package:b012_data/b012_data_dart.dart';

/// A task of a to-do list.
class Task {
  Task([this.id, this.title, this.done, this.due]);

  int? id;
  String? title;
  bool? done;
  DateTime? due;

  MapEntry<String, bool> get pKeyAuto => const MapEntry('id', true);

  List<String> get notNulls => const <String>['title', 'done'];

  Map<String, List<String>> get indexes => const <String, List<String>>{
    'task_due': <String>['due'],
  };

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id ?? ColumnType.int,
    'title': title ?? ColumnType.String,
    'done': done ?? ColumnType.bool,
    'due': due ?? ColumnType.DateTime,
  };

  Task.fromMap(Map<String, Object?> json) {
    id = json['id'] as int?;
    title = json['title'] as String?;
    done = boolean(json['done']) as bool?;
    due = dateTime(json['due'] as String?);
  }

  Task fromMap(Map<String, Object?> json) => Task.fromMap(json);
}

Future<void> main() async {
  // The databases go to this folder (the current directory by default).
  final Directory folder = await Directory.systemTemp.createTemp('b012_');
  setDatabasesDirectory(folder.path);
  final DataAccess da = DataAccess.instance..registerEntity<Task>('task');

  try {
    await da.insertObjetList(<Task>[
      Task(null, 'Write the report', false, DateTime(2026, 12, 1)),
      Task(null, 'Call the bank', false, DateTime(2026, 11, 30)),
      Task(null, 'Renew the domain', true, DateTime(2026, 11, 2)),
    ]);

    final List<Task> todo = await da.query<Task>(
      Task(),
      where: 'done = ?',
      whereArgs: <Object?>[false],
      orderBy: 'due',
    );
    for (final Task task in todo) {
      stdout.writeln('[ ] ${task.title} (due ${task.due})');
    }

    await da.updateSomeColumnsOf<Task>(
      <String>['done'],
      <String>['title'],
      <Object>[true, 'Call the bank'],
    );
    final int left = await da.countElementsOf<Task>(
      afterWhere: 'done = ?',
      whereArgs: <Object?>[false],
    );
    stdout.writeln('$left task left, database in ${folder.path}');
  } finally {
    await da.closeDB();
    await folder.delete(recursive: true);
  }
}
