// Browser side of `dart_locations.dart`, chosen by the conditional export of
// `b012_data_dart.dart`: a browser has no folders (the databases live in
// IndexedDB), so the folder is only remembered.

String? _directory;

/// Remembered only: in a browser the databases live in IndexedDB.
void setDatabasesDirectory(String path) => _directory = path;

/// The folder given to [setDatabasesDirectory], else an empty string.
String databasesDirectory() => _directory ?? '';
