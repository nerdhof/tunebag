import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/shared/release_label.dart';

void main() {
  test('formatReleaseLabel matches artist · year · title', () {
    expect(
      formatReleaseLabel(
        artist: 'Autechre',
        title: 'Fold4, Wrap5',
        releaseYear: 2003,
      ),
      'Autechre · 2003 · Fold4, Wrap5',
    );
  });

  test('formatReleaseLabel omits year when unknown', () {
    expect(
      formatReleaseLabel(artist: 'Aphex Twin', title: 'Windowlicker'),
      'Aphex Twin · Windowlicker',
    );
  });

  test('formatReleaseLabelFromMap reads playlog / sequence fields', () {
    expect(
      formatReleaseLabelFromMap({
        'artist': 'Boards of Canada',
        'title': 'Roygbiv',
        'release_year': 1998,
      }),
      'Boards of Canada · 1998 · Roygbiv',
    );
  });

  test('missing artist falls back to Unknown', () {
    expect(
      formatReleaseLabel(title: 'Untitled', releaseYear: '2010'),
      'Unknown · 2010 · Untitled',
    );
  });

  test('formatCatalogTitle is year · title under an artist group', () {
    expect(
      formatCatalogTitle('Fold4, Wrap5', 2003),
      '2003 · Fold4, Wrap5',
    );
    expect(formatCatalogTitle('Windowlicker', null), 'Windowlicker');
  });

  group('displayTitleCleanup', () {
    test('strips matching artist prefix and separators', () {
      expect(
        displayTitleCleanup(
          'System Of A Down - Hypnotize',
          artist: 'System Of A Down',
        ),
        'Hypnotize',
      );
      expect(
        displayTitleCleanup('TOOL – Vicarious', artist: 'TOOL'),
        'Vicarious',
      );
      expect(
        displayTitleCleanup('Serj Tankian — Left Of Center', artist: 'Serj Tankian'),
        'Left Of Center',
      );
      expect(
        displayTitleCleanup('Aphex Twin: Windowlicker', artist: 'Aphex Twin'),
        'Windowlicker',
      );
    });

    test('artist strip is case-insensitive', () {
      expect(
        displayTitleCleanup('autechre - Fold4, Wrap5', artist: 'Autechre'),
        'Fold4, Wrap5',
      );
    });

    test('keeps title when artist does not match', () {
      expect(
        displayTitleCleanup('Other Band - Song', artist: 'Autechre'),
        'Other Band - Song',
      );
    });

    test('artist-only leftover becomes artist name after edge strip', () {
      // Artist prefix would empty; edge-strip of leftover separators leaves
      // the artist name (same as Python display_title).
      expect(
        displayTitleCleanup('Autechre -', artist: 'Autechre'),
        'Autechre',
      );
    });

    test('strips release-type prefixes', () {
      expect(
        displayTitleCleanup('Album - Hypnotize'),
        'Hypnotize',
      );
      expect(
        displayTitleCleanup('EP – Windowlicker'),
        'Windowlicker',
      );
      expect(
        displayTitleCleanup('Single — Come To Daddy'),
        'Come To Daddy',
      );
      expect(
        displayTitleCleanup('LP: Amber', artist: 'Autechre'),
        'Amber',
      );
      expect(
        displayTitleCleanup('Mixtape - Deep Forest'),
        'Deep Forest',
      );
      expect(
        displayTitleCleanup('Compilation - Various Cuts'),
        'Various Cuts',
      );
    });

    test('strips release-type after artist or year', () {
      expect(
        displayTitleCleanup(
          'System Of A Down - Album - Hypnotize',
          artist: 'System Of A Down',
        ),
        'Hypnotize',
      );
      expect(
        displayTitleCleanup('2005 - Album - Hypnotize', releaseYear: 2005),
        'Hypnotize',
      );
    });

    test('keeps title that is only a release-type word', () {
      // Edge-strip leftover separators turns a bare "Album -" into "Album".
      expect(displayTitleCleanup('Album -'), 'Album');
      expect(displayTitleCleanup('Album'), 'Album');
    });

    test('strips upload packaging tags', () {
      expect(
        displayTitleCleanup(
          'System Of A Down - Hypnotize (Official HD Video)',
          artist: 'System Of A Down',
        ),
        'Hypnotize',
      );
      expect(
        displayTitleCleanup(
          'System Of A Down - Soldier Side (Official Audio)',
          artist: 'System Of A Down',
        ),
        'Soldier Side',
      );
      expect(
        displayTitleCleanup('TOOL - Vicarious (Official Video)', artist: 'TOOL'),
        'Vicarious',
      );
      expect(displayTitleCleanup('Song (OFFICIAL LYRIC VIDEO)'), 'Song');
      expect(displayTitleCleanup('Song (Offizielles Musikvideo)'), 'Song');
      expect(
        displayTitleCleanup('Song (Offizielles Video - Refurbished 2025)'),
        'Song',
      );
      expect(
        displayTitleCleanup(
          'Serj Tankian - Left Of Center - Official Music Video',
          artist: 'Serj Tankian',
        ),
        'Left Of Center',
      );
      expect(
        displayTitleCleanup(
          'Serj Tankian - Cornucopia Lyric Video',
          artist: 'Serj Tankian',
        ),
        'Cornucopia',
      );
      expect(
        displayTitleCleanup('Fear Inoculum (Audio)', artist: 'TOOL'),
        'Fear Inoculum',
      );
      expect(
        displayTitleCleanup('Init (Official Visualizer)', artist: 'Nine Inch Nails'),
        'Init',
      );
      expect(displayTitleCleanup('Song (Audio Only)'), 'Song');
      expect(displayTitleCleanup('Song [Official Music Video]'), 'Song');
      expect(
        displayTitleCleanup('"Dignity" (OFFICIAL VISUALIZER TRACK)'),
        '"Dignity"',
      );
      expect(displayTitleCleanup('Song (Official Visualizer Track)'), 'Song');
      expect(displayTitleCleanup('Song (Official Music Video HD)'), 'Song');
      expect(displayTitleCleanup('Song (Official Lyrics Video)'), 'Song');
      expect(displayTitleCleanup('Song (Offizielles Muiskvideo)'), 'Song');
      expect(displayTitleCleanup('Song (HD version)'), 'Song');
      expect(displayTitleCleanup('Song (Animated Music Video)'), 'Song');
    });

    test('keeps meaningful suffixes', () {
      expect(
        displayTitleCleanup('Song (Live aus Berlin)', artist: 'Someone'),
        'Song (Live aus Berlin)',
      );
      expect(
        displayTitleCleanup('Beuteltier (feat. Käptn Peng)', artist: 'Someone'),
        'Beuteltier (feat. Käptn Peng)',
      );
      expect(
        displayTitleCleanup('Ölsardinenindustrie (Remastered 2022)', artist: 'Someone'),
        'Ölsardinenindustrie (Remastered 2022)',
      );
      expect(
        displayTitleCleanup(
          'All Aboard (from "The Menu" Soundtrack)',
          artist: 'Someone',
        ),
        'All Aboard (from "The Menu" Soundtrack)',
      );
      expect(
        displayTitleCleanup(
          'I Am Not Alone (Original Motion Picture Soundtrack)',
          artist: 'Someone',
        ),
        'I Am Not Alone (Original Motion Picture Soundtrack)',
      );
      expect(
        displayTitleCleanup('Song (Instrumental)', artist: 'Someone'),
        'Song (Instrumental)',
      );
      expect(
        displayTitleCleanup('Song (2019 Remix)', artist: 'Someone'),
        'Song (2019 Remix)',
      );
      expect(
        displayTitleCleanup('Song (Bonus Track)', artist: 'Someone'),
        'Song (Bonus Track)',
      );
    });

    test('unknown artist still strips packaging', () {
      expect(
        displayTitleCleanup('Hypnotize (Official HD Video)', artist: 'Unknown'),
        'Hypnotize',
      );
    });

    test('empty after packaging strip returns original', () {
      expect(
        displayTitleCleanup('(Official Video)', artist: null),
        '(Official Video)',
      );
    });

    test('strips matching year prefix', () {
      expect(
        displayTitleCleanup('2003 - Fold4, Wrap5', releaseYear: 2003),
        'Fold4, Wrap5',
      );
    });

    test('strips matching (YYYY) suffix', () {
      expect(
        displayTitleCleanup('Hypnotize (2005)', releaseYear: 2005),
        'Hypnotize',
      );
    });

    test('year that does not match known release_year stays', () {
      expect(
        displayTitleCleanup('Song (1999 Remix)', releaseYear: 2022),
        'Song (1999 Remix)',
      );
      expect(
        displayTitleCleanup('1999 - Old Cut', releaseYear: 2022),
        '1999 - Old Cut',
      );
    });

    test('unknown release_year still strips 19xx/20xx forms', () {
      expect(
        displayTitleCleanup('2003 - Fold4, Wrap5'),
        'Fold4, Wrap5',
      );
      expect(
        displayTitleCleanup('Hypnotize (2005)'),
        'Hypnotize',
      );
    });

    test('strips artist then year without doubling in formatters', () {
      expect(
        formatReleaseLabel(
          artist: 'Autechre',
          title: 'Autechre - 2003 - Fold4, Wrap5',
          releaseYear: 2003,
        ),
        'Autechre · 2003 · Fold4, Wrap5',
      );
      expect(
        formatCatalogTitle(
          'Autechre - 2003 - Fold4, Wrap5',
          2003,
          artist: 'Autechre',
        ),
        '2003 · Fold4, Wrap5',
      );
      expect(
        formatCatalogTitle(
          'Hypnotize (2005)',
          2005,
          artist: 'System Of A Down',
        ),
        '2005 · Hypnotize',
      );
    });
  });

  test('displayTitleFromPlayerState strips album track artist prefix', () {
    expect(
      displayTitleFromPlayerState({
        'title': 'Hypnotize',
        'artist': 'System Of A Down',
        'release_year': 2005,
        'album_index': 0,
        'tracks': [
          {
            'title': 'System Of A Down - Attack',
            'duration_seconds': 60,
          },
        ],
      }),
      'Attack',
    );
  });

  test('displayTitleFromPlayerState cleans release title when no album index', () {
    expect(
      displayTitleFromPlayerState({
        'title': 'System Of A Down - Hypnotize (2005)',
        'artist': 'System Of A Down',
        'release_year': 2005,
      }),
      'Hypnotize',
    );
  });

  test('displayTitleFromPlayerState strips packaging suffixes', () {
    expect(
      displayTitleFromPlayerState({
        'title': 'Hypnotize',
        'artist': 'System Of A Down',
        'release_year': 2005,
        'album_index': 0,
        'tracks': [
          {
            'title': 'System Of A Down - Hypnotize (Official HD Video)',
            'duration_seconds': 900,
          },
        ],
      }),
      'Hypnotize',
    );
  });
}
