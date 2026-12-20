/// Base class for errors that are safe and useful to show to the user.
class AppException implements Exception {
  AppException(this.message, {this.details});

  final String message;
  final String? details;

  @override
  String toString() => details == null ? message : '$message\n$details';
}

class ConnectionException extends AppException {
  ConnectionException(super.message, {super.details});
}

class RemoteOperationException extends AppException {
  RemoteOperationException(super.message, {super.details});
}

class ThunderstoreException extends AppException {
  ThunderstoreException(super.message, {super.details});
}

class ArchiveException extends AppException {
  ArchiveException(super.message, {super.details});
}

class InstallException extends AppException {
  InstallException(super.message, {super.details});
}

class DownloadException extends AppException {
  DownloadException(super.message, {super.details});
}

class CancelledException extends AppException {
  CancelledException([super.message = 'Operation cancelled']);
}
