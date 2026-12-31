package dev.tunebag.tunebag_device_core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PhasedStartTest {
    private val steps = mutableListOf<String>()

    private fun start(originFetch: Boolean, bridgeStart: () -> String = { "device-1" }) {
        phasedStart(
            originFetch = originFetch,
            bridgeStart = {
                steps.add("bridgeStart")
                bridgeStart()
            },
            coldReady = { steps.add("coldReady $it") },
            prepareYtdlp = { steps.add("prepareYtdlp") },
            warmBoot = { steps.add("warmBoot") },
        )
    }

    @Test
    fun startIsReportedBeforeYtdlpAndWarmBoot() {
        start(originFetch = true)

        assertEquals(
            listOf("bridgeStart", "coldReady device-1", "prepareYtdlp", "warmBoot"),
            steps,
        )
    }

    @Test
    fun restrictedSkuNeverPreparesYtdlp() {
        start(originFetch = false)

        assertEquals(listOf("bridgeStart", "coldReady device-1", "warmBoot"), steps)
    }

    @Test
    fun failedStartRunsNothingElse() {
        assertThrows(IllegalStateException::class.java) {
            start(originFetch = true) { throw IllegalStateException("no bag") }
        }

        assertEquals(listOf("bridgeStart"), steps)
    }
}
