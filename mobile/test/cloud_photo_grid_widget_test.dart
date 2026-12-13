import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/download_service.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/widgets/cloud_photo_grid.dart';
import 'package:photos/widgets/cloud_photo_viewer.dart';
import 'package:photos/widgets/settings_page.dart';

import 'helpers/fakes.dart';

Photo _photo(String objectId, {String contentType = 'image/jpeg'}) => Photo(
  objectId: objectId,
  filename: objectId.split('/').last,
  contentType: contentType,
  sizeBytes: Int64(3),
);

void main() {
  late InMemoryLibraryService library;
  late MockDownloadService downloadService;
  late FakePhotoManagerPlugin plugin;
  late FakeServiceFactory services;
  late List<int> selection;
  late GlobalKey<CloudPhotoGridState> gridKey;

  setUp(() {
    setUpInMemoryPrefs();
    useInMemoryImageCache();
    plugin = FakePhotoManagerPlugin();
    PhotoManager.withPlugin(plugin);
    library = InMemoryLibraryService();
    downloadService = MockDownloadService();
    when(() => downloadService.dispose()).thenAnswer((_) async {});
    services = FakeServiceFactory(
      libraryService: library,
      downloadService: downloadService,
    );
    selection = [];
    gridKey = GlobalKey<CloudPhotoGridState>();
  });

  tearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Widget grid({bool isActive = true}) => MaterialApp(
    home: Scaffold(
      body: CloudPhotoGrid(
        key: gridKey,
        services: services,
        isActive: isActive,
        onSelectionChanged: selection.add,
      ),
    ),
  );

  Future<void> pumpGrid(WidgetTester tester) async {
    await tester.pumpWidget(grid());
    await settle(tester);
  }

  CloudPhotoGridState state() => gridKey.currentState!;

  Finder thumbnail(int index) => find
      .byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_CloudPhotoThumbnail',
      )
      .at(index);

  Finder inSnackBar(String text) =>
      find.descendant(of: find.byType(SnackBar), matching: find.text(text));

  group('CloudPhotoGrid loading', () {
    testCachedImageWidgets('shows a spinner, then the directory', (
      tester,
    ) async {
      library.directories[''] = ['2025/', '2026'];
      library.photos[''] = [_photo('a.jpg'), _photo('b.jpg')];

      await tester.pumpWidget(grid());
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await settle(tester);

      expect(find.text('Cloud'), findsOneWidget);
      expect(find.text('2025'), findsOneWidget);
      expect(find.text('2026'), findsOneWidget);
      expect(find.text('2 items'), findsOneWidget);
      expect(thumbnail(1), findsOneWidget);
      expect(state().currentPrefix, isEmpty);
      expect(state().photos, hasLength(2));
      expect(state().signedUrls['a.jpg'], equals('https://cdn.test/a.jpg'));
    });

    testCachedImageWidgets('waits until it becomes active', (tester) async {
      await tester.pumpWidget(grid(isActive: false));
      await settle(tester);
      expect(library.calls, isEmpty);

      await tester.pumpWidget(grid());
      await settle(tester);

      expect(library.calls, contains('listPhotos'));
      expect(find.text('No photos in this directory'), findsOneWidget);
    });

    testCachedImageWidgets('starts in the default directory', (tester) async {
      setUpInMemoryPrefs({SettingsPage.defaultDirectoryKey: 'a/b'});
      library.directories['a/b/'] = ['a/b/c/'];

      await pumpGrid(tester);

      expect(state().currentPrefix, equals('a/b/'));
      expect(find.text('a'), findsOneWidget);
      expect(find.text('b'), findsOneWidget);
      expect(find.text('c'), findsOneWidget);
      expect(find.text('No photos in this directory'), findsNothing);
    });

    testCachedImageWidgets('shows library errors and retries', (tester) async {
      library.listError = LibraryException('unavailable');

      await pumpGrid(tester);
      expect(find.text('Failed to load photos: unavailable'), findsOneWidget);

      library.listError = StateError('odd');
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(
        find.text('Failed to load photos: Bad state: odd'),
        findsOneWidget,
      );

      library.listError = null;
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(find.text('No photos in this directory'), findsOneWidget);
    });

    testCachedImageWidgets('loads more photos when scrolled to the end', (
      tester,
    ) async {
      library.photos[''] = [for (var i = 0; i < 70; i++) _photo('p$i.jpg')];

      await pumpGrid(tester);
      expect(state().photos, hasLength(50));

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -9000));
      await settle(tester);

      expect(state().photos, hasLength(70));
      expect(library.calls, contains('listPhotos  50'));
    });

    testCachedImageWidgets('keeps the photos when loading more fails', (
      tester,
    ) async {
      library.photos[''] = [for (var i = 0; i < 70; i++) _photo('p$i.jpg')];
      await pumpGrid(tester);

      library.listError = StateError('offline');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -9000));
      await settle(tester);

      expect(state().photos, hasLength(50));
    });

    testCachedImageWidgets('creates thumbnails for videos and DNG files', (
      tester,
    ) async {
      library.photos[''] = [
        _photo('v.mp4', contentType: 'video/mp4'),
        _photo('raw.dng', contentType: 'image/x-adobe-dng'),
        _photo('old.mp4', contentType: 'video/mp4')
          ..thumbnailObjectId = 'old.jpg',
        _photo('bad.mp4', contentType: 'video/mp4'),
        _photo('bad2.mp4', contentType: 'video/mp4')
          ..thumbnailObjectId = 'bad2.jpg',
        _photo('nourl.jpg'),
      ];
      library.failures.addAll([
        'generateVideoThumbnail bad.mp4',
        'generateSignedUrl bad2.jpg',
        'generateSignedUrl nourl.jpg',
      ]);

      await pumpGrid(tester);

      expect(
        library.calls,
        containsAll([
          'generateVideoThumbnail v.mp4',
          'generateDngPreview raw.dng',
          'generateSignedUrl old.jpg',
        ]),
      );
      expect(state().photos.first.thumbnailObjectId, equals('v.mp4.jpg'));
      expect(state().signedUrls.containsKey('nourl.jpg'), isFalse);
      expect(find.byIcon(Icons.play_arrow), findsNWidgets(4));
    });
  });

  group('CloudPhotoGrid navigation', () {
    setUp(() {
      library.directories[''] = ['a/'];
      library.directories['a/'] = ['a/b/'];
      library.directories['a/b/'] = ['a/b/c'];
    });

    testCachedImageWidgets('opens directories and breadcrumbs', (tester) async {
      await pumpGrid(tester);

      await tester.tap(find.text('a'));
      await settle(tester);
      expect(state().currentPrefix, equals('a/'));

      await tester.tap(find.text('b'));
      await settle(tester);
      await tester.tap(find.text('c'));
      await settle(tester);
      expect(state().currentPrefix, equals('a/b/c/'));

      await tester.tap(find.text('a'));
      await settle(tester);
      expect(state().currentPrefix, equals('a/'));

      await tester.tap(find.text('Cloud'));
      await settle(tester);
      expect(state().currentPrefix, isEmpty);
    });

    testCachedImageWidgets('refreshes the directory', (tester) async {
      await pumpGrid(tester);
      library.calls.clear();

      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expect(library.calls, contains('listPhotos'));

      library.calls.clear();
      tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(library.calls, contains('listPhotos'));
    });
  });

  group('CloudPhotoGrid edit path', () {
    Future<void> editPath(WidgetTester tester, String path) async {
      await tester.tap(find.byTooltip('Edit path'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), path);
      await tester.tap(find.text('Move'));
      await settle(tester);
    }

    testCachedImageWidgets('cancels without changes', (tester) async {
      await pumpGrid(tester);
      library.calls.clear();

      await tester.tap(find.byTooltip('Edit path'));
      await settle(tester);
      expect(find.text('Edit Path'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(library.calls, isEmpty);
    });

    testCachedImageWidgets('reloads an unchanged path', (tester) async {
      await pumpGrid(tester);
      library.calls.clear();

      await tester.tap(find.byTooltip('Edit path'));
      await settle(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(library.calls, equals(['listDirectories ', 'listPhotos']));
    });

    testCachedImageWidgets('moves every photo to the new path', (tester) async {
      setUpInMemoryPrefs({SettingsPage.defaultDirectoryKey: 'old/'});
      library.photos['old/'] = [
        for (var i = 0; i < 55; i++) _photo('old/p$i.jpg'),
      ];
      library.failures.add('copyPhoto old/p3.jpg');
      await pumpGrid(tester);

      await editPath(tester, 'new');

      expect(library.calls, contains('copyPhoto old/p54.jpg'));
      expect(inSnackBar('Moved 54, failed 1'), findsOneWidget);
      expect(state().currentPrefix, equals('new/'));
    });

    testCachedImageWidgets('reports a full move', (tester) async {
      setUpInMemoryPrefs({SettingsPage.defaultDirectoryKey: 'old/'});
      library.photos['old/'] = [_photo('old/p.jpg')];
      await pumpGrid(tester);

      await editPath(tester, 'new/');

      expect(inSnackBar('Moved 1 photo'), findsOneWidget);
      expect(library.calls, contains('deletePhoto old/p.jpg'));
    });

    testCachedImageWidgets('opens an empty source path at the new path', (
      tester,
    ) async {
      await pumpGrid(tester);

      await editPath(tester, 'elsewhere');

      expect(find.text('Moving photos...'), findsNothing);
      expect(state().currentPrefix, equals('elsewhere/'));
    });
  });

  group('CloudPhotoGrid selection and actions', () {
    setUp(() {
      library.directories[''] = ['dest/'];
      library.photos[''] = [_photo('a.jpg'), _photo('b.jpg'), _photo('c.jpg')];
    });

    testCachedImageWidgets('long press selects and taps toggle', (
      tester,
    ) async {
      await pumpGrid(tester);

      await select(tester, [0, 1]);
      expect(state().isSelectionMode, isTrue);
      expect(state().selectedCount, equals(2));
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));

      await tester.longPress(thumbnail(2));
      await tester.tap(thumbnail(0));
      await tester.tap(thumbnail(1));
      await tester.tap(thumbnail(2));
      await tester.pump();

      expect(state().isSelectionMode, isFalse);
      expect(selection.last, equals(0));
    });

    testCachedImageWidgets('actions do nothing without a selection', (
      tester,
    ) async {
      await pumpGrid(tester);

      for (final action in CloudPhotoGridAction.values) {
        await state().performAction(action);
      }
      await tester.pump();

      expect(find.byType(AlertDialog), findsNothing);
    });

    group('delete', () {
      testCachedImageWidgets('asks before deleting', (tester) async {
        await pumpGrid(tester);
        await select(tester, [0]);

        final done = state().performAction(CloudPhotoGridAction.delete);
        await settle(tester);
        expect(
          find.text(
            'Delete 1 photo from cloud storage? This cannot be undone.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await settle(tester);
        await done;

        expect(library.calls.where((c) => c.startsWith('delete')), isEmpty);
      });

      testCachedImageWidgets('deletes the selected photos', (tester) async {
        library.failures.add('deletePhoto b.jpg');
        await pumpGrid(tester);
        await select(tester, [0, 1]);

        state().performAction(CloudPhotoGridAction.delete);
        await settle(tester);
        expect(find.textContaining('Delete 2 photos'), findsOneWidget);
        await tester.tap(find.text('Delete'));
        await settle(tester);

        expect(inSnackBar('Deleted 1, failed 1'), findsOneWidget);
        expect(
          state().photos.map((p) => p.objectId),
          equals(['b.jpg', 'c.jpg']),
        );
      });

      testCachedImageWidgets('reports a full delete', (tester) async {
        await pumpGrid(tester);
        await select(tester, [2]);

        state().performAction(CloudPhotoGridAction.delete);
        await settle(tester);
        await tester.tap(find.text('Delete'));
        await settle(tester);

        expect(inSnackBar('Deleted 1 photo'), findsOneWidget);
        expect(selection.last, equals(0));
      });
    });

    group('download', () {
      testCachedImageWidgets('saves each selected photo', (tester) async {
        when(
          () => downloadService.downloadPhoto(
            any(),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((invocation) async {
          final objectId = invocation.positionalArguments.first as String;
          if (objectId == 'b.jpg') throw DownloadException('lost');
          final onProgress =
              invocation.namedArguments[#onProgress]
                  as void Function(int, int)?;
          onProgress?.call(1, 3);
          return DownloadResult(
            photo: _photo(objectId),
            data: Uint8List.fromList([1, 2, 3]),
          );
        });
        await pumpGrid(tester);
        await select(tester, [0, 1]);

        state().performAction(CloudPhotoGridAction.download);
        await settle(tester);

        expect(plugin.savedImages, equals(['a.jpg']));
        expect(inSnackBar('Saved to device: a.jpg'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await settle(tester);
        expect(
          find.text('Download failed: DownloadException: lost'),
          findsOneWidget,
        );
      });
    });

    group('copy and move', () {
      Future<void> pickDirectory(
        WidgetTester tester,
        CloudPhotoGridAction action,
        String directory,
        String button,
      ) async {
        state().performAction(action);
        await settle(tester);
        await tester.enterText(find.byType(TextField), directory);
        await tester.tap(find.text(button));
        await settle(tester);
      }

      testCachedImageWidgets('copies and clears the selection', (tester) async {
        await pumpGrid(tester);
        await select(tester, [0]);

        await pickDirectory(tester, CloudPhotoGridAction.copy, 'dest', 'Copy');

        expect(library.calls, contains('copyPhoto a.jpg'));
        expect(inSnackBar('Copied 1 photo'), findsOneWidget);
        expect(state().selectedCount, equals(0));
        expect(state().photos, hasLength(3));
      });

      testCachedImageWidgets('moves and removes the photos', (tester) async {
        library.failures.add('copyPhoto c.jpg');
        await pumpGrid(tester);
        await select(tester, [0, 2]);

        await pickDirectory(tester, CloudPhotoGridAction.move, 'dest/', 'Move');

        expect(library.calls, contains('deletePhoto a.jpg'));
        expect(inSnackBar('Moved 1, failed 1'), findsOneWidget);
        expect(
          state().photos.map((p) => p.objectId),
          equals(['b.jpg', 'c.jpg']),
        );
      });

      testCachedImageWidgets('picker suggests, validates and cancels', (
        tester,
      ) async {
        await pumpGrid(tester);
        await select(tester, [0]);

        state().performAction(CloudPhotoGridAction.copy);
        await settle(tester);
        expect(find.text('Copy to Directory'), findsOneWidget);

        await tester.tap(find.text('Copy'));
        await tester.pump();
        expect(find.text('Directory cannot be empty'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'de');
        await tester.pump();
        expect(find.text('Directory cannot be empty'), findsNothing);
        await tester.tap(find.text('dest/').last);
        await tester.pump();
        await tester.tap(find.byTooltip('Refresh directories'));
        await settle(tester);

        await tester.tap(find.text('Cancel'));
        await settle(tester);
        expect(library.calls.where((c) => c.startsWith('copy')), isEmpty);
      });

      testCachedImageWidgets('picker submits with the keyboard', (
        tester,
      ) async {
        await pumpGrid(tester);
        await select(tester, [1]);

        state().performAction(CloudPhotoGridAction.copy);
        await settle(tester);
        await tester.enterText(find.byType(TextField), 'kb');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);

        expect(library.calls, contains('copyPhoto b.jpg'));
      });

      testCachedImageWidgets('picker works without suggestions', (
        tester,
      ) async {
        await pumpGrid(tester);
        await select(tester, [1]);
        library.listError = StateError('offline');

        state().performAction(CloudPhotoGridAction.move);
        await settle(tester);
        await tester.enterText(find.byType(TextField), 'd');
        await tester.pump();

        expect(find.byType(ListTile), findsNothing);
        expect(find.text('Move to Directory'), findsOneWidget);
      });
    });
  });

  group('CloudPhotoGrid viewer', () {
    Future<void> openViewer(WidgetTester tester, int index) async {
      await tester.tap(thumbnail(index));
      await settle(tester);
    }

    Future<void> chooseMenu(WidgetTester tester, String item) async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await settle(tester);
      await tester.tap(find.text(item));
      await settle(tester);
    }

    testCachedImageWidgets('does not open photos without a URL', (
      tester,
    ) async {
      library.photos[''] = [_photo('a.jpg')];
      library.failures.add('generateSignedUrl a.jpg');
      await pumpGrid(tester);

      await openViewer(tester, 0);

      expect(find.byType(CloudPhotoViewer), findsNothing);
    });

    testCachedImageWidgets('shows DNG files with their preview', (
      tester,
    ) async {
      library.photos[''] = [
        _photo('raw.dng', contentType: 'image/x-adobe-dng'),
      ];
      await pumpGrid(tester);

      await openViewer(tester, 0);

      final viewer = tester.widget<CloudPhotoViewer>(
        find.byType(CloudPhotoViewer),
      );
      expect(
        viewer.signedUrls['raw.dng'],
        equals('https://cdn.test/raw.dng.jpg'),
      );
    });

    testCachedImageWidgets('updates a photo renamed in the viewer', (
      tester,
    ) async {
      library.photos[''] = [_photo('a.jpg'), _photo('b.jpg')];
      await pumpGrid(tester);

      await openViewer(tester, 0);
      await chooseMenu(tester, 'Rename');
      await tester.enterText(find.byType(TextField), 'renamed');
      await tester.tap(find.text('Rename').last);
      await settle(tester);

      expect(find.byType(CloudPhotoViewer), findsNothing);
      expect(state().photos.first.objectId, equals('renamed.jpg'));
      expect(state().photos.first.filename, equals('renamed.jpg'));
      expect(state().signedUrls['renamed.jpg'], isNotNull);
    });

    testCachedImageWidgets('removes a photo moved in the viewer', (
      tester,
    ) async {
      library.photos[''] = [_photo('a.jpg'), _photo('b.jpg')];
      await pumpGrid(tester);

      await openViewer(tester, 1);
      await chooseMenu(tester, 'Move to...');
      await tester.enterText(find.byType(TextField), 'dest');
      await tester.tap(find.text('Move'));
      await settle(tester);

      expect(find.byType(CloudPhotoViewer), findsNothing);
      expect(state().photos.map((p) => p.objectId), equals(['a.jpg']));
    });

    testCachedImageWidgets('removes photos deleted in the viewer', (
      tester,
    ) async {
      library.photos[''] = [_photo('a.jpg'), _photo('b.jpg')];
      await pumpGrid(tester);

      await openViewer(tester, 0);
      await chooseMenu(tester, 'Delete');
      await tester.tap(find.text('Delete').last);
      await settle(tester);

      expect(find.byType(CloudPhotoViewer), findsOneWidget);
      expect(state().photos.map((p) => p.objectId), equals(['b.jpg']));

      await tester.pageBack();
      await settle(tester);
      expect(find.byType(CloudPhotoViewer), findsNothing);
    });
  });
}

/// Selects the thumbnails at [indexes] (the first one by long press).
Future<void> select(WidgetTester tester, List<int> indexes) async {
  final thumbnails = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_CloudPhotoThumbnail',
  );
  await tester.longPress(thumbnails.at(indexes.first));
  for (final index in indexes.skip(1)) {
    await tester.tap(thumbnails.at(index));
  }
  await tester.pump();
}
