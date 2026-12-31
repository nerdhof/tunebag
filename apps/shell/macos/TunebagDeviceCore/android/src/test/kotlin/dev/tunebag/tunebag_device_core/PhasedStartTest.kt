package dev.tunebag.tunebag_device_core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PhasedStartTest {
    private val steps = mutableListOf<String>()
    /** Work handed off the host lane, not yet run. */
    private val offLane = mutableListOf<() -> Unit>()

    private fun start(originFetch: Boolean, bridgeStart: () -> String = { "device-1" }) {
        phasedStart(
            originFetch = originFetch,
            bridgeStart = {
                steps.add("bridgeStart")
                bridgeStart()
            },
            coldReady = { steps.add("coldReady $it") },
            offLane = { offLane.add(it) },
            prepareYtdlp = { steps.add("prepareYtdlp") },
            kickWarmBoot = { steps.add("kickWarmBoot") },
        )
    }

    @Test
    fun startJobEndsWithoutWaitingForYtdlp() {
        start(originFetch = true)

        assertEquals(listOf("bridgeStart", "coldReady device-1"), steps)

        offLane.single().invoke()
        assertEquals(
            listOf("bridgeStart", "coldReady device-1", "prepareYtdlp", "kickWarmBoot"),
            steps,
        )
    }

    @Test
    fun restrictedSkuNeverPreparesYtdlp() {
        start(originFetch = false)

        assertEquals(listOf("bridgeStart", "coldReady device-1", "kickWarmBoot"), steps)
        assertEquals(0, offLane.size)
    }

    @Test
    fun failedStartRunsNothingElse() {
        assertThrows(IllegalStateException::class.java) {
            start(originFetch = true) { throw IllegalStateException("no bag") }
        }

        assertEquals(listOf("bridgeStart"), steps)
        assertEquals(0, offLane.size)
    }
}
