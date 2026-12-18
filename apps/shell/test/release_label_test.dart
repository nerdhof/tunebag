import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/shared/release_label.dart';

void main() {
  test('formatReleaseLabel matches companion artist - year - title', () {
    expect(
      formatReleaseLabel(
        artist: 'Autechre',
        title: 'Fold4, Wrap5',
        releaseYear: 2003,
      ),
      'Autechre - 2003 - Fold4, Wrap5',
    );
  });

  test('formatReleaseLabel omits year when unknown', () {
    expect(
      formatReleaseLabel(artist: 'Aphex Twin', title: 'Windowlicker'),
      'Aphex Twin - Windowlicker',
    );
  });

  test('formatReleaseLabelFromMap reads playlog / sequence fields', () {
    expect(
      formatReleaseLabelFromMap({
        'artist': 'Boards of Canada',
        'title': 'Roygbiv',
        'release_year': 1998,
      }),
      'Boards of Canada - 1998 - Roygbiv',
    );
  });

  test('missing artist falls back to Unknown', () {
    expect(
      formatReleaseLabel(title: 'Untitled', releaseYear: '2010'),
      'Unknown - 2010 - Untitled',
    );
  });

  test('formatCatalogTitle is year - title under an artist group', () {
    expect(
      formatCatalogTitle('Fold4, Wrap5', 2003),
      '2003 - Fold4, Wrap5',
    );
    expect(formatCatalogTitle('Windowlicker', null), 'Windowlicker');
  });
}
