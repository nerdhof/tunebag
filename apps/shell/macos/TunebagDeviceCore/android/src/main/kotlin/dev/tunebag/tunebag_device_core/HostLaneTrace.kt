package dev.tunebag.tunebag_device_core

import java.util.concurrent.Executor

/**
 * Opt-in cold-start timing of the Device core host lane (shell-startup-latency 01).
 * Silent unless [enabled]. Times come from [nowMs] (milliseconds since process start).
 * Android-free so it runs in JVM unit tests.
 */
internal class HostLaneTrace(
    private val enabled: Boolean,
    private val nowMs: () -> Long,
    private val log: (String) -> Unit,
) {
    /** Queue [block] on [lane]; reports when it was queued, how long it waited and ran. */
    fun execute(lane: Executor, label: String, block: () -> Unit) {
        if (!enabled) {
            lane.execute { block() }
            return
        }
        val queued = nowMs()
        lane.execute {
            val started = nowMs()
            try {
                block()
            } finally {
                log("$label at=+${queued}ms wait=${started - queued}ms run=${nowMs() - started}ms")
            }
        }
    }

    /** Time [block] on the calling thread (a step inside a lane job). */
    fun <T> span(label: String, block: () -> T): T {
        if (!enabled) return block()
        val started = nowMs()
        try {
            return block()
        } finally {
            log("$label at=+${started}ms run=${nowMs() - started}ms")
        }
    }

    fun mark(label: String) {
        if (enabled) log("$label at=+${nowMs()}ms")
    }
}
