import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

/// Companion `PLATFORM_LABELS` / `PLATFORM_SVG` (app.js).
const platformLabels = <String, String>{
  'soundcloud': 'SoundCloud',
  'hearthisat': 'hearthis.at',
  'bandcamp': 'Bandcamp',
  'youtube': 'YouTube',
};

/// Companion `PLATFORM_SVG` paths (app.js).
const platformSvg = <String, String>{
  'soundcloud':
      '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M1.75 12.85c0 .46.37.84.84.84h.42c.46 0 .84-.38.84-.84V9.6c0-.46-.38-.84-.84-.84h-.42c-.47 0-.84.38-.84.84v3.25zm3.36 2.1c0 .46.38.84.84.84h.42c.46 0 .84-.38.84-.84V7.5c0-.46-.38-.84-.84-.84h-.42c-.46 0-.84.38-.84.84v7.45zm3.37.42c0 .46.37.84.84.84h.42c.46 0 .84-.38.84-.84V6.2c0-.46-.38-.84-.84-.84h-.42c-.47 0-.84.38-.84.84v9.17zm3.36.21V5.36c0-.7.57-1.26 1.26-1.26.7 0 1.26.56 1.26 1.26v10.22h2.94c2.52 0 4.56-2.04 4.56-4.56 0-2.4-1.86-4.36-4.21-4.54a3.78 3.78 0 0 0-7.07 1.84v7.96c0 .46.38.84.84.84h.42c.01 0 .01 0 0 0z"/></svg>',
  'hearthisat':
      '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12 2a7 7 0 0 0-7 7v3.2A3.8 3.8 0 0 0 8.8 16H10v4h4v-4h1.2A3.8 3.8 0 0 0 19 12.2V9a7 7 0 0 0-7-7zm-2.5 8.5a1.2 1.2 0 1 1 0-2.4 1.2 1.2 0 0 1 0 2.4zm5 0a1.2 1.2 0 1 1 0-2.4 1.2 1.2 0 0 1 0 2.4z"/></svg>',
  'bandcamp':
      '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M0 18.75l7.06-13.5H24l-7.06 13.5H0z"/></svg>',
  'youtube':
      '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M23.5 7.2a3 3 0 0 0-2.1-2.1C19.5 4.6 12 4.6 12 4.6s-7.5 0-9.4.5A3 3 0 0 0 .5 7.2 31.5 31.5 0 0 0 0 12a31.5 31.5 0 0 0 .5 4.8 3 3 0 0 0 2.1 2.1c1.9.5 9.4.5 9.4.5s7.5 0 9.4-.5a3 3 0 0 0 2.1-2.1A31.5 31.5 0 0 0 24 12a31.5 31.5 0 0 0-.5-4.8zM9.75 15.02V8.98L15.5 12l-5.75 3.02z"/></svg>',
};

/// Prefer release [url], else [artistUrl] — companion `appendReleaseSourceLink`.
({String href, String page})? resolveSourcePageHref({
  String? url,
  String? artistUrl,
}) {
  final release = url?.trim() ?? '';
  if (release.isNotEmpty) {
    return (href: release, page: 'release');
  }
  final artist = artistUrl?.trim() ?? '';
  if (artist.isNotEmpty) {
    return (href: artist, page: 'artist');
  }
  return null;
}

/// Platform icon that opens the release (or artist) page in the system browser.
///
/// Mirrors companion `createSourcePageLink` / `appendReleaseSourceLink`.
class PlatformSourceLink extends StatelessWidget {
  const PlatformSourceLink({
    super.key,
    required this.platform,
    this.url,
    this.artistUrl,
    this.size = 14,
    this.onOpen,
  });

  final String? platform;
  final String? url;
  final String? artistUrl;
  final double size;

  /// Test seam; defaults to [launchUrl].
  final Future<bool> Function(Uri uri)? onOpen;

  @override
  Widget build(BuildContext context) {
    final target = resolveSourcePageHref(url: url, artistUrl: artistUrl);
    if (target == null) {
      return const SizedBox.shrink();
    }
    final uri = Uri.tryParse(target.href);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return const SizedBox.shrink();
    }

    final key = platform?.trim() ?? '';
    final label = platformLabels[key] ?? (key.isEmpty ? 'source' : key);
    final tip = 'Open ${target.page} page on $label';

    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: () async {
          final open = onOpen ??
              ((u) => launchUrl(u, mode: LaunchMode.externalApplication));
          await open(uri);
        },
        customBorder: const CircleBorder(),
        child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Semantics(
            button: true,
            label: tip,
            child: PlatformSymbol(platform: key, size: size),
          ),
        ),
      ),
    );
  }
}

/// Non-link platform icon (Intent filter sources; companion `.platform-symbol`).
class PlatformSymbol extends StatelessWidget {
  const PlatformSymbol({
    super.key,
    required this.platform,
    this.size = 14,
  });

  final String platform;
  final double size;

  @override
  Widget build(BuildContext context) {
    final key = platform.trim();
    final label = platformLabels[key] ?? (key.isEmpty ? 'source' : key);
    final color = Theme.of(context).colorScheme.primary;
    final svg = platformSvg[key];
    final icon = svg != null
        ? SvgPicture.string(
            svg,
            width: size,
            height: size,
            colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
            excludeFromSemantics: true,
          )
        : Icon(Icons.public, size: size, color: color);
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: icon,
      ),
    );
  }
}
