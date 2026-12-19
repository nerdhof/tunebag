import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/audio_service_media_session_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';

void main() {
  test('buildSessionMediaItem mirrors display fields and file artUri', () {
    const metadata = NowPlayingMetadata(
      id: 'mix-a#1',
      title: 'Track 1',
      artist: 'Artist',
      album: 'Release',
      duration: Duration(seconds: 90),
      trackNumber: 1,
      trackCount: 3,
    );
    final item = buildSessionMediaItem(metadata, '/tmp/art.png');
    expect(item.id, 'mix-a#1');
    expect(item.title, 'Track 1');
    expect(item.artist, 'Artist');
    expect(item.album, 'Release');
    expect(item.displayTitle, 'Track 1');
    expect(item.displaySubtitle, 'Artist');
    expect(item.displayDescription, 'Release');
    expect(item.artUri, Uri.file('/tmp/art.png'));
    expect(item.extras?['android.media.metadata.TRACK_NUMBER'], 1);
    expect(item.extras?['android.media.metadata.NUM_TRACKS'], 3);
  });

  test('TunebagAudioHandler accepts one-item queue and queueIndex', () {
    final handler = TunebagAudioHandler();
    final item = buildSessionMediaItem(
      const NowPlayingMetadata(id: 'mix-a', title: 'Title'),
      '/tmp/art.png',
    );
    handler.queue.add([item]);
    handler.playbackState.add(
      handler.playbackState.value.copyWith(queueIndex: 0),
    );
    handler.mediaItem.add(item);

    expect(handler.queue.value, [item]);
    expect(handler.playbackState.value.queueIndex, 0);
    expect(handler.mediaItem.value, item);
  });

  test('playbackState copyWith preserves updatePosition when omitted', () {
    final handler = TunebagAudioHandler();
    handler.playbackState.add(
      handler.playbackState.value.copyWith(
        updatePosition: const Duration(seconds: 25),
        playing: true,
        speed: 1.0,
      ),
    );
    final withPos = handler.playbackState.value;
    expect(withPos.updatePosition, const Duration(seconds: 25));

    handler.playbackState.add(
      withPos.copyWith(
        playing: false,
        speed: 0.0,
        updatePosition: withPos.updatePosition,
      ),
    );
    expect(
      handler.playbackState.value.updatePosition,
      const Duration(seconds: 25),
    );
  });
}
