// Stands in for the two `dart:io` types that `DiscData` names, where `dart:io`
// does not exist (a browser, JavaScript or WebAssembly). Chosen by a
// conditional import: native code keeps the real `dart:io` types.

/// No file system in a browser: `DiscData.getFile` always returns `null`
/// there, so no instance of this type is ever created.
abstract class File {}

/// Never thrown in a browser, where files live in IndexedDB.
class FileSystemException implements Exception {}
