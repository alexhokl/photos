import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/widgets/cloud_photo_info_view.dart';
import 'package:photos/widgets/markdown_viewer_page.dart';
import 'package:photos/widgets/photo_info_view.dart';

import 'helpers/fakes.dart';

void main() {
  late PlatformChannelLog channels;

  setUp(() {
    setUpInMemoryPrefs();
    channels = mockPlatformChannels();
    addTearDown(clearPlatformChannels);
  });

  group('CloudPhotoInfoView fetch', () {
    late InMemoryLibraryService library;
    late FakeServiceFactory services;

    setUp(() {
      library = InMemoryLibraryService();
      services = FakeServiceFactory(libraryService: library);
    });

    Future<void> pumpInfo(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CloudPhotoInfoView(
            photo: Photo(objectId: 'a.jpg'),
            services: services,
          ),
        ),
      );
    }

    testWidgets('shows the fetched details', (tester) async {
      library.details = Photo(
        objectId: 'a.jpg',
        hasLocation: true,
        hasDimensions: true,
        width: 6000,
        height: 4000,
        hasDateTaken_12: true,
        dateTaken: '2026-02-15 10:00:00',
        latitude: 22.3,
        longitude: 114.2,
        cameraModel: 'X100V',
      );

      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await pumpInfo(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump();

      expect(library.calls, equals(['getPhoto a.jpg']));
      expect(find.text('X100V'), findsOneWidget);
      expect(find.text('6000 x 4000 pixels'), findsOneWidget);
      expect(find.text('2026-02-15 10:00:00'), findsOneWidget);
      expect(find.text('22.300000, 114.200000'), findsOneWidget);

      await tester.tap(find.text('Google Maps'));
      await tester.pump();
      expect(
        channels.urlLauncher.single.arguments['url'],
        equals('https://www.google.com/maps?q=22.300000,114.200000'),
      );
    });

    testWidgets('shows library errors and retries', (tester) async {
      library.failures.add('getPhoto a.jpg');

      await pumpInfo(tester);
      await tester.pump();
      expect(
        find.text('Failed to load photo details: getPhoto failed'),
        findsOneWidget,
      );

      library.failures.clear();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();

      expect(find.text('a.jpg'), findsOneWidget);
    });

    testWidgets('shows other errors', (tester) async {
      final failing = MockLibraryService();
      when(() => failing.dispose()).thenAnswer((_) async {});
      when(() => failing.getPhoto(any())).thenThrow(StateError('odd'));
      services = FakeServiceFactory(libraryService: failing);

      await pumpInfo(tester);
      await tester.pump();

      expect(
        find.text('Failed to load photo details: Bad state: odd'),
        findsOneWidget,
      );
    });
  });

  group('PhotoInfoView', () {
    late FakePhotoManagerPlugin plugin;

    setUp(() {
      plugin = FakePhotoManagerPlugin();
      PhotoManager.withPlugin(plugin);
      addTearDown(() => PhotoManager.withPlugin(PhotoManagerPlugin()));
    });

    testWidgets('reads EXIF data from the photo', (tester) async {
      final image = img.Image(width: 4, height: 4);
      image.exif.imageIfd['Make'] = img.IfdValueAscii('Fujifilm');
      image.exif.exifIfd['FNumber'] = img.IfdValueRational(2, 1);
      final bytes = Uint8List.fromList(img.encodeJpg(image));
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoInfoView(
            asset: TestAssetEntity(
              'a',
              title: 'a.jpg',
              bytes: bytes,
              latLng: const LatLng(latitude: 1.5, longitude: 2.5),
            ),
          ),
        ),
      );
      expect(find.text('Loading...'), findsWidgets);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(find.text('Fujifilm'), findsOneWidget);
      expect(find.text('f/2.0'), findsOneWidget);

      await tester.tap(find.text('Google Maps'));
      await tester.pump();
      expect(
        channels.urlLauncher.single.arguments['url'],
        equals('https://www.google.com/maps?q=1.500000,2.500000'),
      );
    });

    testWidgets('shows no camera details without photo data', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: PhotoInfoView(asset: TestAssetEntity('a'))),
      );
      await tester.pump();

      expect(find.text('Loading...'), findsNothing);
      expect(find.text('CAMERA'), findsNothing);
      expect(find.text('Unknown'), findsWidgets);
    });

    testWidgets('shows no camera details when reading fails', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: PhotoInfoView(asset: _FailingAsset())),
      );
      await tester.pump();

      expect(find.text('Loading...'), findsNothing);
      expect(find.text('CAMERA'), findsNothing);
    });
  });

  group('MarkdownViewerPage links', () {
    testWidgets('opens links externally', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MarkdownViewerPage(markdown: '[x](https://a.test)'),
        ),
      );
      final markdown = tester.widget<Markdown>(find.byType(Markdown));

      markdown.onTapLink!('x', 'https://a.test', '');
      markdown.onTapLink!('y', null, '');
      await tester.pump();

      expect(
        channels.urlLauncher.map((c) => c.method),
        equals(['canLaunch', 'launch']),
      );
    });
  });
}

/// An asset whose bytes cannot be read.
class _FailingAsset extends TestAssetEntity {
  _FailingAsset() : super('f');

  @override
  Future<Uint8List?> get originBytes => Future.error(StateError('gone'));
}
