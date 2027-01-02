# iOS SKU xcconfigs

Prefer `SCHEME=Restricted|Full ./scripts/ci_prepare_shell_ios.sh` — it copies these into `ios/Config/` and appends `#include? "../Config/<SKU>.xcconfig"` to `Flutter/Release.xcconfig` and `Debug.xcconfig`, and merges `../overrides/Runner/Info.plist` keys into the generated Runner Info.plist.

Manual Xcode alternative:

1. **Restricted** (default store / dogfood target): set `Based on Configuration File` → `Restricted.xcconfig`
2. **Full** (sideload): → `Full.xcconfig`

The plugin reads `dev.tunebag.origin_fetch` at native `start`.
