package dev.tunebag.tunebag_device_core

/**
 * Phased Device boot (CONTEXT glossary: cold-ready / warm boot) as one host-lane job.
 *
 * [coldReady] answers the Shell's `start`; yt-dlp prep and the core's warm boot follow on the
 * same job, so nothing queued on the lane after `start` can run before them. Android-free so
 * it runs in JVM unit tests.
 */
internal fun <T> phasedStart(
    originFetch: Boolean,
    bridgeStart: () -> T,
    coldReady: (T) -> Unit,
    prepareYtdlp: () -> Unit,
    warmBoot: () -> Unit,
) {
    coldReady(bridgeStart())
    // Restricted SKU: no origin engine.
    if (originFetch) prepareYtdlp()
    warmBoot()
}
