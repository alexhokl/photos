import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/upload_service.dart';
import 'package:photos/widgets/photo_info_view.dart';
import 'package:photos/widgets/photo_viewer.dart';
import 'package:photos/widgets/settings_page.dart';

import 'helpers/fakes.dart';

void main() {
  late FakePhotoManagerPlugin plugin;
  late MockUploadService uploadService;
  late FakeServiceFactory services;
  late List<FakeVideoPlayerController> videoControllers;
  late Object? popResult;
  late bool popped;
  late List<String> deleted;
  late List<(String, AssetEntity)> replaced;

  final jpeg = Uint8List.fromList(
    img.encodeJpg(img.Image(width: 4, height: 2)),
  );

  setUpAll(() {
    registerFallbackValue(TestAssetEntity('fallback'));
  });

  setUp(() {
    setUpInMemoryPrefs();
    plugin = FakePhotoManagerPlugin();
    PhotoManager.withPlugin(plugin);
    uploadService = MockUploadService();
    when(() => uploadService.dispose()).thenAnswer((_) async {});
    services = FakeServiceFactory(
      uploadService: uploadService,
      libraryService: stubbedLibraryService(directories: ['albums']),
    );
    videoControllers = [];
    popResult = null;
    popped = false;
    deleted = [];
    replaced = [];
  });

  tearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Opens a [PhotoViewer] from a host page, recording what it pops with.
  Future<void> openViewer(
    WidgetTester tester,
    List<AssetEntity> assets, {
    int initialIndex = 0,
    bool withCallbacks = true,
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
                    builder: (_) => PhotoViewer(
                      assets: assets,
                      initialIndex: initialIndex,
                      services: services,
                      onDeleted: withCallbacks ? deleted.add : null,
                      onReplaced: withCallbacks
                          ? (oldId, asset) => replaced.add((oldId, asset))
                          : null,
                      createVideoController: (file) {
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

  Future<void> chooseMenu(WidgetTester tester, String item) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await settle(tester);
    await tester.tap(find.text(item));
    await settle(tester);
  }

  /// Lets real work (an isolate or file I/O) finish, then pumps.
  Future<void> waitForRealWork(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await settle(tester);
  }

  group('PhotoViewer pages', () {
    testWidgets('shows the photo and its title', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
      ]);

      expect(find.text('a.jpg'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
    });

    testWidgets('falls back to a generic title and a broken image', (
      tester,
    ) async {
      await openViewer(tester, [TestAssetEntity('a')]);

      expect(find.text('Photo'), findsOneWidget);
      expect(find.byIcon(Icons.broken_image), findsOneWidget);
    });

    testWidgets('swipes between photos and videos', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
        TestAssetEntity(
          'v',
          type: AssetType.video,
          videoFile: File('/tmp/v.mp4'),
        ),
        for (var i = 0; i < 4; i++)
          TestAssetEntity('p$i', title: 'p$i.jpg', bytes: kTransparentPng),
      ]);

      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await settle(tester);
      expect(find.text('Video'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.pump();
      expect(videoControllers.single.value.isPlaying, isTrue);

      for (var i = 0; i < 4; i++) {
        await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
        await settle(tester);
      }
      expect(find.text('p3.jpg'), findsOneWidget);
      expect(videoControllers.single.pauseCalls, greaterThan(0));
    });

    testWidgets('locks paging while zoomed in', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
        TestAssetEntity('b', title: 'b.jpg', bytes: kTransparentPng),
      ]);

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

      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.physics, isA<NeverScrollableScrollPhysics>());
    });
  });

  group('PhotoViewer menu', () {
    testWidgets('offers rotation only for photos', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('v', type: AssetType.video, title: 'clip.mp4'),
      ]);

      await tester.tap(find.byIcon(Icons.more_vert));
      await settle(tester);

      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Rotate anti-clockwise'), findsNothing);
      expect(find.text('Failed to load video'), findsOneWidget);
    });

    testWidgets('opens the info page', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
      ]);

      await chooseMenu(tester, 'Info');

      expect(find.byType(PhotoInfoView), findsOneWidget);
      expect(find.text('Metadata'), findsOneWidget);
    });
  });

  group('PhotoViewer delete', () {
    testWidgets('pops with the ID without a callback', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', bytes: kTransparentPng),
      ], withCallbacks: false);

      await chooseMenu(tester, 'Delete');

      expect(plugin.deleteRequests.single, equals(['a']));
      expect(popResult, equals('a'));
    });

    testWidgets('advances to the next photo with a callback', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
        TestAssetEntity('b', title: 'b.jpg', bytes: kTransparentPng),
        TestAssetEntity('c', title: 'c.jpg', bytes: kTransparentPng),
      ], initialIndex: 2);

      await chooseMenu(tester, 'Delete');

      expect(deleted, equals(['c']));
      expect(popped, isFalse);
      expect(find.text('b.jpg'), findsOneWidget);

      await chooseMenu(tester, 'Delete');
      expect(find.text('a.jpg'), findsOneWidget);

      await chooseMenu(tester, 'Delete');
      expect(deleted, equals(['c', 'b', 'a']));
      expect(popped, isTrue);
      expect(popResult, isNull);
    });

    testWidgets('stays when the platform deleted nothing', (tester) async {
      plugin.deleteResult = [];
      await openViewer(tester, [TestAssetEntity('a', bytes: kTransparentPng)]);

      await chooseMenu(tester, 'Delete');

      expect(deleted, isEmpty);
      expect(popped, isFalse);
    });
  });

  group('PhotoViewer rename', () {
    Future<void> rename(WidgetTester tester, String name) async {
      await chooseMenu(tester, 'Rename');
      await tester.enterText(find.byType(TextField), name);
      await tester.tap(find.text('Rename').last);
      await settle(tester);
    }

    testWidgets('saves the photo under the new name', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'old.jpg', bytes: kTransparentPng),
      ]);

      await chooseMenu(tester, 'Rename');
      expect(find.text('Rename Photo'), findsOneWidget);
      expect(find.text('old'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'new');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(plugin.savedImages, equals(['new.jpg']));
      expect(plugin.deleteRequests.single, equals(['a']));
      expect(find.text('Renamed to new.jpg'), findsOneWidget);
      expect(popResult, equals('a'));
    });

    testWidgets('saves a video under the new name', (tester) async {
      await openViewer(tester, [
        TestAssetEntity(
          'v',
          title: 'clip',
          type: AssetType.video,
          videoFile: File('/tmp/clip'),
        ),
      ]);

      await chooseMenu(tester, 'Rename');
      expect(find.text('Rename Video'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'movie');
      await tester.tap(find.text('Rename').last);
      await settle(tester);

      expect(plugin.savedVideos, equals(['movie']));
      expect(popResult, equals('v'));
    });

    testWidgets('ignores cancel and unchanged names', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'same.jpg', bytes: kTransparentPng),
      ]);

      await chooseMenu(tester, 'Rename');
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      await rename(tester, 'same');
      await rename(tester, '');

      expect(plugin.savedImages, isEmpty);
      expect(popped, isFalse);
    });

    testWidgets('reports a missing video file', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('v', title: 'clip.mp4', type: AssetType.video),
      ]);

      await rename(tester, 'other');

      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Could not access video file'),
        ),
        findsOneWidget,
      );
      expect(plugin.savedVideos, isEmpty);
    });

    testWidgets('reports missing photo data', (tester) async {
      await openViewer(tester, [TestAssetEntity('a', title: 'a.jpg')]);

      await rename(tester, 'other');

      expect(find.text('Could not access photo data'), findsOneWidget);
    });

    testWidgets('reports a failed save', (tester) async {
      plugin.saveError = StateError('disk full');
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
      ]);

      await rename(tester, 'other');

      expect(find.text('Rename failed: Bad state: disk full'), findsOneWidget);
      expect(popped, isFalse);
    });
  });

  group('PhotoViewer rotate', () {
    Future<void> rotate(WidgetTester tester) async {
      await chooseMenu(tester, 'Rotate anti-clockwise');
      await waitForRealWork(tester);
    }

    testWidgets('replaces the photo with a rotated copy', (tester) async {
      plugin.savedAsset = TestAssetEntity(
        'rotated',
        title: 'r.jpg',
        bytes: kTransparentPng,
      );
      await openViewer(tester, [
        TestAssetEntity(
          'a',
          title: 'r.jpg',
          bytes: jpeg,
          latLng: const LatLng(latitude: 22.3, longitude: 114.2),
        ),
      ]);

      await chooseMenu(tester, 'Rotate anti-clockwise');
      expect(find.text('Rotating'), findsOneWidget);
      await waitForRealWork(tester);

      expect(plugin.savedImages, equals(['r.jpg']));
      expect(plugin.deleteRequests.single, equals(['a']));
      expect(replaced.single.$1, equals('a'));
      expect(find.text('Rotated r.jpg'), findsOneWidget);
      expect(popped, isFalse);
    });

    testWidgets('pops with the ID without a callback', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.png', bytes: kTransparentPng),
      ], withCallbacks: false);

      await rotate(tester);

      expect(popResult, equals('a'));
    });

    testWidgets('reports missing photo data', (tester) async {
      await openViewer(tester, [TestAssetEntity('a', title: 'a.jpg')]);

      await rotate(tester);

      expect(find.text('Could not access photo data'), findsOneWidget);
      expect(find.text('Rotating'), findsNothing);
    });

    testWidgets('reports an undecodable image', (tester) async {
      await openViewer(tester, [
        TestAssetEntity('a', bytes: Uint8List.fromList([1, 2, 3])),
      ]);

      await rotate(tester);
      // The page itself cannot show the bytes either.
      expect(tester.takeException(), isNotNull);

      expect(
        find.text('Rotate failed: unsupported image format'),
        findsOneWidget,
      );
    });

    testWidgets('reports platform errors', (tester) async {
      plugin.saveError = PlatformException(code: 'E', message: 'no access');
      await openViewer(tester, [TestAssetEntity('a', bytes: jpeg)]);

      await rotate(tester);

      expect(find.text('Rotate failed: no access'), findsOneWidget);
    });

    testWidgets('reports other errors by type', (tester) async {
      plugin.saveError = StateError('nope');
      await openViewer(tester, [TestAssetEntity('a', bytes: jpeg)]);

      await rotate(tester);

      expect(find.text('Rotate failed: StateError'), findsOneWidget);
    });
  });

  group('PhotoViewer upload', () {
    void stubUpload(Future<UploadResponse> Function() answer) {
      when(
        () => uploadService.uploadPhoto(
          any(),
          directoryPrefix: any(named: 'directoryPrefix'),
        ),
      ).thenAnswer((_) => answer());
    }

    testWidgets('uploads to the default directory', (tester) async {
      setUpInMemoryPrefs({SettingsPage.defaultDirectoryKey: 'inbox'});
      final response = Completer<UploadResponse>();
      stubUpload(() => response.future);
      await openViewer(tester, [
        TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
      ]);

      await chooseMenu(tester, 'Upload');
      expect(find.text('Uploading'), findsOneWidget);
      response.complete(UploadResponse(photo: Photo(objectId: 'inbox/a.jpg')));
      await settle(tester);

      expect(find.text('Uploaded: inbox/a.jpg'), findsOneWidget);
      verify(
        () => uploadService.uploadPhoto(any(), directoryPrefix: 'inbox'),
      ).called(1);
      verify(() => uploadService.dispose()).called(1);
      expect(popped, isFalse);
    });

    testWidgets('deletes and closes when configured', (tester) async {
      setUpInMemoryPrefs({SettingsPage.deleteAfterUploadKey: true});
      stubUpload(() async => UploadResponse(photo: Photo(objectId: 'a.jpg')));
      await openViewer(tester, [TestAssetEntity('a', bytes: kTransparentPng)]);

      await chooseMenu(tester, 'Upload');

      expect(plugin.deleteRequests.single, equals(['a']));
      expect(find.text('Uploaded and deleted: a.jpg'), findsOneWidget);
      expect(popResult, equals('a'));
    });

    testWidgets('reports a failed upload', (tester) async {
      stubUpload(() async => throw UploadException('no network'));
      await openViewer(tester, [TestAssetEntity('a', bytes: kTransparentPng)]);

      await chooseMenu(tester, 'Upload');

      expect(find.text('Upload failed: no network'), findsOneWidget);
      expect(find.text('Uploading'), findsNothing);
    });

    group('to a directory', () {
      Future<void> uploadTo(WidgetTester tester, String directory) async {
        await chooseMenu(tester, 'Upload to...');
        await tester.enterText(find.byType(TextField), directory);
        await tester.tap(find.text('Upload'));
        await settle(tester);
      }

      testWidgets('uploads to the chosen directory', (tester) async {
        final response = Completer<UploadResponse>();
        stubUpload(() => response.future);
        await openViewer(tester, [
          TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
        ]);

        await uploadTo(tester, 'albums/x');
        expect(find.text('to albums/x'), findsOneWidget);
        response.complete(
          UploadResponse(photo: Photo(objectId: 'albums/x/a.jpg')),
        );
        await settle(tester);

        expect(find.text('Uploaded: albums/x/a.jpg'), findsOneWidget);
        verify(
          () => uploadService.uploadPhoto(any(), directoryPrefix: 'albums/x'),
        ).called(1);
      });

      testWidgets('deletes and closes when configured', (tester) async {
        setUpInMemoryPrefs({SettingsPage.deleteAfterUploadKey: true});
        stubUpload(
          () async => UploadResponse(photo: Photo(objectId: 'd/a.jpg')),
        );
        await openViewer(tester, [
          TestAssetEntity('a', bytes: kTransparentPng),
        ]);

        await uploadTo(tester, 'd');

        expect(find.text('Uploaded and deleted: d/a.jpg'), findsOneWidget);
        expect(popResult, equals('a'));
      });

      testWidgets('reports a failed upload', (tester) async {
        stubUpload(() async => throw UploadException('denied'));
        await openViewer(tester, [
          TestAssetEntity('a', bytes: kTransparentPng),
        ]);

        await uploadTo(tester, 'd');

        expect(find.text('Upload failed: denied'), findsOneWidget);
      });

      testWidgets('suggests directories and validates input', (tester) async {
        await openViewer(tester, [
          TestAssetEntity('a', bytes: kTransparentPng),
        ]);
        await chooseMenu(tester, 'Upload to...');

        await tester.tap(find.text('Upload'));
        await tester.pump();
        expect(find.text('Directory cannot be empty'), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'alb');
        await tester.pump();
        expect(find.text('Directory cannot be empty'), findsNothing);
        expect(find.text('albums/'), findsOneWidget);
        await tester.tap(find.text('albums/'));
        await tester.pump();

        await tester.tap(find.byTooltip('Refresh directories'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), '');
        await tester.pump();
        expect(find.text('albums/'), findsOneWidget);
        await tester.tap(find.text('albums/'));
        await tester.pump();

        await tester.tap(find.text('Cancel'));
        await settle(tester);
        expect(find.text('Upload to Directory'), findsNothing);
      });

      testWidgets('submits with the keyboard', (tester) async {
        stubUpload(
          () async => UploadResponse(photo: Photo(objectId: 'k/a.jpg')),
        );
        await openViewer(tester, [
          TestAssetEntity('a', bytes: kTransparentPng),
        ]);
        await chooseMenu(tester, 'Upload to...');

        await tester.enterText(find.byType(TextField), 'k');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);

        expect(find.text('Uploaded: k/a.jpg'), findsOneWidget);
      });

      testWidgets('works without directory suggestions', (tester) async {
        final failing = MockLibraryService();
        when(() => failing.dispose()).thenAnswer((_) async {});
        when(
          () => failing.listDirectories(
            prefix: any(named: 'prefix'),
            recursive: any(named: 'recursive'),
          ),
        ).thenThrow(StateError('offline'));
        services = FakeServiceFactory(libraryService: failing);
        await openViewer(tester, [
          TestAssetEntity('a', bytes: kTransparentPng),
        ]);

        await chooseMenu(tester, 'Upload to...');
        await tester.enterText(find.byType(TextField), 'a');
        await tester.pump();

        expect(find.byType(ListTile), findsNothing);
      });
    });
  });
}
