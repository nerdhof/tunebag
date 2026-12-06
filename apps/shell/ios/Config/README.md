# iOS SKU xcconfigs

After `flutter create --platforms=ios`, attach these files to Runner build configurations in Xcode:

1. **Restricted** (default store target): set `Based on Configuration File` → `Restricted.xcconfig`
2. **Full** (sideload): → `Full.xcconfig`

Ensure the Runner target **Info.plist** includes keys from `../overrides/Runner/Info.plist` (merge by hand or script). The plugin reads `dev.tunebag.origin_fetch` at `DeviceCoreChannelClient.start` via native `start`.