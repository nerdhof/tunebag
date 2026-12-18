import 'package:flutter/material.dart';

import '../shell_scaffold.dart' show kShellWideBreakpoint;

/// Wide (Mac dogfood) toolbar control height.
const double kFocusToolbarControlHeight = 30.0;

/// Narrow (phone) toolbar control height — roomier finger targets.
const double kFocusToolbarControlHeightNarrow = 32.0;

/// Centered transport disc on cover thumbs (Playlog / Catalog / Intents).
const double kCoverTransportDisc = 36.0;

/// Glyph inside [kCoverTransportDisc].
const double kCoverTransportIcon = 22.0;

/// True when shell chrome uses the wide (≥ [kShellWideBreakpoint]) layout.
bool shellIsWide(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;

/// Toolbar filter/action control height for the current width.
double shellToolbarControlHeight(BuildContext context) => shellIsWide(context)
    ? kFocusToolbarControlHeight
    : kFocusToolbarControlHeightNarrow;
