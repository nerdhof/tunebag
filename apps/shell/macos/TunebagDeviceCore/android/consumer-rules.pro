# JNI looks up NoticeCallback.onNotice by name after section-notice flush.
-keep class dev.tunebag.tunebag_device_core.RustHostBridge { *; }
-keep class dev.tunebag.tunebag_device_core.RustHostBridge$NoticeCallback {
  <init>(...);
  public void onNotice(java.lang.String);
}
-keepclassmembers class dev.tunebag.tunebag_device_core.RustHostBridge$NoticeCallback {
  public void onNotice(java.lang.String);
}
