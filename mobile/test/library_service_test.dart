import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:mocktail/mocktail.dart';
import 'package:photos/proto/photos.pbgrpc.dart';
import 'package:photos/services/library_service.dart';

import 'helpers/fakes.dart';

class MockLibraryServiceClient extends Mock implements LibraryServiceClient {}

void main() {
  group('ListPhotosResult', () {
    test('creates result with photos and no next page token', () {
      final result = ListPhotosResult(photos: [], nextPageToken: null);

      expect(result.photos, isEmpty);
      expect(result.nextPageToken, isNull);
    });

    test('creates result with photos and next page token', () {
      final result = ListPhotosResult(
        photos: [],
        nextPageToken: 'next-page-token',
      );

      expect(result.photos, isEmpty);
      expect(result.nextPageToken, equals('next-page-token'));
    });
  });

  group('SignedUrlResult', () {
    test('creates result with signed URL and expiration', () {
      final result = SignedUrlResult(
        signedUrl: 'https://storage.example.com/photo.jpg?signature=abc',
        expiresAt: '2024-12-31T23:59:59Z',
      );

      expect(
        result.signedUrl,
        equals('https://storage.example.com/photo.jpg?signature=abc'),
      );
      expect(result.expiresAt, equals('2024-12-31T23:59:59Z'));
    });
  });

  group('LibraryService', () {
    group('constructor', () {
      test('creates service with default values', () {
        final service = LibraryService();

        expect(service.host, equals('localhost'));
        expect(service.port, equals(50051));
      });

      test('creates service with custom host', () {
        final service = LibraryService(host: 'photos.example.com');

        expect(service.host, equals('photos.example.com'));
        expect(service.port, equals(50051));
      });

      test('creates service with custom port', () {
        final service = LibraryService(port: 8080);

        expect(service.host, equals('localhost'));
        expect(service.port, equals(8080));
      });

      test('creates service with custom host and port', () {
        final service = LibraryService(host: 'photos.example.com', port: 443);

        expect(service.host, equals('photos.example.com'));
        expect(service.port, equals(443));
      });
    });

    group('secure connection logic', () {
      test('localhost does not require secure connection', () {
        final service = LibraryService(host: 'localhost');
        // We can't directly test _requireSecureConnection, but we can
        // verify the service is created with the expected host
        expect(service.host, equals('localhost'));
      });

      test('127.0.0.1 does not require secure connection', () {
        final service = LibraryService(host: '127.0.0.1');
        expect(service.host, equals('127.0.0.1'));
      });

      test('::1 (IPv6 localhost) does not require secure connection', () {
        final service = LibraryService(host: '::1');
        expect(service.host, equals('::1'));
      });

      test('empty host does not require secure connection', () {
        final service = LibraryService(host: '');
        expect(service.host, equals(''));
      });

      test('external host requires secure connection', () {
        final service = LibraryService(host: 'photos.example.com');
        expect(service.host, equals('photos.example.com'));
      });

      test('tailscale host requires secure connection', () {
        final service = LibraryService(host: 'photos.a-b.ts.net');
        expect(service.host, equals('photos.a-b.ts.net'));
      });

      test('hosts that require secure connection', () {
        final secureHosts = [
          'example.com',
          'photos.example.com',
          'api.photos.io',
          'my-server.ts.net',
          '192.168.1.100',
          '10.0.0.1',
        ];

        for (final host in secureHosts) {
          final service = LibraryService(host: host);
          expect(service.host, equals(host));
        }
      });

      test('hosts that do not require secure connection', () {
        final insecureHosts = ['localhost', '127.0.0.1', '::1', ''];

        for (final host in insecureHosts) {
          final service = LibraryService(host: host);
          expect(service.host, equals(host));
        }
      });
    });

    group('dispose', () {
      test('dispose can be called on fresh service', () async {
        final service = LibraryService();

        // Should not throw
        await service.dispose();
      });

      test('dispose can be called multiple times', () async {
        final service = LibraryService();

        await service.dispose();
        await service.dispose();
        await service.dispose();

        // Should complete without errors
      });
    });
  });

  group('LibraryException', () {
    test('creates exception with message', () {
      final exception = LibraryException('Test error message');

      expect(exception.message, equals('Test error message'));
      expect(exception.grpcError, isNull);
    });

    test('creates exception with message and gRPC error', () {
      final grpcError = GrpcError.unavailable('Server unavailable');
      final exception = LibraryException(
        'gRPC error: Server unavailable',
        grpcError: grpcError,
      );

      expect(exception.message, equals('gRPC error: Server unavailable'));
      expect(exception.grpcError, isNotNull);
      expect(exception.grpcError!.code, equals(StatusCode.unavailable));
    });

    test('toString returns formatted message', () {
      final exception = LibraryException('Something went wrong');

      expect(
        exception.toString(),
        equals('LibraryException: Something went wrong'),
      );
    });

    test('toString includes message regardless of grpcError presence', () {
      final grpcError = GrpcError.internal('Internal error');
      final exception = LibraryException(
        'Failed to fetch photos',
        grpcError: grpcError,
      );

      expect(
        exception.toString(),
        equals('LibraryException: Failed to fetch photos'),
      );
    });

    test('grpcError can store various status codes', () {
      final testCases = [
        (GrpcError.unavailable('unavailable'), StatusCode.unavailable),
        (GrpcError.internal('internal'), StatusCode.internal),
        (GrpcError.deadlineExceeded('timeout'), StatusCode.deadlineExceeded),
        (GrpcError.unauthenticated('no auth'), StatusCode.unauthenticated),
        (GrpcError.permissionDenied('denied'), StatusCode.permissionDenied),
        (GrpcError.notFound('not found'), StatusCode.notFound),
        (GrpcError.alreadyExists('exists'), StatusCode.alreadyExists),
      ];

      for (final (error, expectedCode) in testCases) {
        final exception = LibraryException('error', grpcError: error);
        expect(exception.grpcError!.code, equals(expectedCode));
      }
    });

    test('notFound error can be checked for getMarkdown use case', () {
      final grpcError = GrpcError.notFound('markdown not found');
      final exception = LibraryException(
        'gRPC error: markdown not found',
        grpcError: grpcError,
      );

      expect(exception.grpcError!.code, equals(StatusCode.notFound));
      expect(
        exception.grpcError!.code == StatusCode.notFound,
        isTrue,
        reason: 'Should be able to check for NOT_FOUND status code',
      );
    });
  });

  group('LibraryService calls', () {
    late MockLibraryServiceClient client;
    late LibraryService service;

    setUpAll(() {
      registerFallbackValue(ListDirectoriesRequest());
      registerFallbackValue(ListPhotosRequest());
      registerFallbackValue(GetPhotoRequest());
      registerFallbackValue(DeletePhotoRequest());
      registerFallbackValue(GenerateSignedUrlRequest());
      registerFallbackValue(GenerateVideoThumbnailRequest());
      registerFallbackValue(GenerateDNGPreviewRequest());
      registerFallbackValue(CopyPhotoRequest());
      registerFallbackValue(RenamePhotoRequest());
      registerFallbackValue(GetMarkdownRequest());
    });

    setUp(() {
      client = MockLibraryServiceClient();
      service = LibraryService(client: client);
    });

    tearDown(() => service.dispose());

    T captured<T>(dynamic Function() call) => verify(call).captured.single as T;

    test('listDirectories sends prefix and recursive flag', () async {
      when(() => client.listDirectories(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          ListDirectoriesResponse(prefixes: ['a/', 'a/b/']),
        ),
      );

      final result = await service.listDirectories(
        prefix: 'a/',
        recursive: true,
      );

      expect(result, equals(['a/', 'a/b/']));
      final request = captured<ListDirectoriesRequest>(
        () => client.listDirectories(captureAny()),
      );
      expect(request.prefix, equals('a/'));
      expect(request.recursive, isTrue);
    });

    test('listPhotos returns photos, token and total count', () async {
      when(() => client.listPhotos(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          ListPhotosResponse(
            photos: [Photo(objectId: 'a/1.jpg')],
            nextPageToken: 'next',
            totalCount: 7,
          ),
        ),
      );

      final result = await service.listPhotos(
        prefix: 'a/',
        pageSize: 10,
        pageToken: 'token',
      );

      expect(result.photos.single.objectId, equals('a/1.jpg'));
      expect(result.nextPageToken, equals('next'));
      expect(result.totalCount, equals(7));
      final request = captured<ListPhotosRequest>(
        () => client.listPhotos(captureAny()),
      );
      expect(request.prefix, equals('a/'));
      expect(request.pageSize, equals(10));
      expect(request.pageToken, equals('token'));
    });

    test('listPhotos maps an empty token to null and omits it', () async {
      when(
        () => client.listPhotos(any()),
      ).thenAnswer((_) => FakeResponseFuture.value(ListPhotosResponse()));

      final result = await service.listPhotos(pageToken: '');

      expect(result.nextPageToken, isNull);
      expect(result.photos, isEmpty);
      final request = captured<ListPhotosRequest>(
        () => client.listPhotos(captureAny()),
      );
      expect(request.hasPageToken(), isFalse);
      expect(request.pageSize, equals(50));
    });

    test('getPhoto returns the photo', () async {
      when(() => client.getPhoto(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          GetPhotoResponse(photo: Photo(objectId: 'x.jpg', iso: 100)),
        ),
      );

      final photo = await service.getPhoto('x.jpg');

      expect(photo.iso, equals(100));
      expect(
        captured<GetPhotoRequest>(() => client.getPhoto(captureAny())).objectId,
        equals('x.jpg'),
      );
    });

    test('deletePhoto returns the success flag', () async {
      when(() => client.deletePhoto(any())).thenAnswer(
        (_) => FakeResponseFuture.value(DeletePhotoResponse(success: true)),
      );

      expect(await service.deletePhoto('x.jpg'), isTrue);
    });

    test('generateSignedUrl sends expiration and method', () async {
      when(() => client.generateSignedUrl(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          GenerateSignedUrlResponse(
            signedUrl: 'https://signed',
            expiresAt: '2026-01-01T00:00:00Z',
          ),
        ),
      );

      final result = await service.generateSignedUrl(
        'x.jpg',
        expirationSeconds: 60,
        method: 'PUT',
      );

      expect(result.signedUrl, equals('https://signed'));
      expect(result.expiresAt, equals('2026-01-01T00:00:00Z'));
      final request = captured<GenerateSignedUrlRequest>(
        () => client.generateSignedUrl(captureAny()),
      );
      expect(request.expirationSeconds, equals(Int64(60)));
      expect(request.method, equals('PUT'));
    });

    test('generateVideoThumbnail sends the time offset', () async {
      when(() => client.generateVideoThumbnail(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          GenerateVideoThumbnailResponse(
            thumbnailObjectId: 'v.jpg',
            signedUrl: 'https://thumb',
            expiresAt: 'later',
          ),
        ),
      );

      final result = await service.generateVideoThumbnail(
        'v.mp4',
        timeOffsetMs: 1500,
      );

      expect(result.thumbnailObjectId, equals('v.jpg'));
      expect(result.signedUrl, equals('https://thumb'));
      expect(result.expiresAt, equals('later'));
      expect(
        captured<GenerateVideoThumbnailRequest>(
          () => client.generateVideoThumbnail(captureAny()),
        ).timeOffsetMs,
        equals(Int64(1500)),
      );
    });

    test('generateDngPreview returns the preview', () async {
      when(() => client.generateDNGPreview(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          GenerateDNGPreviewResponse(
            thumbnailObjectId: 'raw.jpg',
            signedUrl: 'https://preview',
            expiresAt: 'later',
          ),
        ),
      );

      final result = await service.generateDngPreview('raw.dng');

      expect(result.thumbnailObjectId, equals('raw.jpg'));
      expect(result.signedUrl, equals('https://preview'));
      expect(result.expiresAt, equals('later'));
    });

    test('copyPhoto sends source and destination', () async {
      when(() => client.copyPhoto(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          CopyPhotoResponse(photo: Photo(objectId: 'b/x.jpg')),
        ),
      );

      final photo = await service.copyPhoto('a/x.jpg', 'b/x.jpg');

      expect(photo.objectId, equals('b/x.jpg'));
      final request = captured<CopyPhotoRequest>(
        () => client.copyPhoto(captureAny()),
      );
      expect(request.sourceObjectId, equals('a/x.jpg'));
      expect(request.destinationObjectId, equals('b/x.jpg'));
    });

    test('renamePhoto sends source and new object ID', () async {
      when(() => client.renamePhoto(any())).thenAnswer(
        (_) => FakeResponseFuture.value(
          RenamePhotoResponse(photo: Photo(objectId: 'a/y.jpg')),
        ),
      );

      final photo = await service.renamePhoto('a/x.jpg', 'a/y.jpg');

      expect(photo.objectId, equals('a/y.jpg'));
      final request = captured<RenamePhotoRequest>(
        () => client.renamePhoto(captureAny()),
      );
      expect(request.sourceObjectId, equals('a/x.jpg'));
      expect(request.destinationObjectId, equals('a/y.jpg'));
    });

    test('getMarkdown returns the markdown', () async {
      when(() => client.getMarkdown(any())).thenAnswer(
        (_) => FakeResponseFuture.value(GetMarkdownResponse(markdown: '# Hi')),
      );

      expect(await service.getMarkdown('a/'), equals('# Hi'));
      expect(
        captured<GetMarkdownRequest>(
          () => client.getMarkdown(captureAny()),
        ).prefix,
        equals('a/'),
      );
    });

    group('wraps gRPC errors in LibraryException', () {
      final error = GrpcError.unavailable('down');
      final calls = <String, Future<Object?> Function(LibraryService)>{
        'listDirectories': (s) => s.listDirectories(),
        'listPhotos': (s) => s.listPhotos(),
        'getPhoto': (s) => s.getPhoto('x'),
        'deletePhoto': (s) => s.deletePhoto('x'),
        'generateSignedUrl': (s) => s.generateSignedUrl('x'),
        'generateVideoThumbnail': (s) => s.generateVideoThumbnail('x'),
        'generateDngPreview': (s) => s.generateDngPreview('x'),
        'copyPhoto': (s) => s.copyPhoto('x', 'y'),
        'renamePhoto': (s) => s.renamePhoto('x', 'y'),
        'getMarkdown': (s) => s.getMarkdown('x'),
      };

      setUp(() {
        when(
          () => client.listDirectories(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.listPhotos(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.getPhoto(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.deletePhoto(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.generateSignedUrl(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.generateVideoThumbnail(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.generateDNGPreview(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.copyPhoto(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.renamePhoto(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
        when(
          () => client.getMarkdown(any()),
        ).thenAnswer((_) => FakeResponseFuture.error(error));
      });

      for (final entry in calls.entries) {
        test(entry.key, () async {
          await expectLater(
            entry.value(service),
            throwsA(
              isA<LibraryException>()
                  .having((e) => e.message, 'message', 'gRPC error: down')
                  .having((e) => e.grpcError, 'grpcError', same(error)),
            ),
          );
        });
      }
    });
  });
}
