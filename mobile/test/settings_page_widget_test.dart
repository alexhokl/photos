import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_helper/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photos/services/download_service.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/services/service_factory.dart';
import 'package:photos/services/upload_service.dart';
import 'package:photos/widgets/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

void main() {
  late InMemoryLibraryService library;
  late FakeServiceFactory services;

  setUp(() {
    setUpInMemoryPrefs();
    library = InMemoryLibraryService();
    library.directories[''] = ['albums', 'albums/2026/'];
    services = FakeServiceFactory(libraryService: library);
  });

  Future<void> pumpSettings(WidgetTester tester, {bool isActive = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SettingsPage(isActive: isActive, services: services),
          ),
        ),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  testWidgets('shows defaults once active', (tester) async {
    await pumpSettings(tester, isActive: false);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(services.requested, isEmpty);

    await pumpSettings(tester);

    expect(find.text(SettingsPage.defaultBackendUrl), findsOneWidget);
    expect(find.text('8081'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    expect(find.text('300'), findsOneWidget);
    expect(services.requested, equals(['library photos.a-b.ts.net:443']));
    expect(library.calls, equals(['listDirectories  recursive']));
  });

  testWidgets('shows saved settings', (tester) async {
    setUpInMemoryPrefs({
      SettingsPage.backendUrlKey: 'http://localhost:9000',
      SettingsPage.proxyPortKey: 9001,
      SettingsPage.defaultDirectoryKey: 'albums/',
      SettingsPage.deleteAfterUploadKey: true,
      SettingsPage.uploadTimeoutKey: 60,
      SettingsPage.signedUrlExpirationKey: 900,
    });

    await pumpSettings(tester);

    expect(find.text('http://localhost:9000'), findsOneWidget);
    expect(find.text('9001'), findsOneWidget);
    expect(find.text('albums/'), findsOneWidget);
    expect(find.text('60'), findsOneWidget);
    expect(find.text('900'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    expect(services.requested, equals(['library localhost:9000']));
  });

  testWidgets('saves edited settings', (tester) async {
    await pumpSettings(tester);
    final prefs = SharedPreferencesAsync();

    await tester.enterText(field('Backend Service URL'), 'https://other.test');
    await tester.enterText(field('Proxy port (REST endpoints)'), '9443');
    await tester.enterText(field('Upload timeout (in seconds)'), '90');
    await tester.enterText(field('Signed URL expiration (in seconds)'), '3600');
    tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged!(true);
    await tester.enterText(field('Default Upload Directory'), 'inbox/');
    await tester.pump();
    await tester.pump();

    expect(
      await prefs.getString(SettingsPage.backendUrlKey),
      equals('https://other.test'),
    );
    expect(await prefs.getInt(SettingsPage.proxyPortKey), equals(9443));
    expect(await prefs.getInt(SettingsPage.uploadTimeoutKey), equals(90));
    expect(
      await prefs.getInt(SettingsPage.signedUrlExpirationKey),
      equals(3600),
    );
    expect(
      await prefs.getString(SettingsPage.defaultDirectoryKey),
      equals('inbox/'),
    );
    expect(await prefs.getBool(SettingsPage.deleteAfterUploadKey), isTrue);
    expect(services.requested.last, equals('library other.test:443'));
  });

  testWidgets('ignores invalid numbers', (tester) async {
    await pumpSettings(tester);
    final prefs = SharedPreferencesAsync();

    await tester.enterText(field('Proxy port (REST endpoints)'), '70000');
    await tester.enterText(field('Upload timeout (in seconds)'), '0');
    await tester.enterText(
      field('Signed URL expiration (in seconds)'),
      '999999',
    );
    await tester.pump();

    expect(await prefs.getInt(SettingsPage.proxyPortKey), isNull);
    expect(await prefs.getInt(SettingsPage.uploadTimeoutKey), isNull);
    expect(await prefs.getInt(SettingsPage.signedUrlExpirationKey), isNull);
  });

  testWidgets('suggests directories for the default directory', (tester) async {
    await pumpSettings(tester);

    await tester.enterText(field('Default Upload Directory'), '2026');
    await tester.pump();
    expect(find.text('albums/2026/'), findsOneWidget);
    expect(find.text('albums/'), findsNothing);

    await tester.tap(find.text('albums/2026/'));
    await tester.pump();
    await tester.pump();
    expect(
      await SharedPreferencesAsync().getString(
        SettingsPage.defaultDirectoryKey,
      ),
      equals('albums/2026/'),
    );

    await tester.enterText(field('Default Upload Directory'), '');
    await tester.pump();
    expect(find.text('albums/'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
  });

  testWidgets('reports directories that cannot be loaded', (tester) async {
    library.listError = StateError('offline');

    await pumpSettings(tester);

    expect(find.text('Failed to load directories'), findsOneWidget);

    library.listError = null;
    await tester.tap(find.byTooltip('Refresh directories'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Failed to load directories'), findsNothing);
  });

  testWidgets('shows a spinner while loading directories', (tester) async {
    final slow = MockLibraryService();
    services = FakeServiceFactory(libraryService: slow);
    when(() => slow.dispose()).thenAnswer((_) async {});
    when(
      () => slow.listDirectories(
        prefix: any(named: 'prefix'),
        recursive: any(named: 'recursive'),
      ),
    ).thenAnswer((_) => Completer<List<String>>().future);

    await pumpSettings(tester);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  group('ServiceFactory', () {
    const factory = ServiceFactory();

    test('creates services for the backend', () {
      final library = factory.createLibraryService(host: 'h', port: 1);
      final download = factory.createDownloadService(host: 'h', port: 2);
      final upload = factory.createUploadService(host: 'h', port: 3);
      final timed = factory.createUploadService(
        host: 'h',
        port: 4,
        baseUploadTimeout: const Duration(seconds: 9),
      );

      expect(library, isA<LibraryService>());
      expect((library.host, library.port), equals(('h', 1)));
      expect(download, isA<DownloadService>());
      expect(download.port, equals(2));
      expect(upload, isA<UploadService>());
      expect(upload.baseUploadTimeout, equals(const Duration(seconds: 30)));
      expect(timed.port, equals(4));
      expect(timed.baseUploadTimeout, equals(const Duration(seconds: 9)));
    });
  });
}
