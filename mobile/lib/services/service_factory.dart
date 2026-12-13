import 'package:photos/services/download_service.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/services/upload_service.dart';

/// Creates the gRPC services the widgets talk to.
///
/// Widgets take one as a constructor parameter, defaulting to
/// `const ServiceFactory()`, so tests can pass a subclass returning fakes.
class ServiceFactory {
  const ServiceFactory();

  /// Creates a [LibraryService] for the backend at [host]:[port].
  LibraryService createLibraryService({
    required String host,
    required int port,
  }) => LibraryService(host: host, port: port);

  /// Creates an [UploadService] for the backend at [host]:[port], with the
  /// service's default timeout unless [baseUploadTimeout] is given.
  UploadService createUploadService({
    required String host,
    required int port,
    Duration? baseUploadTimeout,
  }) => baseUploadTimeout == null
      ? UploadService(host: host, port: port)
      : UploadService(
          host: host,
          port: port,
          baseUploadTimeout: baseUploadTimeout,
        );

  /// Creates a [DownloadService] for the backend at [host]:[port].
  DownloadService createDownloadService({
    required String host,
    required int port,
  }) => DownloadService(host: host, port: port);
}
