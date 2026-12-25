# JNI looks up NoticeCallback.onNotice by name after section-notice flush.
-keep class dev.tunebag.tunebag_device_core.RustHostBridge { *; }
-keep class dev.tunebag.tunebag_device_core.RustHostBridge$NoticeCallback {
  <init>(...);
  public void onNotice(java.lang.String);
}
-keepclassmembers class dev.tunebag.tunebag_device_core.RustHostBridge$NoticeCallback {
  public void onNotice(java.lang.String);
}

# JNI looks up FillRemuxCallback.remux by name during Cache fill.
-keep class dev.tunebag.tunebag_device_core.RustHostBridge$FillRemuxCallback {
  <init>(...);
  public java.lang.String remux(java.lang.String, java.lang.String);
}
