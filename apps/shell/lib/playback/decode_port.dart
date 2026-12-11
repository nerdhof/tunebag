import 'dart:async';

/// Injectable audio decode (production: ``just_audio``; tests: fake).

abstract class DecodePort {
  Future<void> load({required String path, required double startSeconds});

  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  Future<void> stop();

  Stream<Duration> get positionStream;

  Stream<bool> get playingStream;

  /// Fires when the loaded file reaches natural end (not user stop/pause).
  ///
  /// just_audio often never emits a position tick at ``duration``; Shell must
  /// listen here to advance Album tracks and finish Releases.
  Stream<void> get completedStream;

  Future<Duration?> get duration;

  Future<bool> get isPlaying;
}

class FakeDecodePort implements DecodePort {
  FakeDecodePort();

  String? loadedPath;
  double loadedStart = 0;
  Duration position = Duration.zero;
  Duration? _duration;
  bool playing = false;
  final _positionController = StreamController<Duration>.broadcast();
  final _playingController = StreamController<bool>.broadcast();
  final _completedController = StreamController<void>.broadcast();

  int loadCalls = 0;
  int seekCalls = 0;
  int pauseCalls = 0;
  int playCalls = 0;
  int reportablePositionTicks = 0;
  Object? throwOnLoad;
  /// When set, [load] awaits this before returning (race harness).
  Future<void>? loadGate;
  /// When set, [seek] awaits this before applying the new position.
  Future<void>? seekGate;
  /// When set, [play] awaits this after flipping [playing] (Darwin hang harness).
  Future<void>? playGate;
  /// Emit [completedStream] while [loadGate] is held (still inside load).
  bool emitCompletedWhileLoadGated = false;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<void> get completedStream => _completedController.stream;

  @override
  Future<Duration?> get duration async => _duration;

  @override
  Future<bool> get isPlaying async => playing;

  void emitPosition(Duration value) {
    position = value;
    _positionController.add(value);
    reportablePositionTicks++;
  }

  void emitPlaying(bool value) {
    playing = value;
    _playingController.add(value);
  }

  void emitCompleted() {
    playing = false;
    _playingController.add(false);
    _completedController.add(null);
  }

  void setDuration(Duration? value) {
    _duration = value;
  }

  @override
  Future<void> load({required String path, required double startSeconds}) async {
    loadCalls++;
    final fail = throwOnLoad;
    if (fail != null) {
      throw fail;
    }
    loadedPath = path;
    loadedStart = startSeconds;
    position = Duration(milliseconds: (startSeconds * 1000).round());
    _duration ??= const Duration(seconds: 120);
    final gate = loadGate;
    if (gate != null) {
      if (emitCompletedWhileLoadGated) {
        // Fire before awaiting so the controller still has _loading=true and
        // the previous completed subscription is still attached.
        emitCompleted();
      }
      await gate;
    }
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playing = false;
    _playingController.add(false);
  }

  @override
  Future<void> play() async {
    playCalls++;
    playing = true;
    _playingController.add(true);
    final gate = playGate;
    if (gate != null) {
      await gate;
    }
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls++;
    final gate = seekGate;
    if (gate != null) {
      await gate;
    }
    this.position = position;
    _positionController.add(position);
  }

  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
    _playingController.add(false);
  }

  Future<void> dispose() async {
    await _positionController.close();
    await _playingController.close();
    await _completedController.close();
  }
}