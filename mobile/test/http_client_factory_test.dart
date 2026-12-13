import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:photos/services/http_client_factory.dart';
import 'package:photos/services/photo_cache_manager.dart';

void main() {
  group('createHttpClient', () {
    for (final os in ['linux', 'windows', 'fuchsia']) {
      test('returns an IOClient on $os', () {
        final client = createHttpClient(operatingSystem: os);
        addTearDown(client.close);

        expect(client, isA<IOClient>());
      });
    }

    // The Android client needs Cronet through JNI, which the test host lacks.
    for (final os in ['macos', 'ios']) {
      test('returns a native client on $os', () {
        final client = createHttpClient(operatingSystem: os);
        addTearDown(client.close);

        expect(client, isNot(isA<IOClient>()));
      });
    }

    test('uses the host platform by default', () {
      final client = createHttpClient();
      addTearDown(client.close);

      expect(client, isNotNull);
    });
  });

  group('PhotoCacheManager.useInMemoryStorage', () {
    tearDown(() {
      PhotoCacheManager.resetInstance();
      PhotoCacheManager.resetHttpClientFactory();
    });

    test('creates one cache manager with a client from the factory', () {
      var created = 0;
      PhotoCacheManager.httpClientFactory = () {
        created++;
        return createHttpClient(operatingSystem: 'linux');
      };

      PhotoCacheManager.useInMemoryStorage();
      final first = PhotoCacheManager.instance;
      final second = PhotoCacheManager.instance;

      expect(identical(first, second), isTrue);
      expect(created, equals(1));
    });

    test('replaces the current cache manager', () {
      PhotoCacheManager.httpClientFactory = () =>
          createHttpClient(operatingSystem: 'linux');

      PhotoCacheManager.useInMemoryStorage();
      final first = PhotoCacheManager.instance;
      PhotoCacheManager.useInMemoryStorage();
      final second = PhotoCacheManager.instance;

      expect(identical(first, second), isFalse);
    });
  });
}
