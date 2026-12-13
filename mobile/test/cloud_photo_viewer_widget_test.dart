import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/download_service.dart';
import 'package:photos/widgets/cloud_photo_info_view.dart';
import 'package:photos/widgets/cloud_photo_viewer.dart';

import 'helpers/fakes.dart';

Photo _photo(
  String objectId, {
  String contentType = 'image/jpeg',
  int sizeBytes = 2048,
}) => Photo(
  objectId: objectId,
  filename: objectId.split('/').last,
  contentType: contentType,
  sizeBytes: Int64(sizeBytes),
);

Map<String, String> _urls(List<Photo> photos) => {
  for (final photo in photos)
    photo.objectId: 'https://cdn.test/${photo.objectId}',
};

void main() {
  late InMemoryLibraryService library;
  late MockDownloadService downloadService;
  late FakePhotoManagerPlugin plugin;
  late FakeServiceFactory services;
  late PlatformChannelLog channels;
  late Directory tempDir;
  late List<FakeVideoPlayerController> videoControllers;
  late List<String> deleted;
  late Object? popResult;
  late bool popped;

  setUp(() {
    setUpInMemoryPrefs();
    useInMemoryImageCache();
    tempDir = Directory.systemTemp.createTempSync('cloud_viewer_test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    channels = mockPlatformChannels(directory: tempDir.path);
    addTearDown(clearPlatformChannels);
    plugin = FakePhotoManagerPlugin();
    PhotoManager.withPlugin(plugin);
    addTearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));
    library = InMemoryLibraryService();
    library.directories[''] = ['dest/'];
    downloadService = MockDownloadService();
    when(() => downloadService.dispose()).thenAnswer((_) async {});
    services = FakeServiceFactory(
      libraryService: library,
      downloadService: downloadService,
    );
    videoControllers = [];
    deleted = [];
    popResult = null;
    popped = false;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openViewer(
    WidgetTester tester,
    List<Photo> photos, {
    Map<String, String>? signedUrls,
    int initialIndex = 0,
    bool withCallback = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                popResult = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CloudPhotoViewer(
                      photos: photos,
                      signedUrls: signedUrls ?? _urls(photos),
                      initialIndex: initialIndex,
                      services: services,
                      onDeleted: withCallback ? deleted.add : null,
                      createVideoController: (url) {
                        final controller = FakeVideoPlayerController();
                        videoControllers.add(controller);
                        return controller;
                      },
                    ),
                  ),
                );
                popped = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  /// Alternates real time, for file I/O to complete, with frames.
  Future<void> waitForFileIo(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await settle(tester);
    }
  }

  Future<void> chooseMenu(WidgetTester tester, String item) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await settle(tester);
    await tester.tap(find.text(item));
    await settle(tester);
  }

  Finder inSnackBar(String text) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(text));

  group('CloudPhotoViewer pages', () {
    testCachedImageWidgets('shows the photo name and image', (tester) async {
      await openViewer(tester, [_photo('trips/a.jpg')]);

      expect(find.text('a.jpg'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
    });

    testCachedImageWidgets('shows a broken image without a URL', (
      tester,
    ) async {
      await openViewer(tester, [_photo('a.jpg')], signedUrls: {});

      expect(find.byIcon(Icons.broken_image), findsOneWidget);
    });

    testCachedImageWidgets('plays the current video and pauses on swipe', (
      tester,
    ) async {
      await openViewer(tester, [
        _photo('v.mp4', contentType: 'video/mp4'),
        _photo('b.jpg'),
      ]);

      expect(videoControllers.single.playCalls, equals(1));
      expect(find.byIcon(Icons.pause), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await settle(tester);

      expect(find.text('b.jpg'), findsOneWidget);
      expect(videoControllers.single.pauseCalls, equals(1));
    });

    testCachedImageWidgets('locks paging while zoomed in and resets', (
      tester,
    ) async {
      await openViewer(tester, [_photo('a.jpg'), _photo('b.jpg')]);

      final center = tester.getCenter(find.byType(InteractiveViewer));
      final first = await tester.startGesture(center - const Offset(20, 0));
      final second = await tester.startGesture(center + const Offset(20, 0));
      await tester.pump();
      await first.moveBy(const Offset(-120, 0));
      await second.moveBy(const Offset(120, 0));
      await tester.pump();
      await first.up();
      await second.up();
      await settle(tester);

      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );
    });
  });

  group('CloudPhotoViewer menu', () {
    testCachedImageWidgets('opens the info page with fetched details', (
      tester,
    ) async {
      library.details = Photo(objectId: 'a.jpg', cameraMake: 'Fujifilm');
      await openViewer(tester, [_photo('a.jpg')]);

      await chooseMenu(tester, 'Info');

      expect(find.byType(CloudPhotoInfoView), findsOneWidget);
      expect(find.text('Fujifilm'), findsOneWidget);
    });

    testCachedImageWidgets('shares a link to the photo bytes', (tester) async {
      await openViewer(tester, [_photo('trips/a b.jpg')]);

      await chooseMenu(tester, 'Share link');

      expect(
        channels.share.single.arguments['uri'],
        equals(
          'https://photos.a-b.ts.net:8081/v1/photos/bytes/trips/a%20b.jpg',
        ),
      );
    });
  });

  group('CloudPhotoViewer delete', () {
    Future<void> delete(WidgetTester tester) async {
      await chooseMenu(tester, 'Delete');
      expect(find.text('Delete Photo'), findsOneWidget);
      await tester.tap(find.text('Delete').last);
      await settle(tester);
    }

    testCachedImageWidgets('keeps the photo when cancelled', (tester) async {
      await openViewer(tester, [_photo('a.jpg')]);

      await chooseMenu(tester, 'Delete');
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(library.calls, isEmpty);
      expect(popped, isFalse);
    });

    testCachedImageWidgets('pops with the result without a callback', (
      tester,
    ) async {
      await openViewer(tester, [_photo('a.jpg')], withCallback: false);

      await delete(tester);

      final result = popResult as CloudPhotoViewerResult;
      expect(result.removed, isTrue);
      expect(result.oldObjectId, equals('a.jpg'));
    });

    testCachedImageWidgets('advances through the photos with a callback', (
      tester,
    ) async {
      await openViewer(tester, [
        _photo('a.jpg'),
        _photo('b.jpg'),
      ], initialIndex: 1);

      await delete(tester);
      expect(find.text('a.jpg'), findsOneWidget);
      expect(popped, isFalse);

      await delete(tester);
      expect(deleted, equals(['b.jpg', 'a.jpg']));
      expect(popped, isTrue);
      expect(popResult, isNull);
    });

    testCachedImageWidgets('reports a failed delete', (tester) async {
      library.failures.add('deletePhoto a.jpg');
      await openViewer(tester, [_photo('a.jpg')]);

      await delete(tester);

      expect(inSnackBar('Delete failed: deletePhoto failed'), findsOneWidget);
      expect(popped, isFalse);
    });
  });

  group('CloudPhotoViewer download', () {
    void stubDownload(Future<DownloadResult> Function(String objectId) answer) {
      when(
        () => downloadService.downloadPhoto(
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(
        (invocation) => answer(invocation.positionalArguments.first as String),
      );
    }

    DownloadResult result(String objectId) => DownloadResult(
      photo: _photo(objectId),
      data: Uint8List.fromList([1, 2, 3]),
    );

    testCachedImageWidgets('saves a photo to the library with progress', (
      tester,
    ) async {
      final done = Completer<DownloadResult>();
      when(
        () => downloadService.downloadPhoto(
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((invocation) {
        final onProgress =
            invocation.namedArguments[#onProgress] as void Function(int, int);
        onProgress(1024, 2048);
        return done.future;
      });
      await openViewer(tester, [_photo('a.jpg')]);

      await chooseMenu(tester, 'Download to Device');
      expect(find.text('Downloading'), findsOneWidget);
      expect(find.text('1.0 KB / 2.0 KB'), findsOneWidget);
      done.complete(result('a.jpg'));
      await settle(tester);

      expect(plugin.savedImages, equals(['a.jpg']));
      expect(inSnackBar('Saved to device: a.jpg'), findsOneWidget);
    });

    testCachedImageWidgets('shows that the size is unknown', (tester) async {
      stubDownload((_) => Completer<DownloadResult>().future);
      await openViewer(tester, [_photo('a.jpg', sizeBytes: 0)]);

      await chooseMenu(tester, 'Download to Device');

      expect(find.text('Starting download...'), findsOneWidget);
    });

    testCachedImageWidgets('reports a failed download', (tester) async {
      stubDownload((_) async => throw DownloadException('lost'));
      await openViewer(tester, [_photo('a.jpg')]);

      await chooseMenu(tester, 'Download to Device');

      expect(
        inSnackBar('Download failed: DownloadException: lost'),
        findsOneWidget,
      );
    });

    testCachedImageWidgets('saves a video through a temporary file', (
      tester,
    ) async {
      stubDownload((id) async => result(id));
      await openViewer(tester, [_photo('v.mp4', contentType: 'video/mp4')]);

      await chooseMenu(tester, 'Download to Device');
      await waitForFileIo(tester);

      expect(plugin.savedVideos, equals(['v.mp4']));
      expect(File('${tempDir.path}/v.mp4').existsSync(), isFalse);
      expect(inSnackBar('Saved to device: v.mp4'), findsOneWidget);
    });

    testCachedImageWidgets('saves a DNG file to the documents folder', (
      tester,
    ) async {
      stubDownload((id) async => result(id));
      await openViewer(tester, [
        _photo('raw.dng', contentType: 'image/x-adobe-dng'),
      ]);

      await chooseMenu(tester, 'Download to Device');
      await waitForFileIo(tester);

      expect(
        File('${tempDir.path}/raw.dng').readAsBytesSync(),
        equals([1, 2, 3]),
      );
      expect(plugin.savedImages, isEmpty);
    });
  });

  group('CloudPhotoViewer copy and move', () {
    Future<void> pick(WidgetTester tester, String item, String button) async {
      await chooseMenu(tester, item);
      await tester.enterText(find.byType(TextField), 'dest');
      await tester.tap(find.text(button).last);
      await settle(tester);
    }

    testCachedImageWidgets('copies the photo', (tester) async {
      await openViewer(tester, [_photo('a/x.jpg')]);

      await pick(tester, 'Copy to...', 'Copy');

      expect(library.calls, contains('copyPhoto a/x.jpg'));
      expect(inSnackBar('Copied to dest/x.jpg'), findsOneWidget);
      expect(popped, isFalse);
    });

    testCachedImageWidgets('moves the photo and closes', (tester) async {
      await openViewer(tester, [_photo('x.jpg')]);

      await pick(tester, 'Move to...', 'Move');

      expect(library.calls, contains('deletePhoto x.jpg'));
      final result = popResult as CloudPhotoViewerResult;
      expect(result.removed, isTrue);
      expect(result.oldObjectId, equals('x.jpg'));
    });

    testCachedImageWidgets('reports a failed copy', (tester) async {
      library.failures.add('copyPhoto x.jpg');
      await openViewer(tester, [_photo('x.jpg')]);

      await pick(tester, 'Copy to...', 'Copy');

      expect(inSnackBar('Copy failed: copyPhoto failed'), findsOneWidget);
    });

    testCachedImageWidgets('picker suggests, validates and cancels', (
      tester,
    ) async {
      await openViewer(tester, [_photo('x.jpg')]);
      await chooseMenu(tester, 'Move to...');
      expect(find.text('Move to Directory'), findsOneWidget);

      await tester.tap(find.text('Move'));
      await tester.pump();
      expect(find.text('Directory cannot be empty'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'de');
      await tester.pump();
      expect(find.text('Directory cannot be empty'), findsNothing);
      await tester.tap(find.text('dest/'));
      await tester.pump();
      await tester.tap(find.byTooltip('Refresh directories'));
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(library.calls.where((c) => !c.startsWith('list')), isEmpty);
    });

    testCachedImageWidgets('picker submits with the keyboard', (tester) async {
      await openViewer(tester, [_photo('x.jpg')]);
      await chooseMenu(tester, 'Copy to...');

      await tester.enterText(find.byType(TextField), 'kb/');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(inSnackBar('Copied to kb/x.jpg'), findsOneWidget);
    });

    testCachedImageWidgets('picker works without suggestions', (tester) async {
      library.listError = StateError('offline');
      await openViewer(tester, [_photo('x.jpg')]);
      await chooseMenu(tester, 'Copy to...');

      await tester.enterText(find.byType(TextField), 'd');
      await tester.pump();

      expect(find.byType(ListTile), findsNothing);
    });
  });

  group('CloudPhotoViewer rename', () {
    Future<void> rename(WidgetTester tester, String name) async {
      await chooseMenu(tester, 'Rename');
      await tester.enterText(find.byType(TextField), name);
      await tester.tap(find.text('Rename').last);
      await settle(tester);
    }

    testCachedImageWidgets('renames and returns the new ID', (tester) async {
      await openViewer(tester, [_photo('trips/old.jpg')]);

      await chooseMenu(tester, 'Rename');
      expect(find.text('Rename Photo'), findsOneWidget);
      expect(find.text('old'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'new');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      final result = popResult as CloudPhotoViewerResult;
      expect(result.removed, isFalse);
      expect(result.oldObjectId, equals('trips/old.jpg'));
      expect(result.newObjectId, equals('trips/new.jpg'));
      expect(inSnackBar('Renamed to new.jpg'), findsOneWidget);
    });

    testCachedImageWidgets('renames files without an extension', (
      tester,
    ) async {
      await openViewer(tester, [_photo('README')]);

      await rename(tester, 'NOTES');

      expect(
        (popResult as CloudPhotoViewerResult).newObjectId,
        equals('NOTES'),
      );
    });

    testCachedImageWidgets('ignores cancel and unchanged names', (
      tester,
    ) async {
      await openViewer(tester, [_photo('same.jpg')]);

      await chooseMenu(tester, 'Rename');
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      await rename(tester, 'same');
      await rename(tester, '');

      expect(library.calls, isEmpty);
    });

    testCachedImageWidgets('reports a failed rename', (tester) async {
      library.failures.add('renamePhoto a.jpg');
      await openViewer(tester, [_photo('a.jpg')]);

      await rename(tester, 'b');

      expect(inSnackBar('Rename failed: renamePhoto failed'), findsOneWidget);
      expect(popped, isFalse);
    });
  });
}
