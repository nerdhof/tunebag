# commons-compress is used to unzip libpython.zip.so (symlinks). Keep it intact.
-keep class org.apache.commons.compress.** { *; }
-dontwarn org.apache.commons.compress.**
