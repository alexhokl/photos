import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/widgets/cloud_video_player.dart';
import 'package:photos/widgets/device_video_player.dart';
import 'package:photos/widgets/video_progress_bar.dart';
import 'package:video_player/video_player.dart';

import 'helpers/fakes.dart';

/// The parts of the two players' controllers the tests drive.
abstract class _PlayerHarness {
  bool get isPlaying;
  bool get isInitialized;
  void play();
  void pause();
}

class _CloudHarness implements _PlayerHarness {
  _CloudHarness(this.controller);
  final CloudVideoPlayerController controller;
  @override
  bool get isPlaying => controller.isPlaying;
  @override
  bool get isInitialized => controller.isInitialized;
  @override
  void play() => controller.play();
  @override
  void pause() => controller.pause();
}

class _DeviceHarness implements _PlayerHarness {
  _DeviceHarness(this.controller);
  final DeviceVideoPlayerController controller;
  @override
  bool get isPlaying => controller.isPlaying;
  @override
  bool get isInitialized => controller.isInitialized;
  @override
  void play() => controller.play();
  @override
  void pause() => controller.pause();
}

void main() {
  late FakeVideoPlayerController video;

  setUp(() => video = FakeVideoPlayerController());

  /// Builds either player around [video], returning its external controller.
  final players =
      <
        String,
        (Widget, _PlayerHarness) Function({
          bool autoPlay,
          Object? initError,
          bool withFile,
        })
      >{
        'CloudVideoPlayer':
            ({bool autoPlay = false, Object? initError, bool withFile = true}) {
              final controller = CloudVideoPlayerController();
              final player = initError == null
                  ? video
                  : FakeVideoPlayerController(initError: initError);
              return (
                CloudVideoPlayer(
                  url: 'https://cdn.test/v.mp4',
                  autoPlay: autoPlay,
                  controller: controller,
                  createController: (_) => player,
                ),
                _CloudHarness(controller),
              );
            },
        'DeviceVideoPlayer':
            ({bool autoPlay = false, Object? initError, bool withFile = true}) {
              final controller = DeviceVideoPlayerController();
              final player = initError == null
                  ? video
                  : FakeVideoPlayerController(initError: initError);
              return (
                DeviceVideoPlayer(
                  asset: TestAssetEntity(
                    'v',
                    type: AssetType.video,
                    videoFile: withFile ? File('/tmp/v.mp4') : null,
                  ),
                  autoPlay: autoPlay,
                  controller: controller,
                  createController: (_) => player,
                ),
                _DeviceHarness(controller),
              );
            },
      };

  for (final entry in players.entries) {
    group(entry.key, () {
      Future<_PlayerHarness> pump(
        WidgetTester tester, {
        bool autoPlay = false,
        Object? initError,
        bool withFile = true,
      }) async {
        final (widget, harness) = entry.value(
          autoPlay: autoPlay,
          initError: initError,
          withFile: withFile,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(backgroundColor: Colors.black, body: widget),
          ),
        );
        await tester.pump();
        return harness;
      }

      testWidgets('shows a spinner until initialized', (tester) async {
        final gate = Completer<void>();
        video = FakeVideoPlayerController(initGate: gate);
        final harness = await pump(tester);

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(harness.isInitialized, isFalse);
        expect(harness.isPlaying, isFalse);
        gate.complete();
        await tester.pump();
        expect(harness.isInitialized, isTrue);
      });

      testWidgets('shows controls and toggles playback', (tester) async {
        final harness = await pump(tester);

        expect(find.byIcon(Icons.play_arrow), findsOneWidget);
        expect(find.text('00:00'), findsOneWidget);
        expect(find.text('01:05'), findsOneWidget);
        expect(find.byType(VideoProgressBar), findsOneWidget);

        await tester.tap(find.byIcon(Icons.play_arrow));
        await tester.pump();
        expect(harness.isPlaying, isTrue);
        expect(find.byIcon(Icons.pause), findsOneWidget);

        await tester.tap(find.byIcon(Icons.pause));
        await tester.pump();
        expect(harness.isPlaying, isFalse);
      });

      /// Taps the video itself, which has no hit-testable pixels here.
      void toggleControls(WidgetTester tester) {
        final detector = tester.widget<GestureDetector>(
          find
              .ancestor(
                of: find.byType(VideoPlayer),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        detector.onTap!();
      }

      testWidgets('hides the controls on tap while playing', (tester) async {
        final harness = await pump(tester, autoPlay: true);
        expect(harness.isPlaying, isTrue);

        toggleControls(tester);
        await tester.pump();
        expect(find.text('00:00'), findsNothing);

        toggleControls(tester);
        await tester.pump();
        expect(find.text('00:00'), findsOneWidget);
      });

      testWidgets('is controlled from outside', (tester) async {
        final harness = await pump(tester);

        harness.play();
        await tester.pump();
        expect(harness.isPlaying, isTrue);
        harness.play();
        expect(video.playCalls, equals(1));

        harness.pause();
        await tester.pump();
        expect(harness.isPlaying, isFalse);
        harness.pause();
        expect(video.pauseCalls, equals(1));
      });

      testWidgets('shows a spinner while buffering', (tester) async {
        await pump(tester);

        video.setBuffering(true);
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      });

      testWidgets('shows the initialization error', (tester) async {
        await pump(tester, initError: StateError('codec'));

        expect(find.text('Failed to load video'), findsOneWidget);
        expect(find.text('Bad state: codec'), findsOneWidget);
      });

      testWidgets('detaches the controller when disposed', (tester) async {
        final harness = await pump(tester);

        await tester.pumpWidget(const SizedBox());

        expect(harness.isInitialized, isFalse);
        harness.play();
        expect(video.playCalls, equals(0));
      });
    });
  }

  testWidgets('DeviceVideoPlayer reports a missing file', (tester) async {
    final (widget, _) = players['DeviceVideoPlayer']!(
      autoPlay: false,
      initError: null,
      withFile: false,
    );
    await tester.pumpWidget(MaterialApp(home: widget));
    await tester.pump();

    expect(find.text('Could not access video file'), findsOneWidget);
  });
}
