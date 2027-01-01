package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BridgeySettingsTest {
    @Test
    fun remoteInputIsOffByDefaultAndForLegacyPeers() {
        assertEquals("remote_input", BridgeyFeature.REMOTE_INPUT.key)
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.REMOTE_INPUT))
        assertFalse(featureOnByDefault(BridgeyFeature.REMOTE_INPUT))
        assertTrue(featureOnByDefault(BridgeyFeature.CLIPBOARD))
    }

    @Test
    fun migratingBuild52PreservesControlsButNeverGrantsDirectDial() {
        assertTrue(loadCallPreferences(emptyMap<String, Boolean>()) == CallPreferences())
        for (old in listOf(false, true)) {
            val values = mapOf("calls.direct_enabled" to old)
            assertTrue(loadCallPreferences(values) == CallPreferences(controls = old))
            assertTrue(loadCallPreferences(values + ("global.calls" to false)) == CallPreferences())
            assertFalse(loadCallPreferences(values + ("calls.controls" to false)).controls)
        }
    }

    @Test
    fun directDialAndLiveCallConsentAreIndependent() {
        val choices = listOf(false, true)
        for (controls in choices) for (dial in choices) {
            val calls = loadCallPreferences(mapOf("calls.controls" to controls, "calls.dial_without_confirmation" to dial))
            assertTrue(calls.directDial == dial)
            for (enabled in choices) for (notifications in choices) for (grant in choices) {
                val expected = controls && enabled && notifications && grant
                assertTrue(calls.canShareStatus(enabled, notifications, grant) == expected)
            }
        }
    }

    @Test
    fun globalSwitchOverridesPerDeviceSwitch() {
        assertFalse(effectiveFeatureEnabled(globalEnabled = false, deviceEnabled = true))
        assertFalse(effectiveFeatureEnabled(globalEnabled = false, deviceEnabled = null))
    }

    @Test
    fun deviceSwitchOverridesEnabledGlobalDefault() {
        assertFalse(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = false))
        assertTrue(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = true))
        assertTrue(effectiveFeatureEnabled(globalEnabled = true, deviceEnabled = null))
    }

    @Test
    fun featureRequiresBothDevicesToOfferIt() {
        assertTrue(effectiveFeatureAvailable(localEnabled = true, remoteEnabled = true))
        assertFalse(effectiveFeatureAvailable(localEnabled = true, remoteEnabled = false))
        assertFalse(effectiveFeatureAvailable(localEnabled = false, remoteEnabled = true))
    }

    @Test
    fun newerFeaturesAreOffForLegacyPeers() {
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.CALLS))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.PING))
        assertTrue(featureEnabledByLegacyPeer(BridgeyFeature.BATTERY))
    }
}
