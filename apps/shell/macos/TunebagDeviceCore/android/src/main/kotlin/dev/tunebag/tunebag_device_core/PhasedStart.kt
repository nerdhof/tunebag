package dev.tunebag.tunebag_device_core

/**
 * Phased Device boot (CONTEXT glossary: cold-ready / warm boot): the `start` job on the host
 * lane.
 *
 * [coldReady] answers the Shell's `start` and the job ends there for the lane: Shell invokes
 * queue behind it, so nothing slow may follow. yt-dlp prep goes to [offLane]; [kickWarmBoot]
 * comes after it, because the core's origin cookies publish reads the yt-dlp environment.
 * Known race: a fill requested before [prepareYtdlp] ends (the Shell's `requestFill`, a Peer
 * ingest) can fail its origin downloads until a later pass.
 * Android-free so it runs in JVM unit tests.
 */
internal fun <T> phasedStart(
    originFetch: Boolean,
    bridgeStart: () -> T,
    coldReady: (T) -> Unit,
    offLane: (() -> Unit) -> Unit,
    prepareYtdlp: () -> Unit,
    kickWarmBoot: () -> Unit,
) {
    coldReady(bridgeStart())
    // Restricted SKU: no origin engine to wait for.
    if (!originFetch) {
        kickWarmBoot()
        return
    }
    offLane {
        prepareYtdlp()
        kickWarmBoot()
    }
}
