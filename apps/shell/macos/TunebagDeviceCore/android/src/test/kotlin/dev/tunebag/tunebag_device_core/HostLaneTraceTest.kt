package dev.tunebag.tunebag_device_core

import java.util.concurrent.Executor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class HostLaneTraceTest {
    private var now = 0L
    private val lines = mutableListOf<String>()
    private val queued = ArrayDeque<Runnable>()
    private val lane = Executor { queued.add(it) }

    private fun trace(enabled: Boolean) = HostLaneTrace(enabled, { now }, { lines.add(it) })

    private fun drain() {
        while (queued.isNotEmpty()) queued.removeFirst().run()
    }

    @Test
    fun laneJobReportsQueueWaitBehindEarlierJob() {
        val trace = trace(enabled = true)
        now = 100
        trace.execute(lane, "refreshDiscovery") { now += 9000 }
        now = 150
        trace.execute(lane, "beginTransport") { now += 5 }
        drain()

        assertEquals(
            listOf(
                "refreshDiscovery at=+100ms wait=50ms run=9000ms",
                "beginTransport at=+150ms wait=9000ms run=5ms",
            ),
            lines,
        )
    }

    @Test
    fun spanReturnsValueAndReportsRunTime() {
        now = 20
        val value = trace(enabled = true).span("bridgeStart") {
            now += 700
            "ok"
        }

        assertEquals("ok", value)
        assertEquals(listOf("bridgeStart at=+20ms run=700ms"), lines)
    }

    @Test
    fun failedSpanIsStillReported() {
        val trace = trace(enabled = true)

        assertThrows(IllegalStateException::class.java) {
            trace.span("bridgeStart") {
                now += 3
                throw IllegalStateException("boom")
            }
        }
        assertEquals(listOf("bridgeStart at=+0ms run=3ms"), lines)
    }

    @Test
    fun markReportsAPointInTime() {
        now = 42
        trace(enabled = true).mark("nsd browse start")

        assertEquals(listOf("nsd browse start at=+42ms"), lines)
    }

    @Test
    fun disabledTraceRunsWorkSilently() {
        val trace = trace(enabled = false)
        var ran = 0
        trace.execute(lane, "playerSnapshot") { ran++ }
        trace.span("bridgeStart") { ran++ }
        trace.mark("nsd browse start")
        drain()

        assertEquals(2, ran)
        assertEquals(emptyList<String>(), lines)
    }
}
