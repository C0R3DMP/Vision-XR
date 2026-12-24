package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EnvironmentModeTest {
    @Test fun cameraIsTheBackwardCompatibleDefault() {
        for (input in listOf(null, "camera", "unsupported", 2)) {
            val mode = EnvironmentMode.parse(input)
            assertEquals(EnvironmentMode.CAMERA, mode)
            assertTrue(mode.showsCamera)
            assertNull(mode.asset)
        }
    }

    @Test fun onlyVirtualMarkedUiFramesCanBeCompositedInVr() {
        for (seq in listOf(-1L, 0L, 1L, 0x7fffffL, 0x1000000L)) {
            assertTrue(EnvironmentMode.CAMERA.allowsUi(seq))
            assertFalse(EnvironmentMode.HOME.allowsUi(seq))
            assertFalse(EnvironmentMode.BEACH.allowsUi(seq))
        }
        for (seq in listOf(0x800000L, 0x800001L, 0xffffffL)) {
            assertTrue(EnvironmentMode.HOME.allowsUi(seq))
            assertTrue(EnvironmentMode.BEACH.allowsUi(seq))
        }
    }

    @Test fun virtualModesNeverRequestVisibleCamera() {
        val types = listOf("home" to "environments/home.jpg", "beach" to "environments/beach.jpg")
        for ((id, asset) in types) {
            val mode = EnvironmentMode.parse(id)
            assertEquals(asset, mode.asset)
            assertFalse(mode.showsCamera)
        }
    }
}
