/// Objects persisted in SQLite without writing SQL: [DataAccess] creates the
/// table of each entity class and every CRUD statement, on Android, iOS,
/// Linux, macOS, Windows and in a browser. Also: transactions, migrations,
/// bound values, optional encryption. See the package README.
library;

import 'dart:async';
import 'dart:math';

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'src/backend.dart';
import 'src/hooks.dart' if (dart.library.ui) 'src/flutter_hooks.dart';

import 'src/column_type.dart';
import 'src/encryption.dart';
import 'src/executor.dart';
import 'src/schema.dart';
import 'src/sql.dart';

export 'src/column_type.dart';

/// Whether the code runs in a browser (as Flutter's `kIsWeb`).
const bool _kIsWeb = bool.fromEnvironment('dart.library.js_interop');

/// Receives every error that a method turns into `false`, `null` or `[]`
/// outside strict mode.
typedef B012ErrorHandler = void Function(Object error, StackTrace stack);

/// High-level API for persisting Dart objects into a local SQLite database.
///
/// [DataAccess] is a singleton: always access it through [DataAccess.instance].
/// It abstracts the differences between mobile platforms (Android, iOS, macOS),
/// which use the native `sqflite` plugin, and desktop platforms (Linux, Windows),
/// which use `sqflite_common_ffi`.
///
/// Entities exposed to this API are plain Dart classes that declare:
///   * A `toMap()` method returning a `Map<String, dynamic>`.
///   * A named constructor `fromMap(Map<String, Object?>)`.
///   * An instance method `fromMap(Map<String, Object?>)` used by generic getters.
///   * Optional getters: `pKeyAuto`, `notNulls`, `uniques`, `checks`, `defaults`, `fKeys`.
///
/// Filters passed as `afterWhere` text are inserted as is after `WHERE`:
/// never build them from user input. Put `?` placeholders in them and pass
/// the values in `whereArgs` instead.
///
/// See the package README for a complete usage example.
class DataAccess {
  DataAccess._internal() {
    EncryptionHooks.fileKey = _fileKey;
  }

  /// Global singleton instance.
  static final DataAccess instance = DataAccess._internal();

  final Backend _backend = createBackend();

  /// When `true`, methods that report a failure as `false`, `null` or `[]`
  /// throw the real error instead. "Nothing found" is still `null` or `[]`.
  /// Defaults to `false`, the 2.0.3 behaviour.
  bool strict = false;

  /// Receives every error turned into `false`, `null` or `[]` outside strict
  /// mode (the error is also printed with `debugPrint` under Flutter, `print` otherwise, as before).
  B012ErrorHandler? onError;

  Future<OpenedDatabase>? _opening;
  final Set<String> _knownTables = <String>{};
  Future<void> _tableLock = Future<void>.value();
  int _openCount = 0;
  String? _key;
  Uint8List? _fileKeyCache;
  final Map<Type, String> _registry = <Type, String>{};
  static final Object _txKey = Object();

  /// When `true`, a column added to an entity is added to its table the first
  /// time the table is used (`ALTER TABLE ... ADD COLUMN`: type, `DEFAULT`,
  /// boolean `CHECK`; `NOT NULL` only together with a `DEFAULT`). Columns are
  /// never dropped or renamed. Defaults to `false`.
  bool autoAddColumns = false;

  /// When `true`, `PRAGMA foreign_keys = ON` is set when the database opens,
  /// so the `fKeys` of the entities are enforced. Set it before the first
  /// access (or call [closeDB] to apply it). Defaults to `false`, because
  /// enforcing them could break an application that inserts a child before
  /// its parent.
  bool enforceForeignKeys = false;

  /// Versioned migrations, run when the database opens: each step `n` above
  /// the database version (`PRAGMA user_version`) runs once, in increasing
  /// order, in its own transaction, which then sets the version to `n`. The
  /// [DataAccess] methods called inside a step take part in its transaction.
  /// A failing step is rolled back and makes the opening fail. Set them
  /// before the first access.
  Map<int, Future<void> Function()> migrations =
      <int, Future<void> Function()>{};

  /// The table of the entity class [T] is [tableName] instead of the class
  /// name. Every method follows it, whether it receives an instance or only
  /// the type [T]. Register before using the entity; recommended when the
  /// application is obfuscated, since class names then change from one build
  /// to the next.
  void registerEntity<T>(String tableName) => _registry[T] = tableName;

  /// In a browser, the WebAssembly SQLite to load, relative to the page.
  /// Defaults to `sqlite3mc.wasm` (SQLite3MultipleCiphers, which also opens
  /// unencrypted databases). `dart run b012_data:setup_web` puts it in the
  /// application's `web/` folder.
  Uri? webSqliteWasmUri;

  /// Whether the application database is opened with an encryption key.
  bool get encryptionEnabled => _key != null;

  /// Opens the application database with [key] from now on (`null`: no
  /// key). The database currently open is closed; the next access reopens
  /// it.
  ///
  /// * A new database is created encrypted (SQLite3MultipleCiphers).
  /// * An existing encrypted database opens only with its key; a wrong key
  ///   throws a [StateError].
  /// * An existing unencrypted database is refused with a [StateError]:
  ///   call [encryptDatabase] to encrypt it in place.
  /// * The engine is checked first: if it does not encrypt, opening throws
  ///   a [StateError] explaining what to add to the application's
  ///   `pubspec.yaml`. A database is never created in plaintext by mistake.
  ///
  /// On Android and iOS an encrypted database goes through the SQLite
  /// bundled by `package:sqlite3`, not the system one. The key is never
  /// stored by b012_data: the application provides it at each start. Files
  /// saved by name with `DiscData` are encrypted too (AES-256-GCM).
  Future<void> useEncryptionKey(String? key) async {
    _key = key;
    await closeDB();
  }

  /// Encrypts in place, with [key], the unencrypted application database
  /// and the files `DiscData` saved by name (it keeps their list), then
  /// keeps using [key]. Files saved by name before 2.1 are not in that list:
  /// pass their names in [alsoFiles]. Nothing else in the files folder is
  /// touched (on Android it is shared with other plugins). Safe to call
  /// again after an interruption: what is already encrypted is kept, the
  /// rest is encrypted.
  Future<void> encryptDatabase(
    String key, {
    Iterable<String> alsoFiles = const <String>[],
  }) async {
    final String name = await _currentDatabaseName();
    _key = key;
    await closeDB();
    await _backend.encryptInPlace(name, key, _options);
    b012PrepareFiles();
    await EncryptionHooks.encryptExistingFiles?.call(alsoFiles);
  }

  /// Changes the key of the encrypted application database. Files keep
  /// their own key, stored inside the encrypted database, so they need no
  /// rewriting.
  Future<void> changeEncryptionKey(String newKey) async {
    if (_key == null) {
      throw StateError(
        'No encryption key in use: call useEncryptionKey first.',
      );
    }
    if (_scope != null) {
      throw StateError('The key cannot change inside a transaction.');
    }
    await (await _open()).executor.execute(
      'PRAGMA rekey = ${sqlLiteral(newKey)}',
    );
    _key = newKey;
  }

  /// The key of the files: random, kept in the encrypted database, loaded
  /// (or created) when it opens — outside any transaction of the
  /// application, so that a rollback can never lose it.
  Future<Uint8List?> _fileKey() async {
    if (_key == null) return null;
    final Uint8List? cached = _fileKeyCache;
    if (cached != null) return cached;
    await _open();
    return _fileKeyCache;
  }

  static Future<Uint8List> _loadFileKey(SqlExecutor executor) async {
    await executor.execute(
      'CREATE TABLE IF NOT EXISTS b012_meta (k TEXT PRIMARY KEY, v BLOB)',
    );
    final List<Map<String, Object?>> rows = await executor.select(
      "SELECT v FROM b012_meta WHERE k = 'files'",
    );
    if (rows.isNotEmpty) {
      return Uint8List.fromList(rows.first['v']! as List<int>);
    }
    final Random random = Random.secure();
    final Uint8List key = Uint8List.fromList(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    await executor.insert(
      "INSERT INTO b012_meta (k, v) VALUES ('files', ?)",
      <Object?>[key],
    );
    return key;
  }

  /// Forgets every registration (tests only).
  @visibleForTesting
  void debugClearRegistry() => _registry.clear();

  /// Number of times the application database was opened (for tests).
  @visibleForTesting
  int get debugOpenCount => _openCount;

  void _report(String where, Object error, StackTrace stack) {
    b012Trace('$where failed: $error\n$stack');
    onError?.call(error, stack);
  }

  /// Runs [body]; outside strict mode an error is reported and [fallback]
  /// returned, as 2.0.3 did.
  Future<R> _guard<R>(
    String where,
    R fallback,
    Future<R> Function() body,
  ) async {
    try {
      return await body();
    } catch (e, s) {
      if (strict || _scope != null) rethrow;
      _report(where, e, s);
      return fallback;
    }
  }

  OpenOptions get _options =>
      OpenOptions(key: _key, webWasmUri: webSqliteWasmUri);

  Future<OpenedDatabase> _open() {
    return _opening ??= _openApplicationDatabase().catchError((Object e) {
      _opening = null;
      throw e;
    });
  }

  Future<OpenedDatabase> _openApplicationDatabase({String? name}) async {
    final String dbName = name ?? await _currentDatabaseName();
    final OpenedDatabase opened = await _backend.open(dbName, _options);
    try {
      if (enforceForeignKeys) {
        await opened.executor.execute('PRAGMA foreign_keys = ON');
      }
      if (_key != null) _fileKeyCache = await _loadFileKey(opened.executor);
      await _runMigrations(opened.executor);
    } catch (_) {
      await opened.close();
      rethrow;
    }
    _openCount++;
    return opened;
  }

  Future<void> _runMigrations(SqlExecutor executor) async {
    if (migrations.isEmpty) return;
    final Object? version = (await executor.select(
      'PRAGMA user_version',
    )).first['user_version'];
    final int current = version is int ? version : 0;
    final List<int> steps =
        migrations.keys.where((int step) => step > current).toList()..sort();
    for (final int step in steps) {
      _TxScope? scope;
      try {
        await executor.transaction((SqlExecutor tx) async {
          // Read again inside the transaction: another opening may have
          // applied this step meanwhile.
          final Object? now = (await tx.select(
            'PRAGMA user_version',
          )).first['user_version'];
          if (now is int && now >= step) return;
          scope = _TxScope(tx);
          await runZoned(
            () => migrations[step]!(),
            zoneValues: <Object, Object>{_txKey: scope!},
          );
          await tx.execute('PRAGMA user_version = $step');
        });
      } finally {
        scope?.active = false;
      }
    }
  }

  Future<String> _currentDatabaseName() async =>
      await _backend.readPointer() ?? 'sqlf_easy.db';

  /// The transaction the current code runs in — only while it is running:
  /// work started inside a transaction and finished after it uses the
  /// database normally.
  _TxScope? get _scope {
    final _TxScope? scope = Zone.current[_txKey] as _TxScope?;
    return scope != null && scope.active ? scope : null;
  }

  Future<SqlExecutor> _executor() async =>
      _scope?.executor ?? (await _open()).executor;

  String _tableOf(Object entity) =>
      _registry[entity.runtimeType] ?? _unregistered(entity.runtimeType);

  String _tableFor<T>() => _registry[T] ?? _unregistered(T);

  /// The class name, as in 2.0.3 — except in a browser, where release builds
  /// shorten class names: a table named after its class would change with an
  /// update of the application.
  String _unregistered(Type type) {
    if (_kIsWeb) {
      throw StateError(
        'In a browser every entity must be registered, for instance '
        "DataAccess.instance.registerEntity<Person>('person'): release builds "
        'shorten class names, so a table named after its class would change '
        'with an update ($type is not registered).',
      );
    }
    return type.toString();
  }

  /// Runs [action] in a transaction: everything or nothing. The [DataAccess]
  /// methods called inside [action] take part in it; a transaction started
  /// inside a transaction joins it. Inside a transaction a failing method
  /// throws instead of returning `false` (even outside [strict] mode), so
  /// that every change is rolled back; the error is rethrown.
  Future<R> transaction<R>(Future<R> Function() action) async {
    if (_scope != null) return action();
    final SqlExecutor executor = (await _open()).executor;
    _TxScope? scope;
    try {
      final R result = await executor.transaction((SqlExecutor tx) {
        scope = _TxScope(tx);
        return runZoned(
          () => action(),
          zoneValues: <Object, Object>{_txKey: scope!},
        );
      });
      _knownTables.addAll(scope!.createdTables);
      return result;
    } finally {
      scope?.active = false;
    }
  }

  /// Opens (or returns the already opened) application database.
  ///
  /// The database name is read from a small text file stored at
  /// `<databasesPath>/dbName`. If the file does not exist, the default
  /// name `sqlf_easy.db` is used. The file is created/updated by [changeDB].
  /// Concurrent first calls share one opening.
  ///
  /// On Windows and Linux the base lives in the application support folder;
  /// a base left by 2.0.3 under the current directory is found and kept
  /// where it is.
  Future<Database> get db async {
    final Database? database = (await _open()).database;
    if (database == null) {
      throw UnsupportedError(
        'DataAccess.db is not available in a browser: use the DataAccess methods.',
      );
    }
    return database;
  }

  /// Opens a database located at [dbPath] and returns it.
  ///
  /// This does NOT replace the cached application database returned by [db].
  Future<Database> openDB(String dbPath) => _backend.openRaw(dbPath);

  /// Deletes the database file located at [dbPath].
  Future<void> dropDB(String dbPath) => _backend.delete(dbPath, _options);

  /// Switches the application database to [newDBName].
  ///
  /// * If [newDBName] already exists it is opened and becomes the current
  ///   application database until the next call to [changeDB].
  /// * Otherwise it is created, opened and becomes the current database.
  ///
  /// The name (with the `.db` suffix appended if missing) is persisted to disk
  /// so that subsequent calls to [db] return the same database. When the
  /// opening fails (a failing migration, a wrong key), the error is thrown
  /// and the following accesses fail the same way: call [closeDB] before
  /// trying again.
  Future<void> changeDB(String? newDBName) async {
    if (newDBName == null || newDBName.isEmpty) {
      b012Trace('changeDB called with a null or empty name.');
      return;
    }

    final String correctedName = newDBName.endsWith('.db')
        ? newDBName
        : '$newDBName.db';

    await _backend.writePointer(correctedName);

    await closeDB();
    final Future<OpenedDatabase> opening = _openApplicationDatabase(
      name: correctedName,
    );
    _opening = opening;
    await opening;
    b012Trace('Database successfully changed to $correctedName');
  }

  /// Closes the current application database (if any). The table-creation
  /// lock is reset with it: a creation still pending belonged to the closed
  /// database, and one that can never finish (its zone was abandoned, as when
  /// a widget test ends mid-creation) must not block the next database.
  Future<void> closeDB() async {
    final Future<OpenedDatabase>? opening = _opening;
    _opening = null;
    _knownTables.clear();
    _tableLock = Future<void>.value();
    _fileKeyCache = null;
    if (opening == null) return;
    try {
      await (await opening).close();
    } catch (_) {
      // An opening that failed has nothing to close.
    }
  }

  Map<String, dynamic> _rowOf(Object object) =>
      mapToUse((object as dynamic).toMap() as Map<String, dynamic>);

  Future<int> _insertRow(
    SqlExecutor executor,
    String table,
    Object object, {
    bool orReplace = false,
  }) {
    final Map<String, dynamic> row = _rowOf(object);
    final String columns = row.keys.map(quoteIdentifier).join(', ');
    final String marks = List<String>.filled(row.length, '?').join(', ');
    return executor.insert(
      'INSERT${orReplace ? ' OR REPLACE' : ''} INTO ${quoteIdentifier(table)} '
      '($columns) VALUES ($marks)',
      row.values.map(toSqlValue).toList(),
    );
  }

  /// Inserts [object] into its corresponding table.
  ///
  /// The table is created on first use if it does not exist yet.
  /// Returns `true` if exactly one row was inserted, `false` otherwise
  /// (null object, missing/renamed columns, constraint violation, ...).
  ///
  /// With [orReplace], a row having the same primary key (or the same value
  /// in a unique column) is replaced (`INSERT OR REPLACE`).
  Future<bool> insertObjet(Object? object, {bool orReplace = false}) async {
    if (object == null) return false;
    await createTableIfNotExists(object);
    return _guard('insertObjet', false, () async {
      final String table = _tableOf(object);
      try {
        return await _insertRow(
              await _executor(),
              table,
              object,
              orReplace: orReplace,
            ) >
            0;
      } on DatabaseException catch (e) {
        // A table dropped behind the package's back (raw SQL): recreate it,
        // as 2.0.3 did by looking it up before every insert.
        if (!e.isNoSuchTableError()) rethrow;
        _knownTables.remove(table);
        await createTableIfNotExists(object);
        return await _insertRow(
              await _executor(),
              table,
              object,
              orReplace: orReplace,
            ) >
            0;
      }
    });
  }

  /// Inserts a list of entity objects into their corresponding table.
  ///
  /// * All objects must be instances of the same entity class.
  /// * Returns `true` if every row was inserted successfully, `false` otherwise
  ///   (null/empty list, missing column, constraint violation, ...).
  /// * As in 2.0.3, rows inserted before a failing row are kept; call it
  ///   inside [transaction] for all-or-nothing.
  /// * With [orReplace], rows having the same key are replaced.
  Future<bool> insertObjetList(
    List<Object?>? objectlist, {
    bool orReplace = false,
  }) async {
    if (objectlist == null || objectlist.isEmpty) return false;
    final Object? first = objectlist.first;
    if (first == null) return false;

    final String table = _tableOf(first);
    await createTableIfNotExists(first);

    final SqlExecutor executor = await _executor();
    for (int attempt = 0; ; attempt++) {
      try {
        return await executor.transaction((SqlExecutor tx) async {
          for (final Object? object in objectlist) {
            if (object == null) continue;
            try {
              final int rowId = await _insertRow(
                tx,
                table,
                object,
                orReplace: orReplace,
              );
              if (rowId <= 0) return false;
            } catch (e, s) {
              if (strict ||
                  _scope != null ||
                  (e is DatabaseException && e.isNoSuchTableError())) {
                rethrow;
              }
              _report('insertObjetList', e, s);
              return false;
            }
          }
          return true;
        });
      } on DatabaseException catch (e, s) {
        if (attempt == 0 && e.isNoSuchTableError()) {
          _knownTables.remove(table);
          await createTableIfNotExists(first);
          continue;
        }
        if (strict || _scope != null) rethrow;
        _report('insertObjetList', e, s);
        return false;
      }
    }
  }

  /// Authenticates a user by matching [identifierColumnName]=[identifierValue]
  /// and [passwordColumnName]=[passwordValue] against the entity table [T].
  ///
  /// Returns the matching entity instance or `null` if no row matches.
  ///
  /// Throws [DatabaseException] if the entity table does not exist. Wrap the
  /// call in `try`/`catch` if you are not sure that the table was created.
  Future<T?> getLogin<T>(
    Object tableEntityInstance,
    String identifierColumnName,
    String identifierValue,
    String passwordColumnName,
    String passwordValue,
  ) async {
    final List<Map<String, Object?>> rows = await (await _executor()).select(
      'SELECT * FROM ${quoteIdentifier(_tableFor<T>())} '
      'WHERE ${columnRef(identifierColumnName)} = ? '
      'AND ${columnRef(passwordColumnName)} = ?',
      <Object?>[identifierValue, passwordValue],
    );
    if (rows.isEmpty) return null;
    return (tableEntityInstance as dynamic).fromMap(rows.first) as T;
  }

  Future<List<Map<String, Object?>>> _selectWhere(
    String columns,
    String from,
    String? afterWhere,
    List<Object?>? whereArgs,
  ) async => (await _executor()).select(
    'SELECT $columns FROM $from${whereClause(afterWhere)}',
    toSqlValues(whereArgs),
  );

  List<T> _entities<T>(Object prototype, List<Map<String, Object?>> rows) =>
      rows
          .map(
            (Map<String, Object?> row) =>
                (prototype as dynamic).fromMap(row) as T,
          )
          .toList();

  /// Returns a single entity of type [T] matching the [afterWhere] clause, or
  /// `null` when no row matches. `?` placeholders in [afterWhere] take their
  /// values from [whereArgs].
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<T?> get<T>(
    Object tableEntityInstance,
    String afterWhere, [
    List<Object?>? whereArgs,
  ]) async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      '*',
      quoteIdentifier(_tableFor<T>()),
      afterWhere,
      whereArgs,
    );
    if (rows.isEmpty) return null;
    return (tableEntityInstance as dynamic).fromMap(rows.first) as T;
  }

  /// Returns every object of type [T] currently stored, or `null` when the
  /// table is empty.
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<List<T>?> getAll<T>(Object tableEntityInstance) async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      '*',
      quoteIdentifier(_tableFor<T>()),
      null,
      null,
    );
    if (rows.isEmpty) return null;
    return _entities<T>(tableEntityInstance, rows);
  }

  /// Returns every object of type [T] matching [afterWhere], or `null` when
  /// no row matches. Sort by putting `ORDER BY` at the end of [afterWhere];
  /// `?` placeholders take their values from [whereArgs].
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<List<T>?> getAllSorted<T>(
    Object tableEntityInstance,
    String afterWhere, [
    List<Object?>? whereArgs,
  ]) async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      '*',
      quoteIdentifier(_tableFor<T>()),
      afterWhere,
      whereArgs,
    );
    if (rows.isEmpty) return null;
    return _entities<T>(tableEntityInstance, rows);
  }

  /// Returns every value of column [columnName] (typed as [C]) from the entity
  /// table [T], optionally filtered by [afterWhere] and [whereArgs].
  ///
  /// Returns an empty list on error (outside [strict] mode); the error is
  /// printed with `debugPrint` under Flutter, `print` otherwise, and passed to [onError].
  Future<List<C>> getAColumnFrom<C, T>(
    String columnName, {
    String? afterWhere,
    List<Object?>? whereArgs,
  }) => _guard('getAColumnFrom', <C>[], () async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      columnRef(columnName),
      quoteIdentifier(_tableFor<T>()),
      afterWhere,
      whereArgs,
    );
    return rows
        .map((Map<String, Object?> row) => row[columnName] as C)
        .toList();
  });

  /// Like [getAColumnFrom] but accepts an arbitrary [table] name (or a join
  /// expression). Useful for querying non-entity tables such as
  /// `sqlite_master` or to run joined queries with table aliases.
  ///
  /// [columnName] is also the key read in each row, so give a plain column
  /// name: SQLite names the result of `c.title` `title`, which `'c.title'`
  /// would not find. For a column whose name is not unique in a join, use
  /// [getSommeColumnsWithTableName] with an alias (`c.name AS customName`).
  ///
  /// Example:
  /// ```dart
  /// final tables = await DataAccess.instance
  ///     .getAColumnFromWithTableName<String>(
  ///       'name',
  ///       'sqlite_master',
  ///       afterWhere: 'type = ?',
  ///       whereArgs: ['table'],
  ///     );
  /// final titles = await DataAccess.instance
  ///     .getAColumnFromWithTableName<String>(
  ///       'title',
  ///       'Book b JOIN Author a ON a.id = b.author',
  ///       afterWhere: 'a.name = ?',
  ///       whereArgs: ['Mariama Ba'],
  ///     );
  /// ```
  Future<List<T>> getAColumnFromWithTableName<T>(
    String columnName,
    String table, {
    String? afterWhere,
    List<Object?>? whereArgs,
  }) => _guard('getAColumnFromWithTableName', <T>[], () async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      columnRef(columnName),
      table,
      afterWhere,
      whereArgs,
    );
    return rows
        .map((Map<String, Object?> row) => row[columnName] as T)
        .toList();
  });

  /// Returns raw rows (as `List<Map<String, Object?>>`) for the columns
  /// [listDesColonne] of the entity table [T].
  ///
  /// Example:
  /// ```dart
  /// final rows = await DataAccess.instance.getSomeColumnsFrom<Person>(
  ///   'firstName, lastName',
  ///   afterWhere: 'id = ?',
  ///   whereArgs: [1],
  /// );
  /// ```
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<List<Map<String, Object?>>> getSomeColumnsFrom<T>(
    String listDesColonne, {
    String? afterWhere,
    List<Object?>? whereArgs,
  }) => _selectWhere(
    listDesColonne,
    quoteIdentifier(_tableFor<T>()),
    afterWhere,
    whereArgs,
  );

  /// Like [getSomeColumnsFrom] but takes an arbitrary [table] name (or a join
  /// expression). Useful for non-entity tables or join queries.
  Future<List<Map<String, Object?>>> getSommeColumnsWithTableName(
    String listDesColonne,
    String table, {
    String? afterWhere,
    List<Object?>? whereArgs,
  }) => _selectWhere(listDesColonne, table, afterWhere, whereArgs);

  void _getterFailed(String getter, Object error, StackTrace stack) {
    if (strict) Error.throwWithStackTrace(error, stack);
    _report('Entity getter "$getter"', error, stack);
  }

  /// Creates the entity table for [entity] if it does not exist yet, with
  /// the `indexes` and `uniqueIndexes` it declares (also created on an
  /// existing table when missing). With [autoAddColumns], adds the columns
  /// the table lacks. Concurrent calls are serialized; a table already seen
  /// is not looked up again.
  Future<void> createTableIfNotExists(Object entity) async {
    final String table = _tableOf(entity);
    if (_knownTables.contains(table)) return;
    final _TxScope? scope = _scope;
    if (scope != null) {
      // A transaction already serializes its work; remember the table only
      // once the transaction commits.
      if (scope.createdTables.contains(table)) return;
      await _ensureTable(entity, table);
      scope.createdTables.add(table);
      return;
    }
    final Completer<void> done = Completer<void>();
    final Future<void> previous = _tableLock;
    _tableLock = done.future;
    try {
      await previous;
      if (_knownTables.contains(table)) return;
      await _ensureTable(entity, table);
      _knownTables.add(table);
    } finally {
      done.complete();
    }
  }

  Future<void> _ensureTable(Object entity, String table) async {
    final SqlExecutor executor = await _executor();
    final EntitySchema schema = EntitySchema(entity, _getterFailed);
    if (!await checkIfTableExists(table)) {
      await executor.execute(buildCreateTable(schema, table));
    } else if (autoAddColumns) {
      final Set<String> existing =
          (await executor.select('PRAGMA table_info(${quoteAlways(table)})'))
              .map(
                (Map<String, Object?> row) =>
                    (row['name']! as String).toLowerCase(),
              )
              .toSet();
      for (final String column in schema.columns.keys) {
        // SQLite compares column names without case.
        if (existing.contains(column.toLowerCase())) continue;
        await executor.execute(
          'ALTER TABLE ${quoteIdentifier(table)} ADD COLUMN '
          '${columnDefinition(schema, column, forAlter: true)}',
        );
      }
    }
    for (final String name in indexNames(schema)) {
      final List<Map<String, Object?>> owner = await executor.select(
        "SELECT tbl_name FROM sqlite_master WHERE type = 'index' "
        'AND name = ? COLLATE NOCASE',
        <Object?>[name],
      );
      final String? other = owner.isEmpty
          ? null
          : owner.first['tbl_name'] as String?;
      if (other != null && other.toLowerCase() != table.toLowerCase()) {
        throw StateError(
          'The index name "$name" is already used by the table "$other": index '
          'names are shared by the whole database, choose another name.',
        );
      }
    }
    for (final String statement in buildIndexes(schema, table)) {
      await executor.execute(statement);
    }
  }

  /// Returns the `CREATE TABLE` statement generated for [entity] based on the
  /// getters (`pKeyAuto`, `notNulls`, `uniques`, `checks`, `defaults`, `fKeys`)
  /// and the types declared in `toMap()`.
  ///
  /// A getter that exists but fails is printed and passed to [onError] (and
  /// thrown in [strict] mode); the table is then built without it.
  String showCreateTable(Object entity) =>
      buildCreateTable(EntitySchema(entity, _getterFailed), _tableOf(entity));

  /// Entities of type [T] matching [where] (`?` placeholders take their
  /// values from [whereArgs]), sorted by [orderBy] (inserted as is: never
  /// from user input), [limit] rows from [offset]. Returns `[]` when nothing
  /// matches.
  Future<List<T>> query<T>(
    Object tableEntityInstance, {
    String? where,
    List<Object?>? whereArgs,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    if (limit != null && limit < 0) {
      throw ArgumentError.value(limit, 'limit', 'must not be negative');
    }
    if (offset != null && offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'must not be negative');
    }
    final StringBuffer sql = StringBuffer(
      'SELECT * FROM ${quoteIdentifier(_tableFor<T>())}${whereClause(where)}',
    );
    final List<Object?> args = toSqlValues(whereArgs).toList();
    if (orderBy != null) sql.write(' ORDER BY $orderBy');
    if (limit != null || offset != null) {
      sql.write(' LIMIT ?');
      args.add(limit ?? -1);
    }
    if (offset != null) {
      sql.write(' OFFSET ?');
      args.add(offset);
    }
    final List<Map<String, Object?>> rows = await (await _executor()).select(
      sql.toString(),
      args,
    );
    return _entities<T>(tableEntityInstance, rows);
  }

  /// Runs a SELECT with `?` placeholders bound to [args] and returns the
  /// rows. Booleans and dates are bound as b012_data stores them.
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? args,
  ]) async => (await _executor()).select(sql, toSqlValues(args));

  /// Like [rawQuery], each row read through `fromMap` of
  /// [tableEntityInstance].
  Future<List<T>> rawQueryAs<T>(
    Object tableEntityInstance,
    String sql, [
    List<Object?>? args,
  ]) async => _entities<T>(tableEntityInstance, await rawQuery(sql, args));

  /// Runs any other statement with `?` placeholders bound to [args] and
  /// returns the number of rows it changed.
  Future<int> rawExecute(String sql, [List<Object?>? args]) async =>
      (await _executor()).change(sql, toSqlValues(args));

  /// Returns the list of column names of the entity table [T] as currently
  /// stored in SQLite. Useful to detect schema drift (columns added or
  /// removed on the Dart side).
  Future<List<String>> getEntityColumnsName<T>() async {
    final List<Map<String, Object?>> rows = await (await _executor()).select(
      'PRAGMA table_info(${quoteAlways(_tableFor<T>())})',
    );
    return rows
        .map((Map<String, Object?> row) => row['name']! as String)
        .toList();
  }

  /// Returns `true` if a table named [table] exists.
  Future<bool> checkIfTableExists(String table) async {
    final List<Map<String, Object?>> rows = await (await _executor()).select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name = ? COLLATE NOCASE",
      <Object?>[table],
    );
    return rows.isNotEmpty;
  }

  /// Returns `true` if the entity table [T] exists.
  Future<bool> checkIfEntityTableExists<T>() =>
      checkIfTableExists(_tableFor<T>());

  /// Drops the entity table [T] if it exists.
  Future<void> dropTable<T>() async {
    final String table = _tableFor<T>();
    _knownTables.remove(table);
    _scope?.createdTables.remove(table);
    await (await _executor()).execute(
      'DROP TABLE IF EXISTS ${quoteIdentifier(table)}',
    );
  }

  /// Updates one or more columns of the entity [T].
  ///
  /// * [columnsToUpadate]: names of the columns to update, in the order they
  ///   appear at the start of [values].
  /// * [whereColumns]: names of the columns appearing in the WHERE clause,
  ///   in the order they appear at the end of [values].
  /// * [values]: values for [columnsToUpadate] followed by values for
  ///   [whereColumns].
  /// * [whereMcop]: operator used to join multiple WHERE conditions:
  ///   `'AND'` (default) or `'OR'`.
  ///
  /// Example:
  /// ```dart
  /// final ok = await DataAccess.instance.updateSomeColumnsOf<Person>(
  ///   ['salary', 'married', 'year'],
  ///   ['name'],
  ///   [9000000, true, 45, 'Alpha'],
  /// );
  /// ```
  Future<bool> updateSomeColumnsOf<T>(
    List<String> columnsToUpadate,
    List<String> whereColumns,
    List<Object> values, {
    String whereMcop = 'AND',
  }) async {
    final SqlExecutor executor = await _executor();
    return _guard('updateSomeColumnsOf', false, () async {
      final String op = joinOperator(whereMcop);
      final int affected = await executor.change(
        'UPDATE ${quoteIdentifier(_tableFor<T>())} '
        'SET ${preparedColumns(columnsToUpadate, ',')} '
        'WHERE ${preparedColumns(whereColumns, op)}',
        toSqlValues(values),
      );
      return affected > 0;
    });
  }

  /// Updates every column of [newObject] (each key of its `toMap()`), the
  /// primary key included, in the rows matching [whereColumns] / [values]:
  /// give [newObject] the key of the row it replaces, otherwise the key is
  /// changed too (set to NULL when the object has none).
  ///
  /// Example:
  /// ```dart
  /// final ok = await DataAccess.instance.updateWholeObject(
  ///   Person(18, 'M2Sir'),
  ///   ['name'],
  ///   ['Alpha'],
  /// );
  /// ```
  Future<bool> updateWholeObject(
    Object newObject,
    List<String> whereColumns,
    List<Object> values, {
    String whereMcop = 'AND',
  }) async {
    final SqlExecutor executor = await _executor();
    return _guard('updateWholeObject', false, () async {
      final String op = joinOperator(whereMcop);
      final Map<String, dynamic> row = _rowOf(newObject);
      final String sets = row.keys
          .map((String c) => '${quoteIdentifier(c)} = ?')
          .join(', ');
      final int affected = await executor.change(
        'UPDATE ${quoteIdentifier(_tableOf(newObject))} SET $sets '
        'WHERE ${preparedColumns(whereColumns, op)}',
        <Object?>[...row.values.map(toSqlValue), ...toSqlValues(values)],
      );
      return affected > 0;
    });
  }

  /// Deletes every row of [T] matching [whereColumns] / [whereArgs].
  ///
  /// Example:
  /// ```dart
  /// final ok = await DataAccess.instance.delObjet<User>(
  ///   ['email', 'password'],
  ///   ['test@gmail.com', 'pass'],
  /// );
  /// ```
  ///
  /// Throws [DatabaseException] if the entity table does not exist, and
  /// [ArgumentError] if [whereMcop] is neither `'AND'` nor `'OR'`.
  Future<bool> delObjet<T>(
    List<String> whereColumns,
    List<Object> whereArgs, {
    String whereMcop = 'AND',
  }) async {
    final String op = joinOperator(whereMcop);
    final int affected = await (await _executor()).change(
      'DELETE FROM ${quoteIdentifier(_tableFor<T>())} '
      'WHERE ${preparedColumns(whereColumns, op)}',
      toSqlValues(whereArgs),
    );
    return affected > 0;
  }

  /// Deletes rows of [T] matching [afterWhere] (`?` placeholders take their
  /// values from [whereArgs]). When [afterWhere] is null **every row** of the
  /// table is removed (the table itself is preserved).
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<bool> deleteObjet<T>([
    String? afterWhere,
    List<Object?>? whereArgs,
  ]) async {
    final int affected = await (await _executor()).change(
      'DELETE FROM ${quoteIdentifier(_tableFor<T>())}${whereClause(afterWhere)}',
      toSqlValues(whereArgs),
    );
    return affected > 0;
  }

  /// Counts rows of [T], optionally filtered by [afterWhere] and [whereArgs].
  ///
  /// * [expression]: expression passed to `COUNT(...)`; defaults to `'*'`.
  ///   Use `'DISTINCT column'` to count distinct values of a column.
  ///
  /// Throws [DatabaseException] if the entity table does not exist.
  Future<int> countElementsOf<T>({
    String expression = '*',
    String? afterWhere,
    List<Object?>? whereArgs,
  }) async {
    final List<Map<String, Object?>> rows = await _selectWhere(
      'count($expression) AS countElement',
      quoteIdentifier(_tableFor<T>()),
      afterWhere,
      whereArgs,
    );
    return (rows.first['countElement'] as int?) ?? 0;
  }

  /// Removes every row from every user-defined table of the database.
  /// The tables themselves are kept.
  Future<void> cleanAllTablesData() async {
    final List<String> tables = await getAColumnFromWithTableName<String>(
      'name',
      'sqlite_master',
      afterWhere:
          "type='table' AND name NOT LIKE 'sqlite_%' AND name <> 'b012_meta'",
    );
    final SqlExecutor executor = await _executor();
    await executor.transaction((SqlExecutor tx) async {
      // Enforced foreign keys are checked at commit, once every table is
      // empty, whatever the order of the tables.
      await tx.execute('PRAGMA defer_foreign_keys = ON');
      for (final String table in tables) {
        await tx.execute('DELETE FROM ${quoteIdentifier(table)}');
      }
    });
  }
}

/// Converts an entity map into a map suitable for SQLite.
///
/// * Values still equal to a [ColumnType] enum are replaced with `null`
///   (so they can be stored as SQL NULL).
/// * When [forDB] is true (the default), `bool` values are coerced to `0`/`1`
///   and `DateTime` values to their string representation.
///
/// Pass `forDB: false` when you want a plain Dart map (e.g. to serialize to
/// JSON or display it in the UI).
Map<String, dynamic> mapToUse(
  Map<String, dynamic> objectMap, {
  bool forDB = true,
}) {
  return objectMap.map((String key, dynamic value) {
    if (value is ColumnType) return MapEntry(key, null);
    if (forDB && value is bool) return MapEntry(key, value ? 1 : 0);
    if (forDB && value is DateTime) return MapEntry(key, value.toString());
    return MapEntry(key, value);
  });
}

/// String helpers used in the example app.
extension B012StringHelpers on String {
  /// Inserts a space every three digits: `'1234567'` -> `'1 234 567'`.
  String get spacedNumbers => replaceAllMapped(
    RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
    (Match m) => '${m[1]} ',
  );
}

/// Python-like `range`:
/// * `range(5)` -> `0, 1, 2, 3, 4`.
/// * `range(2, 5)` -> `2, 3, 4`.
/// * `range(5, 2)` -> `2, 3, 4` (bounds are swapped when reversed).
Iterable<int> range(int lenOrStart, [int? end]) {
  if (end == null) {
    return Iterable<int>.generate(lenOrStart, (int index) => index);
  }
  int start = lenOrStart;
  int stop = end;
  if (stop < start) {
    final int tmp = start;
    start = stop;
    stop = tmp;
  }
  final int length = stop - start;
  return Iterable<int>.generate(length, (int index) => start + index);
}

/// Returns a new random 32-character key (`[0-9a-zA-Z]`), generated with a
/// cryptographically secure random source. Suitable as a text primary key.
String get newKey {
  const String alphabet =
      '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
  final Random rng = Random.secure();
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < 32; i++) {
    buffer.write(alphabet[rng.nextInt(alphabet.length)]);
  }
  return buffer.toString();
}

/// Converts a SQLite boolean (stored as `0`/`1`) back to a Dart `bool`.
///
/// * When [isInt] is `true` (the default), [intOrBool] is read as a number.
/// * When [isInt] is `false`, [intOrBool] is returned as a `bool`.
/// * `null` stays `null`.
dynamic boolean(dynamic intOrBool, {bool isInt = true}) {
  if (intOrBool == null) return null;
  if (isInt) return (intOrBool as num) > 0;
  return intOrBool as bool;
}

/// Parses a date stored by b012_data (or any ISO-8601 text). Returns `null`
/// for `null`, an empty string or an unparsable text.
DateTime? dateTime(String? dateString) {
  if (dateString == null || dateString.isEmpty) return null;
  return DateTime.tryParse(dateString);
}

/// The transaction the current zone runs in.
class _TxScope {
  _TxScope(this.executor);

  final SqlExecutor executor;

  /// False once the transaction has ended.
  bool active = true;

  /// Tables created in this transaction, remembered once it commits.
  final Set<String> createdTables = <String>{};
}
