## 2.1.0+1

Nothing to change in an application.

* **WebAssembly.** The libraries no longer import `dart:io` in a browser
  (the two `dart:io` types `DiscData` names come from a stand-in there), so
  an application can be built with `flutter build web --wasm`, and pub.dev
  counts the package as WebAssembly-ready.
* **`closeDB` resets the table-creation lock.** A table creation that can
  never finish (its zone was abandoned, as when a widget test ends while a
  creation waits for the database) kept the lock, and every later
  `createTableIfNotExists` waited forever, even on a new database. Closing the
  database now releases the lock: a creation still pending belonged to the
  closed database.
* **Flutter-free entry.** `package:b012_data/b012_data_dart.dart` gives the same
  `DataAccess` API to servers, command-line tools and plain Dart tests: the
  engine is `sqflite_common_ffi` over the SQLite bundled by `package:sqlite3`
  (SQLite3MultipleCiphers for encryption, same rules as in an application),
  the databases sit in the folder given to `setDatabasesDirectory` (the
  current directory by default). Such a program runs with the `dart` command
  of a Flutter SDK: the package depends on Flutter, so a standalone Dart SDK
  cannot resolve it. `DiscData` stays Flutter-only. New example:
  `example/dart_example.dart`.
  `b012_sqlflite_easy.dart` no longer imports Flutter itself: the engine and
  the two Flutter hooks (`debugPrint`, `DiscData`) are chosen by conditional
  imports, so a Flutter application sees no change. The Dart engine mirrors
  the native one's desktop path; sharing that code is left for later.
* **Documentation.**
  * The migrations example of the README failed on a new installation, where
    every step runs before any table exists: it now creates its table first.
  * The `getEntityFileOnDisc` example named a column that does not exist
    (`imageimageID`), so it always returned `null`.
  * The API documentation of `DataAccess` was attached to a private constant,
    so the class had none on pub.dev.
  * The documentation of `updateWholeObject` said the primary key was left
    alone: it is written like every other column.
  * The documentation of `getAColumnFromWithTableName` used `c.name`, which
    the method cannot read.
  * `insertObjet` writes every column, so the `defaults` of an entity do not
    apply to its rows: the README says so now.
  * After a failed `changeDB`, `closeDB` is needed before retrying.
  * The two libraries have a library comment.
  * The examples are fixed: first and last names in order, values bound
    everywhere.
* **Tests.** 100 tests (Windows and Linux); `tool/device_check` checks the
  package inside a real application (run on Linux), `tool/dart_check` the
  Flutter-free entry (Windows and Linux).

## 2.1.0

Everything of 2.0.3 keeps working unchanged; everything new is opt-in. See
"What's new in 2.1" in the README.

* **Security.** Values the package writes itself are bound
  (`getEntityFileOnDisc`, `checkIfTableExists`, `getLogin`, ...): a value
  with an apostrophe works, a crafted name cannot inject SQL. Every
  `afterWhere` method takes `whereArgs`. SQL keywords used as table or
  column names are quoted. `whereMcop` accepts only `AND` and `OR`.
* **Errors.** `strict` throws the real error instead of `false` / `[]`;
  `onError` receives the errors turned into `false` / `[]`. Failing entity
  getters are reported. A constant `checks` map no longer crashes table
  creation when the entity has a boolean column.
* **Robustness.** One opening shared by concurrent first accesses; table
  creations serialized.
* **Location (Windows, Linux).** New installations keep their databases,
  `dbName` and files in the application support folder instead of the
  current directory and folders shared by every application; a 2.0.3
  database is found and kept where it is. `changeDB` creates its folder.
* **Files.** Asynchronous, written all at once, names cannot leave
  `filesPath`.
* **New:** `transaction`, `insertObjet(orReplace:)`, `registerEntity`,
  `pKeys`, `indexes`, `uniqueIndexes`, `autoAddColumns`, `migrations`,
  `query`, `rawQuery`, `rawQueryAs`, `rawExecute`, `enforceForeignKeys`.
* **Web.** Runs in a browser (WebAssembly SQLite, IndexedDB, every write
  stored before it returns, one tab at a time); `dart run b012_data:setup_web`.
* **Encryption.** `useEncryptionKey`, `encryptDatabase`,
  `changeEncryptionKey`: SQLite3MultipleCiphers for the database, AES-256-GCM
  for the files; an encrypted database is never opened without its key.
* Requires Dart 3.12 / Flutter 3.44 (current `sqflite`); older Flutter
  versions keep resolving 2.0.3.
* Tests: the package now has 98 of them, plus a browser check
  (`tool/web_check`).

## 2.0.3

* Added the `static_and_variables.dart` file with a base64 image used for illustration in `disc_example.dart`.
* Provided a more explicit use case of the method `getEntityFileOnDisc` in `disc_example.dart`.
* Rearranged `example` for clearer use.
* Rewrite `README.md` file.
* Rename the getSommeColumnsFrom method to getSomeColumnsFrom.

## 2.0.2

* Documented the Spring Boot inspiration and the automatic CRUD generation
  at the top of `README.md`, so the core value proposition is visible at
  first glance.
* Rewrote the `pubspec.yaml` description to surface the package when
  developers search pub.dev for Spring Boot, SQLite CRUD or binary file
  manipulation (images, audio, video).
* Split the example into two self-contained, runnable files with their
  own `main`: `example/sqlite_example.dart` (SQLite CRUD walk-through
  around the `Person` entity) and `example/disc_example.dart` (binary
  file / file system walk-through around the `Images` entity).
  `example/main.dart` now orchestrates both demos in sequence and the
  `README.md` documents how to run each one in isolation.
* Aligned the `Person` entity with the numbered `Required` / `Optional`
  steps used in the `README.md`, so both sources tell the exact same
  story.
* Fixed the `Installation` section of `README.md`, which still pointed at
  an older version constraint.

## 2.0.1

* Broadened SDK constraint to `>=2.12.0 <4.0.0` (Flutter `>=2.0.0`) so the
  package installs on older null-safe Flutter projects.
* Loosened dependency ranges on `sqflite`, `sqflite_common_ffi` and
  `path_provider` to `>=2.0.0 <3.0.0`.
* Added an explicit `import 'package:sqflite/sqflite.dart';` so the package
  still resolves `Database`, `DatabaseFactory` and `databaseFactory` when
  the lowest allowed `sqflite_common_ffi` is selected (fixes pub.dev
  "dependency constraint lower bounds" downgrade analysis).
* Replaced `Enum.name` (Dart 2.15+) with `toString().split('.').last` so
  the library runs on Dart 2.12.

## 2.0.0

Major maintenance release. **The public API is kept backwards-compatible
with 1.x** — no method renames. Update your `pubspec.yaml` and you're done.

### Requirements
* Minimum SDK Dart `>=3.4.0` and Flutter `>=3.22.0` (lowered in 2.0.1).

### Fixes
* `changeDB` was using the native `sqflite` backend on Windows instead of
  the FFI backend; the platform detection is now consistent with the rest
  of the library.
* `changeDB` no longer crashes when the database has never been opened.
* Linux now correctly uses the FFI backend (previously only Windows did).
* `getEntityColumnsName<T>` was always returning an empty list because a
  shadowed local variable prevented the result from escaping the
  transaction.
* `validatePath` now strips a single trailing separator instead of
  chopping off two characters.
* `deleteFile` now returns `true` when the file did not exist and `false`
  on failure, instead of always returning the post-deletion existence
  state.
* `getImageFromDisc` no longer throws when the image file cannot be read.
* `countElementsOf` tolerates `NULL` results from SQLite and returns `0`
  instead of throwing.
* Sanitization of WHERE clauses no longer matches identifiers that start
  with `true`/`false` (`\btrue\b` / `\bfalse\b` word boundaries).
* `cleanAllTablesData` now skips `sqlite_master` and internal tables.

### Improvements
* Dependencies updated to their latest stable versions:
  * `sqflite: ^2.4.2`
  * `sqflite_common_ffi: ^2.4.0`
  * `path_provider: ^2.1.5`
  * `flutter_lints: ^6.0.0`
* Package documentation rewritten in clearer English, with consistent
  examples.
* Stricter analyzer configuration (`strict-casts`, `strict-inference`,
  `strict-raw-types`, several extra lint rules).
* Uses `Random.secure()` for `newKey`.
* Internal code cleanup (removed dead commented code, tightened types
  where the public signature is not affected).

## 1.0.2
* This version supports ANDROID, IOS, LINUX, MACOS and WINDOWS but pub.dev
* shows only ANDROID, IOS, MACOS as compatible platforms.
* This is fixed in this version.

## 1.0.1+2
* This version supports ANDROID, IOS, LINUX, MACOS and WINDOWS but pub.dev
* shows only ANDROID, IOS, MACOS as compatible platforms.

## 1.0.1+1
* This version supports ANDROID, IOS, LINUX, MACOS and WINDOWS but pub.dev
* shows only ANDROID, IOS, MACOS as compatible platforms.

## 1.0.1
* Previous versions of the package supported only ANDROID, IOS and MACOS.
* This version supports ANDROID, IOS, LINUX, MACOS and WINDOWS.

## 1.0.0
* First null-safe version of the package.

## 0.0.10

## 0.0.1
* Initial release — SQLite persistence and file system helpers for Flutter.
* `DataAccess.instance` provides entity persistence in a SQLite database.
* `DiscData.instance` provides file system persistence.
* See the bundled example for usage.
