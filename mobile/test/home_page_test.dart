import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/main.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/services/upload_service.dart';
import 'package:photos/widgets/markdown_viewer_page.dart';
import 'package:photos/widgets/photo_viewer.dart';
import 'package:photos/widgets/settings_page.dart';

import 'helpers/fakes.dart';

void main() {
  late FakePhotoManagerPlugin plugin;
  late InMemoryLibraryService library;
  late MockUploadService uploadService;
  late FakeServiceFactory services;

  setUpAll(() => registerFallbackValue(<AssetEntity>[]));

  setUp(() {
    setUpInMemoryPrefs();
    useInMemoryImageCache();
    plugin = FakePhotoManagerPlugin();
    plugin.assets = [
      TestAssetEntity('a', title: 'a.jpg', bytes: kTransparentPng),
      TestAssetEntity('b', title: 'b.jpg', bytes: kTransparentPng),
    ];
    PhotoManager.withPlugin(plugin);
    addTearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));
    library = InMemoryLibraryService();
    library.photos[''] = [Photo(objectId: 'c.jpg', contentType: 'image/jpeg')];
    uploadService = MockUploadService();
    when(() => uploadService.dispose()).thenAnswer((_) async {});
    services = FakeServiceFactory(
      libraryService: library,
      uploadService: uploadService,
    );
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(MyApp(services: services));
    await settle(tester);
  }

  Finder appBarAction(Finder finder) =>
      find.descendant(of: find.byType(AppBar), matching: finder);

  PopupMenuButton<Object?> menuButton(WidgetTester tester) =>
      tester.widget<PopupMenuButton<Object?>>(
        appBarAction(find.byWidgetPredicate((w) => w is PopupMenuButton)),
      );

  Future<void> chooseMenu(WidgetTester tester, String item) async {
    await tester.tap(appBarAction(find.byIcon(Icons.more_vert)));
    await settle(tester);
    await tester.tap(find.text(item).last);
    await settle(tester);
  }

  group('HomePage device tab', () {
    testCachedImageWidgets('shows a spinner before the first page', (
      tester,
    ) async {
      await tester.pumpWidget(MyApp(services: services));

      expect(
        appBarAction(find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(
              appBarAction(find.widgetWithIcon(IconButton, Icons.refresh)),
            )
            .onPressed,
        isNull,
      );
      await settle(tester);
    });

    testCachedImageWidgets('shows progress while loading more pages', (
      tester,
    ) async {
      plugin.assets = [
        for (var i = 0; i < 70; i++) TestAssetEntity('p$i', title: 'p$i.jpg'),
      ];
      plugin.holdRanges = Completer<void>();

      await pumpApp(tester);
      expect(appBarAction(find.text('50/70')), findsOneWidget);

      plugin.holdRanges!.complete();
      await settle(tester);
      expect(appBarAction(find.text('50/70')), findsNothing);
      expect(
        appBarAction(find.byType(CircularProgressIndicator)),
        findsNothing,
      );
    });

    testCachedImageWidgets('offers a retry after a failed page', (
      tester,
    ) async {
      plugin.assets = [
        for (var i = 0; i < 70; i++) TestAssetEntity('p$i', title: 'p$i.jpg'),
      ];
      plugin.failRangeAfter = 1;

      await pumpApp(tester);
      final retry = appBarAction(
        find.byWidgetPredicate(
          (w) => w is Icon && w.icon == Icons.refresh && w.color == Colors.red,
        ),
      );
      expect(retry, findsOneWidget);

      plugin.failRangeAfter = null;
      await tester.tap(retry);
      await settle(tester);

      expect(retry, findsNothing);
    });

    testCachedImageWidgets('reloads photos from the device', (tester) async {
      await pumpApp(tester);
      plugin.assets = [...plugin.assets, TestAssetEntity('n', title: 'n.jpg')];

      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);

      expect(find.byKey(const ValueKey('n')), findsOneWidget);
    });

    testCachedImageWidgets('enables actions for selected photos', (
      tester,
    ) async {
      when(
        () => uploadService.uploadPhotos(
          any(),
          onProgress: any(named: 'onProgress'),
          directoryPrefix: any(named: 'directoryPrefix'),
        ),
      ).thenAnswer((_) async => <UploadResult>[]);
      await pumpApp(tester);
      expect(menuButton(tester).enabled, isFalse);

      await tester.longPress(find.byKey(const ValueKey('a')));
      await tester.pump();
      expect(menuButton(tester).enabled, isTrue);

      await chooseMenu(tester, 'Upload');
      expect(
        find.text('Upload cancelled - uploaded photos deleted'),
        findsOneWidget,
      );

      await tester.longPress(find.byKey(const ValueKey('a')));
      await tester.pump();
      await chooseMenu(tester, 'Upload to...');
      expect(find.text('Upload to Directory'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      await chooseMenu(tester, 'Delete');
      expect(plugin.deleteRequests.single, equals(['a']));
    });

    testCachedImageWidgets('opens the viewer and removes deleted photos', (
      tester,
    ) async {
      await pumpApp(tester);

      await tester.tap(find.byKey(const ValueKey('b')));
      await settle(tester);
      expect(find.byType(PhotoViewer), findsOneWidget);

      await chooseMenu(tester, 'Delete');
      expect(find.byType(PhotoViewer), findsOneWidget);
      expect(find.text('a.jpg'), findsOneWidget);

      await chooseMenu(tester, 'Rename');
      await tester.enterText(find.byType(TextField), 'renamed');
      await tester.tap(find.text('Rename').last);
      await settle(tester);

      expect(find.byType(PhotoViewer), findsNothing);
      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(find.byKey(const ValueKey('b')), findsNothing);
    });

    testCachedImageWidgets('shows rotated photos in the grid', (tester) async {
      plugin.savedAsset = TestAssetEntity(
        'r',
        title: 'a.jpg',
        bytes: kTransparentPng,
      );
      await pumpApp(tester);

      await tester.tap(find.byKey(const ValueKey('a')));
      await settle(tester);
      await chooseMenu(tester, 'Rotate anti-clockwise');
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await settle(tester);
      }
      await tester.pageBack();
      await settle(tester);

      expect(find.byKey(const ValueKey('r')), findsOneWidget);
      expect(find.byKey(const ValueKey('a')), findsNothing);
    });
  });

  group('HomePage cloud tab', () {
    Future<void> openCloud(WidgetTester tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Cloud'));
      await settle(tester);
    }

    testCachedImageWidgets('loads the cloud grid when opened', (tester) async {
      await openCloud(tester);

      expect(library.calls, contains('listPhotos'));
      expect(find.text('1 items'), findsOneWidget);
      expect(find.byIcon(Icons.cloud), findsWidgets);
    });

    testCachedImageWidgets('opens the notes of the directory', (tester) async {
      library.markdown = '# Trip notes';
      await openCloud(tester);

      await tester.tap(appBarAction(find.byIcon(Icons.note)));
      await settle(tester);

      expect(find.byType(MarkdownViewerPage), findsOneWidget);
      expect(find.text('Trip notes'), findsOneWidget);
    });

    testCachedImageWidgets('explains a directory without notes', (
      tester,
    ) async {
      library.markdownError = LibraryException(
        'not found',
        grpcError: GrpcError.notFound('no index.md'),
      );
      await openCloud(tester);

      await tester.tap(appBarAction(find.byIcon(Icons.note)));
      await settle(tester);

      expect(find.text('No notes found in this directory'), findsOneWidget);
    });

    testCachedImageWidgets('reports notes that fail to load', (tester) async {
      library.markdownError = LibraryException('broken');
      await openCloud(tester);

      await tester.tap(appBarAction(find.byIcon(Icons.note)));
      await settle(tester);

      expect(find.text('Error loading notes: broken'), findsOneWidget);
    });

    testCachedImageWidgets('enables actions for selected photos', (
      tester,
    ) async {
      await openCloud(tester);
      expect(menuButton(tester).enabled, isFalse);

      await tester.longPress(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_CloudPhotoThumbnail',
        ),
      );
      await tester.pump();
      expect(menuButton(tester).enabled, isTrue);

      await chooseMenu(tester, 'Delete');
      expect(find.text('Delete Photos'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
    });
  });

  testCachedImageWidgets('HomePage settings tab has no actions', (
    tester,
  ) async {
    // The settings page does not scroll, so give it room.
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpApp(tester);

    await tester.tap(find.text('Settings'));
    await settle(tester);

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(appBarAction(find.byType(IconButton)), findsNothing);
    expect(find.text('Backend Configuration'), findsOneWidget);
  });
}
