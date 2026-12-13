import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/upload_service.dart';
import 'package:photos/widgets/photo_grid.dart';
import 'package:photos/widgets/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

/// Records the callbacks a [PhotoGrid] makes.
class _GridCallbacks {
  final List<int> selection = [];
  final List<(AssetEntity, int)> taps = [];
  final List<bool> loading = [];
  final List<String?> errors = [];
  final List<PhotoLoadProgress> progress = [];
}

void main() {
  late FakePhotoManagerPlugin plugin;
  late MockUploadService uploadService;
  late FakeServiceFactory services;
  late _GridCallbacks callbacks;
  late GlobalKey<PhotoGridState> gridKey;

  setUpAll(() {
    registerFallbackValue(<AssetEntity>[]);
  });

  setUp(() {
    setUpInMemoryPrefs();
    plugin = FakePhotoManagerPlugin();
    PhotoManager.withPlugin(plugin);
    uploadService = MockUploadService();
    when(() => uploadService.dispose()).thenAnswer((_) async {});
    services = FakeServiceFactory(
      uploadService: uploadService,
      libraryService: stubbedLibraryService(
        directories: ['trips', 'trips/2026/'],
      ),
    );
    callbacks = _GridCallbacks();
    gridKey = GlobalKey<PhotoGridState>();
  });

  tearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));

  Future<void> pumpGrid(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhotoGrid(
            key: gridKey,
            services: services,
            onSelectionChanged: callbacks.selection.add,
            onPhotoTap: (photo, index) => callbacks.taps.add((photo, index)),
            onLoadingChanged: callbacks.loading.add,
            onLoadError: callbacks.errors.add,
            onLoadProgress: callbacks.progress.add,
          ),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  /// Stubs [UploadService.uploadPhotos] to report progress for every photo
  /// and return [results] built from the uploaded photos.
  void stubUploads(
    List<UploadResult> Function(List<AssetEntity> photos) results,
  ) {
    when(
      () => uploadService.uploadPhotos(
        any(),
        onProgress: any(named: 'onProgress'),
        directoryPrefix: any(named: 'directoryPrefix'),
      ),
    ).thenAnswer((invocation) async {
      final photos = invocation.positionalArguments.first as List<AssetEntity>;
      final onProgress =
          invocation.namedArguments[#onProgress] as void Function(int, int)?;
      for (var i = 0; i < photos.length; i++) {
        onProgress?.call(i, photos.length);
      }
      return results(photos);
    });
  }

  UploadResult success(AssetEntity asset) => UploadResult.success(
    asset,
    UploadResponse(photo: Photo(objectId: asset.title)),
  );

  Future<void> selectPhotos(WidgetTester tester, List<String> ids) async {
    await tester.longPress(find.byKey(ValueKey(ids.first)));
    for (final id in ids.skip(1)) {
      await tester.tap(find.byKey(ValueKey(id)));
    }
    await tester.pump();
  }

  group('PhotoGrid permission', () {
    testWidgets('shows a spinner while loading', (tester) async {
      await tester.pumpWidget(MaterialApp(home: PhotoGrid(services: services)));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump();
    });

    testWidgets('explains denied access and opens settings', (tester) async {
      plugin.permission = PermissionState.denied;

      await pumpGrid(tester);

      expect(
        find.text('Photo access denied. Please grant permission in Settings.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Open Settings'));
      expect(plugin.openSettingCalls, equals(1));
    });

    testWidgets('explains limited access', (tester) async {
      plugin.permission = PermissionState.limited;

      await pumpGrid(tester);

      expect(
        find.text(
          'Limited photo access. Please grant full access in Settings.',
        ),
        findsOneWidget,
      );
    });
  });

  group('PhotoGrid loading', () {
    testWidgets('shows an empty state without albums', (tester) async {
      plugin.paths = [];

      await pumpGrid(tester);

      expect(find.text('No photos found'), findsOneWidget);
      expect(callbacks.loading, equals([false]));
      expect(callbacks.progress.single.total, equals(0));
      expect(gridKey.currentState!.totalPhotoCount, equals(0));
    });

    testWidgets('shows an error when albums cannot be listed', (tester) async {
      plugin.pathListError = StateError('no library');

      await pumpGrid(tester);

      expect(
        find.textContaining('Failed to load photos: Bad state: no library'),
        findsOneWidget,
      );
      expect(callbacks.loading, equals([false]));
    });

    testWidgets('groups photos by date, newest first', (tester) async {
      plugin.assets = [
        fakeAsset('old', created: DateTime(2026, 2, 14, 9)),
        fakeAsset('new1', created: DateTime(2026, 2, 15, 8)),
        fakeAsset('new2', created: DateTime(2026, 2, 15, 18)),
        fakeAsset('vid', created: DateTime(2026, 2, 13), type: AssetType.video),
      ];
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await pumpGrid(tester);

      expect(find.text('February 15, 2026'), findsOneWidget);
      expect(find.text('Sunday'), findsOneWidget);
      expect(find.text('2 photos'), findsOneWidget);
      expect(find.text('February 14, 2026'), findsOneWidget);
      expect(find.text('1 photo'), findsNWidgets(2));
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(
        gridKey.currentState!.displayOrderPhotos.map((p) => p.id),
        equals(['new2', 'new1', 'old', 'vid']),
      );
      expect(callbacks.loading, equals([false]));
      expect(callbacks.progress.single.loaded, equals(4));
      expect(plugin.thumbnailCalls, equals(4));
    });

    testWidgets('keeps loading pages until every photo is loaded', (
      tester,
    ) async {
      plugin.assets = [
        for (var i = 0; i < 120; i++)
          fakeAsset(
            'p$i',
            created: DateTime(2026, 1, 1).add(Duration(hours: i * 7)),
          ),
      ];

      await pumpGrid(tester);

      expect(callbacks.progress.map((p) => p.loaded), equals([50, 100, 120]));
      expect(callbacks.loading, equals([true, false]));
      expect(gridKey.currentState!.displayOrderPhotos, hasLength(120));
      expect(gridKey.currentState!.totalPhotoCount, equals(120));
      expect(gridKey.currentState!.hasLoadError, isFalse);
    });

    testWidgets('reports a failed page and resumes on retry', (tester) async {
      plugin.assets = [for (var i = 0; i < 70; i++) fakeAsset('p$i')];
      plugin.failRangeAfter = 1;

      await pumpGrid(tester);

      final state = gridKey.currentState!;
      expect(state.hasLoadError, isTrue);
      expect(state.loadError, contains('range failed'));
      expect(callbacks.errors.last, contains('range failed'));
      expect(callbacks.loading, equals([true, false]));

      plugin.failRangeAfter = null;
      expect(state.retryLoading(), isTrue);
      await tester.pump();
      await tester.pump();

      expect(state.hasLoadError, isFalse);
      expect(callbacks.errors.last, isNull);
      expect(state.displayOrderPhotos, hasLength(70));
      expect(callbacks.loading, equals([true, false, true, false]));
      expect(state.retryLoading(), isFalse);
    });

    testWidgets('reloads from the device from scratch', (tester) async {
      plugin.assets = [fakeAsset('a')];
      await pumpGrid(tester);
      await selectPhotos(tester, ['a']);

      plugin.assets = [fakeAsset('a'), fakeAsset('b')];
      gridKey.currentState!.reloadFromDevice();
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump();
      await tester.pump();

      expect(gridKey.currentState!.displayOrderPhotos, hasLength(2));
      expect(gridKey.currentState!.selectedCount, equals(0));
      expect(callbacks.selection.last, equals(0));
      expect(callbacks.errors.last, isNull);
    });
  });

  group('PhotoGrid selection', () {
    setUp(() {
      plugin.assets = [
        fakeAsset('a', created: DateTime(2026, 3, 2)),
        fakeAsset('b', created: DateTime(2026, 3, 1)),
        fakeAsset('c', created: DateTime(2026, 3, 1, 1)),
      ];
    });

    testWidgets('tapping a photo reports its display index', (tester) async {
      await pumpGrid(tester);

      await tester.tap(find.byKey(const ValueKey('b')));

      expect(callbacks.taps.single.$1.id, equals('b'));
      expect(callbacks.taps.single.$2, equals(2));
    });

    testWidgets('long press selects and taps toggle', (tester) async {
      await pumpGrid(tester);

      await tester.longPress(find.byKey(const ValueKey('a')));
      await tester.pump();
      expect(gridKey.currentState!.isSelectionMode, isTrue);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);

      await tester.longPress(find.byKey(const ValueKey('b')));
      await tester.tap(find.byKey(const ValueKey('c')));
      await tester.pump();
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));

      await tester.tap(find.byKey(const ValueKey('a')));
      await tester.tap(find.byKey(const ValueKey('c')));
      await tester.pump();

      expect(gridKey.currentState!.isSelectionMode, isFalse);
      expect(callbacks.selection, equals([1, 1, 2, 1, 0]));
      expect(callbacks.taps, isEmpty);
    });

    testWidgets('removePhoto drops the photo and its selection', (
      tester,
    ) async {
      await pumpGrid(tester);
      await selectPhotos(tester, ['a']);

      gridKey.currentState!.removePhoto('a');
      await tester.pump();

      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(callbacks.selection.last, equals(0));
    });

    testWidgets('replacePhoto shows the new photo in place', (tester) async {
      await pumpGrid(tester);

      gridKey.currentState!.replacePhoto(
        'b',
        fakeAsset('b2', created: DateTime(2026, 3, 1)),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('b')), findsNothing);
      expect(find.byKey(const ValueKey('b2')), findsOneWidget);
    });
  });

  group('PhotoGrid delete action', () {
    setUp(() {
      plugin.assets = [fakeAsset('a'), fakeAsset('b')];
    });

    testWidgets('does nothing without a selection', (tester) async {
      await pumpGrid(tester);

      await gridKey.currentState!.performAction(PhotoGridAction.delete);

      expect(plugin.deleteRequests, isEmpty);
    });

    testWidgets('deletes the selected photos', (tester) async {
      await pumpGrid(tester);
      await selectPhotos(tester, ['a']);

      await gridKey.currentState!.performAction(PhotoGridAction.delete);
      await tester.pump();

      expect(plugin.deleteRequests.single, equals(['a']));
      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(callbacks.selection.last, equals(0));
    });

    testWidgets('keeps the photos when nothing was deleted', (tester) async {
      plugin.deleteResult = [];
      await pumpGrid(tester);
      await selectPhotos(tester, ['a']);

      await gridKey.currentState!.performAction(PhotoGridAction.delete);
      await tester.pump();

      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(gridKey.currentState!.selectedCount, equals(1));
    });
  });

  group('PhotoGrid upload action', () {
    setUp(() {
      plugin.assets = [
        fakeAsset('a', title: 'a.jpg'),
        fakeAsset('b', title: 'b.jpg'),
      ];
    });

    Future<void> upload(WidgetTester tester, List<String> ids) async {
      await pumpGrid(tester);
      await selectPhotos(tester, ids);
      await gridKey.currentState!.performAction(PhotoGridAction.upload);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    testWidgets('uploads to the default directory and reports success', (
      tester,
    ) async {
      setUpInMemoryPrefs({
        SettingsPage.defaultDirectoryKey: 'inbox',
        SettingsPage.uploadTimeoutKey: 45,
      });
      stubUploads((photos) => photos.map(success).toList());

      await upload(tester, ['a', 'b']);

      expect(find.text('Successfully uploaded 2 photos'), findsOneWidget);
      verify(
        () => uploadService.uploadPhotos(
          any(),
          onProgress: any(named: 'onProgress'),
          directoryPrefix: 'inbox',
        ),
      ).called(1);
      verify(() => uploadService.dispose()).called(1);
      expect(services.lastUploadTimeout, equals(const Duration(seconds: 45)));
      expect(callbacks.selection.last, equals(0));
      expect(plugin.deleteRequests, isEmpty);
    });

    testWidgets('deletes uploaded photos when configured', (tester) async {
      setUpInMemoryPrefs({SettingsPage.deleteAfterUploadKey: true});
      stubUploads((photos) => photos.map(success).toList());

      await upload(tester, ['a']);

      expect(
        find.text('Successfully uploaded and deleted 1 photo'),
        findsOneWidget,
      );
      expect(plugin.deleteRequests.single, equals(['a']));
      expect(find.byKey(const ValueKey('a')), findsNothing);
    });

    testWidgets('reports failed uploads', (tester) async {
      stubUploads(
        (photos) => [
          success(photos.first),
          UploadResult.failure(photos.last, 'boom'),
        ],
      );

      await upload(tester, ['a', 'b']);

      expect(find.text('Uploaded 1, failed 1'), findsOneWidget);
    });

    group('after a timeout', () {
      void stubTimeout({required bool withSuccess}) {
        stubUploads(
          (photos) => [
            if (withSuccess) success(photos.first),
            UploadResult.timeout(photos.last, 'too slow'),
            if (!withSuccess) UploadResult.failure(photos.first, 'boom'),
          ],
        );
      }

      testWidgets('offers to keep the uploaded photos', (tester) async {
        stubTimeout(withSuccess: true);

        await upload(tester, ['a', 'b']);

        expect(find.text('Upload Timed Out'), findsOneWidget);
        expect(
          find.text('Upload timed out while uploading "b.jpg".'),
          findsOneWidget,
        );
        expect(
          find.text('1 photo was successfully uploaded before the timeout.'),
          findsOneWidget,
        );

        await tester.tap(find.text('Keep Uploaded'));
        await tester.pump();
        await tester.pump();

        expect(find.text('Uploaded 1, timed out on 1'), findsOneWidget);
      });

      testWidgets('deletes the uploaded photos on request', (tester) async {
        stubTimeout(withSuccess: true);
        final deleted = Completer<Map<String, bool>>();
        when(
          () => uploadService.deleteUploadedPhotos(any()),
        ).thenAnswer((_) => deleted.future);

        await upload(tester, ['a', 'b']);
        await tester.tap(find.text('Delete Uploaded'));
        await tester.pump();
        expect(find.text('Deleting Uploaded Photos'), findsOneWidget);
        expect(find.text('Removing 1 uploaded photos...'), findsOneWidget);
        deleted.complete({'a.jpg': true});
        await tester.pump();
        await tester.pump();

        expect(
          find.text('Upload cancelled - uploaded photos deleted'),
          findsOneWidget,
        );
        expect(callbacks.selection.last, equals(0));
      });

      testWidgets('reports when nothing was uploaded', (tester) async {
        stubTimeout(withSuccess: false);

        await upload(tester, ['a', 'b']);
        expect(find.text('No photos were uploaded.'), findsOneWidget);

        await tester.tap(find.text('OK'));
        await tester.pump();
        await tester.pump();

        expect(
          find.text('Uploaded 0, timed out on 1, failed 1'),
          findsOneWidget,
        );
      });
    });

    testWidgets('does nothing without a selection', (tester) async {
      await pumpGrid(tester);

      await gridKey.currentState!.performAction(PhotoGridAction.upload);
      await gridKey.currentState!.performAction(PhotoGridAction.uploadTo);
      await tester.pump();

      expect(find.byType(AlertDialog), findsNothing);
      expect(services.requested, isEmpty);
    });
  });

  group('PhotoGrid upload-to action', () {
    setUp(() {
      plugin.assets = [fakeAsset('a', title: 'a.jpg')];
      stubUploads((photos) => photos.map(success).toList());
    });

    Future<void> openDialog(WidgetTester tester) async {
      await pumpGrid(tester);
      await selectPhotos(tester, ['a']);
      await gridKey.currentState!.performAction(PhotoGridAction.uploadTo);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    testWidgets('prefills the last directory and uploads there', (
      tester,
    ) async {
      setUpInMemoryPrefs({SettingsPage.lastUploadToDirectoryKey: 'old/dir'});

      await openDialog(tester);

      expect(find.text('Upload to Directory'), findsOneWidget);
      expect(find.text('old/dir'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'new/dir');
      await tester.tap(find.text('Upload'));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }

      expect(find.text('Successfully uploaded 1 photo'), findsOneWidget);
      verify(
        () => uploadService.uploadPhotos(
          any(),
          onProgress: any(named: 'onProgress'),
          directoryPrefix: 'new/dir',
        ),
      ).called(1);
      expect(
        await SharedPreferencesAsync().getString(
          SettingsPage.lastUploadToDirectoryKey,
        ),
        equals('new/dir'),
      );
    });

    testWidgets('requires a directory', (tester) async {
      await openDialog(tester);

      await tester.tap(find.text('Upload'));
      await tester.pump();
      expect(find.text('Directory cannot be empty'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'x');
      await tester.pump();
      expect(find.text('Directory cannot be empty'), findsNothing);
    });

    testWidgets('suggests directories from the server', (tester) async {
      await openDialog(tester);

      await tester.enterText(find.byType(TextField), 'trip');
      await tester.pump();
      expect(find.text('trips/'), findsOneWidget);
      expect(find.text('trips/2026/'), findsOneWidget);

      await tester.tap(find.text('trips/2026/'));
      await tester.pump();
      await tester.tap(find.byTooltip('Refresh directories'));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.text('Upload'));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      verify(
        () => uploadService.uploadPhotos(
          any(),
          onProgress: any(named: 'onProgress'),
          directoryPrefix: 'trips/2026/',
        ),
      ).called(1);
    });

    testWidgets('submits with the keyboard and cancels', (tester) async {
      await openDialog(tester);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);

      await gridKey.currentState!.performAction(PhotoGridAction.uploadTo);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.enterText(find.byType(TextField), 'kb');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      expect(find.text('Successfully uploaded 1 photo'), findsOneWidget);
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
      services = FakeServiceFactory(
        uploadService: uploadService,
        libraryService: failing,
      );

      await openDialog(tester);
      await tester.enterText(find.byType(TextField), 't');
      await tester.pump();

      expect(find.byType(ListTile), findsNothing);
      expect(find.byTooltip('Refresh directories'), findsOneWidget);
    });
  });

  group('PhotoThumbnail', () {
    testWidgets('shows the thumbnail, video badge and selection', (
      tester,
    ) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoThumbnail(
            asset: fakeAsset('v', type: AssetType.video),
            isSelected: true,
            onTap: () => taps++,
            onLongPress: () => longPresses++,
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump();

      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await tester.tap(find.byType(PhotoThumbnail));
      await tester.longPress(find.byType(PhotoThumbnail));
      expect(taps, equals(1));
      expect(longPresses, equals(1));
    });
  });
}
