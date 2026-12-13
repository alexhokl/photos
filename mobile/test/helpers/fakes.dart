/// Fakes shared by the widget and service tests: gRPC responses, services,
/// the photo_manager plugin, the video player and the platform channels the
/// widgets reach (path_provider, share_plus and url_launcher).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/services/download_service.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/services/photo_cache_manager.dart';
import 'package:photos/services/service_factory.dart';
import 'package:photos/services/upload_service.dart';
import 'package:video_player/video_player.dart';

/// A valid 1x1 transparent PNG.
final Uint8List kTransparentPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

// ---------------------------------------------------------------------------
// gRPC responses
// ---------------------------------------------------------------------------

/// A [ResponseFuture] backed by a plain [Future], for stubbing generated gRPC
/// clients without a channel.
class FakeResponseFuture<R> extends Fake implements ResponseFuture<R> {
  FakeResponseFuture(this._future);

  FakeResponseFuture.value(R value) : _future = Future.value(value);

  FakeResponseFuture.error(Object error)
    : _future = Future<R>.error(error)..ignore();

  final Future<R> _future;

  @override
  Future<S> then<S>(
    FutureOr<S> Function(R value) onValue, {
    Function? onError,
  }) => _future.then(onValue, onError: onError);

  @override
  Future<R> catchError(Function onError, {bool Function(Object error)? test}) =>
      _future.catchError(onError, test: test);

  @override
  Future<R> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);

  @override
  Stream<R> asStream() => _future.asStream();

  @override
  Future<R> timeout(Duration timeLimit, {FutureOr<R> Function()? onTimeout}) =>
      _future.timeout(timeLimit, onTimeout: onTimeout);
}

/// A [ResponseStream] backed by a plain [Stream].
class FakeResponseStream<R> extends StreamView<R> implements ResponseStream<R> {
  FakeResponseStream(super.stream);

  FakeResponseStream.fromIterable(Iterable<R> items)
    : super(Stream.fromIterable(items));

  @override
  ResponseFuture<R> get single => FakeResponseFuture(super.single);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ---------------------------------------------------------------------------
// Services
// ---------------------------------------------------------------------------

class MockLibraryService extends Mock implements LibraryService {}

class MockUploadService extends Mock implements UploadService {}

class MockDownloadService extends Mock implements DownloadService {}

/// A [ServiceFactory] handing out the given fakes and recording the hosts and
/// ports it was asked for.
class FakeServiceFactory extends ServiceFactory {
  FakeServiceFactory({
    LibraryService? libraryService,
    UploadService? uploadService,
    DownloadService? downloadService,
  }) : libraryService = libraryService ?? stubbedLibraryService(),
       uploadService = uploadService ?? MockUploadService(),
       downloadService = downloadService ?? MockDownloadService();

  final LibraryService libraryService;
  final UploadService uploadService;
  final DownloadService downloadService;

  final List<String> requested = [];
  Duration? lastUploadTimeout;

  @override
  LibraryService createLibraryService({
    required String host,
    required int port,
  }) {
    requested.add('library $host:$port');
    return libraryService;
  }

  @override
  UploadService createUploadService({
    required String host,
    required int port,
    Duration? baseUploadTimeout,
  }) {
    requested.add('upload $host:$port');
    lastUploadTimeout = baseUploadTimeout;
    return uploadService;
  }

  @override
  DownloadService createDownloadService({
    required String host,
    required int port,
  }) {
    requested.add('download $host:$port');
    return downloadService;
  }
}

/// A [MockLibraryService] whose [LibraryService.dispose] completes and whose
/// directory listing returns [directories].
MockLibraryService stubbedLibraryService({
  List<String> directories = const [],
}) {
  final service = MockLibraryService();
  when(() => service.dispose()).thenAnswer((_) async {});
  when(
    () => service.listDirectories(
      prefix: any(named: 'prefix'),
      recursive: any(named: 'recursive'),
    ),
  ).thenAnswer((_) async => directories);
  return service;
}

/// A [LibraryService] over an in-memory bucket: [photos] and [directories]
/// are keyed by prefix. Operations are recorded in [calls]; an operation on
/// an object listed in [failures] (as `'<operation> <objectId>'`) throws a
/// [LibraryException].
class InMemoryLibraryService extends Fake implements LibraryService {
  final Map<String, List<Photo>> photos = {};
  final Map<String, List<String>> directories = {};
  final Set<String> failures = {};
  final List<String> calls = [];

  /// Thrown by [listDirectories] and [listPhotos] when set.
  Object? listError;

  /// Returned by [getPhoto]; null returns the photo with that ID.
  Photo? details;

  /// Returned by [getMarkdown].
  String markdown = '# Notes';

  /// Thrown by [getMarkdown] when set.
  LibraryException? markdownError;

  void _check(String operation, String objectId) {
    calls.add('$operation $objectId');
    if (failures.contains('$operation $objectId')) {
      throw LibraryException('$operation failed');
    }
  }

  @override
  Future<List<String>> listDirectories({
    String prefix = '',
    bool recursive = false,
  }) async {
    calls.add('listDirectories $prefix${recursive ? ' recursive' : ''}');
    if (listError != null) throw listError!;
    if (recursive) {
      return [for (final dirs in directories.values) ...dirs];
    }
    return directories[prefix] ?? [];
  }

  @override
  Future<ListPhotosResult> listPhotos({
    String prefix = '',
    int pageSize = 50,
    String? pageToken,
  }) async {
    calls.add('listPhotos $prefix ${pageToken ?? ''}'.trim());
    if (listError != null) throw listError!;
    final all = photos[prefix] ?? [];
    final start = int.parse(pageToken ?? '0');
    final end = (start + pageSize).clamp(0, all.length);
    return ListPhotosResult(
      photos: all.sublist(start, end),
      nextPageToken: end < all.length ? '$end' : null,
      totalCount: all.length,
    );
  }

  @override
  Future<Photo> getPhoto(String objectId) async {
    _check('getPhoto', objectId);
    return details ?? Photo(objectId: objectId);
  }

  @override
  Future<bool> deletePhoto(String objectId) async {
    _check('deletePhoto', objectId);
    for (final list in photos.values) {
      list.removeWhere((p) => p.objectId == objectId);
    }
    return true;
  }

  @override
  Future<SignedUrlResult> generateSignedUrl(
    String objectId, {
    int expirationSeconds = 3600,
    String method = 'GET',
  }) async {
    _check('generateSignedUrl', objectId);
    return SignedUrlResult(
      signedUrl: 'https://cdn.test/$objectId',
      expiresAt: '',
    );
  }

  @override
  Future<VideoThumbnailResult> generateVideoThumbnail(
    String objectId, {
    int timeOffsetMs = 0,
  }) async {
    _check('generateVideoThumbnail', objectId);
    return VideoThumbnailResult(
      thumbnailObjectId: '$objectId.jpg',
      signedUrl: 'https://cdn.test/$objectId.jpg',
      expiresAt: '',
    );
  }

  @override
  Future<DngPreviewResult> generateDngPreview(String objectId) async {
    _check('generateDngPreview', objectId);
    return DngPreviewResult(
      thumbnailObjectId: '$objectId.jpg',
      signedUrl: 'https://cdn.test/$objectId.jpg',
      expiresAt: '',
    );
  }

  @override
  Future<Photo> copyPhoto(
    String sourceObjectId,
    String destinationObjectId,
  ) async {
    _check('copyPhoto', sourceObjectId);
    return Photo(objectId: destinationObjectId);
  }

  @override
  Future<Photo> renamePhoto(String sourceObjectId, String newObjectId) async {
    _check('renamePhoto', sourceObjectId);
    return Photo(objectId: newObjectId);
  }

  @override
  Future<String> getMarkdown(String prefix) async {
    _check('getMarkdown', prefix);
    if (markdownError != null) throw markdownError!;
    return markdown;
  }

  @override
  Future<void> dispose() async {}
}

/// An HTTP client answering every request with 404, so cached network
/// images show their error widget without network access.
class NotFoundHttpClient extends http.BaseClient {
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    return http.StreamedResponse(const Stream.empty(), 404);
  }
}

/// Makes [PhotoCacheManager] keep its cache in memory and fetch images with
/// a [NotFoundHttpClient], restoring the defaults after the test. Call from
/// `setUp`.
void useInMemoryImageCache() {
  PhotoCacheManager.httpClientFactory = NotFoundHttpClient.new;
  PhotoCacheManager.useInMemoryStorage();
  addTearDown(() {
    PhotoCacheManager.resetInstance();
    PhotoCacheManager.resetHttpClientFactory();
  });
}

/// Like [testWidgets], but lets the image cache's cleanup timer fire before
/// the test ends; use it for widgets showing cached network images.
void testCachedImageWidgets(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  testWidgets(description, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  });
}

// ---------------------------------------------------------------------------
// photo_manager
// ---------------------------------------------------------------------------

/// Creates a device asset with the given properties.
AssetEntity fakeAsset(
  String id, {
  DateTime? created,
  AssetType type = AssetType.image,
  String? title,
  double? latitude,
  double? longitude,
  String? relativePath,
}) {
  return AssetEntity(
    id: id,
    typeInt: type.index,
    width: 100,
    height: 80,
    title: title,
    createDateSecond:
        (created ?? DateTime(2026, 2, 15, 10)).millisecondsSinceEpoch ~/ 1000,
    latLng: latitude == null || longitude == null
        ? null
        : LatLng(latitude: latitude, longitude: longitude),
    relativePath: relativePath,
    mimeType: type == AssetType.video ? 'video/mp4' : 'image/jpeg',
  );
}

/// A device asset whose bytes and file come from memory instead of the
/// platform, so reading them needs no real I/O.
class TestAssetEntity extends AssetEntity {
  TestAssetEntity(
    String id, {
    this.bytes,
    this.videoFile,
    super.title,
    AssetType type = AssetType.image,
    super.latLng,
    super.relativePath,
    DateTime? created,
  }) : super(
         id: id,
         typeInt: type.index,
         width: 100,
         height: 80,
         createDateSecond:
             (created ?? DateTime(2026, 2, 15, 10)).millisecondsSinceEpoch ~/
             1000,
         mimeType: type == AssetType.video ? 'video/mp4' : 'image/jpeg',
       );

  /// Returned by [originBytes].
  final Uint8List? bytes;

  /// Returned by [file].
  final File? videoFile;

  @override
  Future<Uint8List?> get originBytes async => bytes;

  @override
  Future<File?> get file async => videoFile;
}

/// A [PhotoManagerPlugin] serving a fixed album from memory. Install with
/// `PhotoManager.withPlugin(plugin)` and restore with
/// `PhotoManager.withPlugin(PhotoManagerPlugin())`.
class FakePhotoManagerPlugin extends PhotoManagerPlugin {
  PermissionState permission = PermissionState.authorized;
  List<AssetPathEntity> paths = [AssetPathEntity(id: 'all', name: 'Recent')];
  List<AssetEntity> assets = [];

  /// Overrides the album's asset count when set.
  int? assetCount;

  /// Thrown by [getAssetPathList] when set.
  Object? pathListError;

  /// Thrown by [getAssetListRange] once this many ranges were served.
  int? failRangeAfter;
  int rangeCalls = 0;

  /// Completes [getAssetListRange] calls after the first one when set.
  Completer<void>? holdRanges;

  /// IDs reported as deleted; null deletes every requested ID.
  List<String>? deleteResult;
  final List<List<String>> deleteRequests = [];

  /// Paths of the files [getFullFile] returns, keyed by asset ID.
  final Map<String, String> files = {};

  /// Thrown by [saveImage] and [saveVideo] when set.
  Object? saveError;
  final List<String> savedImages = [];
  final List<String> savedVideos = [];
  AssetEntity savedAsset = fakeAsset('saved', title: 'saved.jpg');

  int openSettingCalls = 0;
  int thumbnailCalls = 0;

  @override
  Future<PermissionState> requestPermissionExtend(
    PermissionRequestOption requestOption,
  ) async => permission;

  @override
  Future<List<AssetPathEntity>> getAssetPathList({
    bool hasAll = true,
    bool onlyAll = false,
    RequestType type = RequestType.common,
    PMFilter? filterOption,
    required PMPathFilter pathFilterOption,
  }) async {
    if (pathListError != null) throw pathListError!;
    return paths;
  }

  @override
  Future<int> getAssetCountFromPath(AssetPathEntity path) async =>
      assetCount ?? assets.length;

  @override
  Future<List<AssetEntity>> getAssetListRange(
    String id, {
    required RequestType type,
    required int start,
    required int end,
    required PMFilter? optionGroup,
  }) async {
    rangeCalls++;
    if (rangeCalls > 1 && holdRanges != null) await holdRanges!.future;
    if (failRangeAfter != null && rangeCalls > failRangeAfter!) {
      throw PlatformException(code: 'range', message: 'range failed');
    }
    if (start >= assets.length) return [];
    return assets.sublist(start, end.clamp(start, assets.length));
  }

  @override
  Future<Uint8List?> getThumbnail({
    required String id,
    required ThumbnailOption option,
    PMProgressHandler? progressHandler,
    PMCancelToken? cancelToken,
  }) async {
    thumbnailCalls++;
    return kTransparentPng;
  }

  @override
  Future<String?> getFullFile(
    String id, {
    required bool isOrigin,
    PMProgressHandler? progressHandler,
    int subtype = 0,
    PMDarwinAVFileType? darwinFileType,
    PMCancelToken? cancelToken,
  }) async => files[id];

  @override
  Future<LatLng?> getLatLngAsync(AssetEntity entity) async => entity.latLng;

  @override
  Future<void> openSetting() async => openSettingCalls++;

  @override
  Future<List<String>> deleteWithIds(List<String> ids) async {
    deleteRequests.add(ids);
    return deleteResult ?? ids;
  }

  @override
  Future<AssetEntity> saveImage(
    Uint8List data, {
    required String filename,
    String? title,
    String? desc,
    String? relativePath,
    int? orientation,
    double? latitude,
    double? longitude,
    DateTime? creationDate,
  }) async {
    if (saveError != null) throw saveError!;
    savedImages.add(filename);
    return savedAsset;
  }

  @override
  Future<AssetEntity> saveVideo(
    File inputFile, {
    required String? title,
    String? desc,
    String? relativePath,
    int? orientation,
    double? latitude,
    double? longitude,
    DateTime? creationDate,
  }) async {
    if (saveError != null) throw saveError!;
    savedVideos.add(title ?? inputFile.path);
    return savedAsset;
  }
}

// ---------------------------------------------------------------------------
// video_player
// ---------------------------------------------------------------------------

/// A [VideoPlayerController] that never reaches the platform: [initialize]
/// marks it initialized (or throws [initError]) and playback only updates
/// [value].
class FakeVideoPlayerController extends VideoPlayerController {
  FakeVideoPlayerController({this.initError, this.initGate})
    : super.networkUrl(Uri.parse('https://example.com/video.mp4'));

  final Object? initError;

  /// Delays [initialize] until completed, when set.
  final Completer<void>? initGate;
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  Future<void> initialize() async {
    await initGate?.future;
    if (initError != null) throw initError!;
    value = value.copyWith(
      isInitialized: true,
      duration: const Duration(minutes: 1, seconds: 5),
      size: const Size(1920, 1080),
    );
  }

  @override
  Future<void> play() async {
    playCalls++;
    value = value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    value = value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    value = value.copyWith(position: position);
  }

  /// Simulates the platform reporting buffering.
  void setBuffering(bool buffering) {
    value = value.copyWith(isBuffering: buffering);
  }
}

// ---------------------------------------------------------------------------
// Platform channels
// ---------------------------------------------------------------------------

/// Records the calls made on the mocked platform channels.
class PlatformChannelLog {
  final List<MethodCall> share = [];
  final List<MethodCall> urlLauncher = [];
}

/// Mocks the path_provider, share_plus and url_launcher channels; path_provider
/// returns [directory] for every directory it is asked for.
PlatformChannelLog mockPlatformChannels({String? directory}) {
  final log = PlatformChannelLog();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => directory ?? Directory.systemTemp.path,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/share'),
    (call) async {
      log.share.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    },
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/url_launcher'),
    (call) async {
      log.urlLauncher.add(call);
      return true;
    },
  );
  return log;
}

/// Removes the handlers installed by [mockPlatformChannels].
void clearPlatformChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in [
    'plugins.flutter.io/path_provider',
    'dev.fluttercommunity.plus/share',
    'plugins.flutter.io/url_launcher',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), null);
  }
}
