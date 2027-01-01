package dev.bridgey.android

import java.util.Locale
import org.junit.Assert.*
import org.junit.Test

class NotificationAppListTest {
    @Test fun combinesLauncherWithObservedAndMutedPackages() {
        val apps = notificationApps(
            mapOf("test.chat" to "Chat", "self" to "Bridgey"),
            mapOf("test.chat" to "Old name", "test.clock" to "Clock"),
            setOf("test.disabled"), "self", Locale.US,
        )
        assertEquals(listOf("Chat", "Clock", "test.disabled"), apps.map { it.label })
        assertEquals("test.clock", apps.matching(" ClOc ").single().id)
        assertEquals("test.chat", apps.matching("TEST.CHAT").single().id)
        assertTrue(apps.matching("missing").isEmpty())
        assertEquals(apps, apps.matching("  "))
    }

    @Test fun duplicateLabelsRemainIndependentlySelectable() {
        val apps = notificationApps(mapOf("b" to "Notes", "a" to "Notes"), emptyMap(), emptySet(), "self", Locale.US)
        assertEquals(listOf("a", "b"), apps.map { it.id })
        assertEquals(setOf("en", "ru", "de", "es", "fr", "pt-BR", "hi"), bridgeyLanguages.keys)
    }
}
