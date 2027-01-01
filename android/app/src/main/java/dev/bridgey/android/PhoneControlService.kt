package dev.bridgey.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.KeyguardManager
import android.graphics.Path
import android.graphics.Rect
import android.os.PowerManager
import android.view.accessibility.AccessibilityEvent
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

// Only direct user gestures. No node retrieval, text access, key filtering,
// global actions, clipboard, or automatic interaction with permission prompts.
class PhoneControlService : AccessibilityService() {
    private var active = false
    private var blocked = true
    internal val allowsGestures: Boolean get() = active && !blocked && current === this
    private var inFlight = false

    override fun onServiceConnected() {
        super.onServiceConnected()
        if (!(application as BridgeyApplication).isPrimaryUser) return
        current = this
        enabled.value = true
    }

    internal fun listen(value: Boolean) {
        active = value
        blocked = true
        // Only while the user is sharing with control, use the foreground
        // package to suppress interaction with Bridgey and system surfaces.
        val info = serviceInfo ?: return
        info.eventTypes = if (value) AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED else 0
        serviceInfo = info
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (!active || event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        blocked = !allowsPhoneInput(event.packageName?.toString(), packageName)
    }

    internal fun perform(gesture: PhoneGesture, bounds: Rect) {
        if (!active || blocked || inFlight || current !== this ||
            getSystemService(KeyguardManager::class.java).isKeyguardLocked ||
            !getSystemService(PowerManager::class.java).isInteractive) return
        fun x(value: Int) = (bounds.width() - 1) * (value / 10000f)
        fun y(value: Int) = (bounds.height() - 1) * (value / 10000f)
        val path = Path().apply {
            moveTo(x(gesture.x), y(gesture.y))
            if (gesture.endX != gesture.x || gesture.endY != gesture.y) lineTo(x(gesture.endX), y(gesture.endY))
        }
        val stroke = GestureDescription.StrokeDescription(path, 0, gesture.duration.toLong())
        val description = GestureDescription.Builder().addStroke(stroke).build()
        inFlight = dispatchGesture(description, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription) { inFlight = false }
            override fun onCancelled(gestureDescription: GestureDescription) { inFlight = false }
        }, null)
    }

    override fun onInterrupt() {
        blocked = true
        if (active) stopControl()
    }

    private fun stopControl() {
        val app = application as BridgeyApplication
        if (!app.isPrimaryUser) return
        val share = app.pairing.screen
        val status = share.state.value
        if (status.control) share.stop(status.token)
    }

    override fun onDestroy() {
        if (current === this) {
            current = null
            enabled.value = false
            stopControl()
        }
        super.onDestroy()
    }

    companion object {
        internal var current: PhoneControlService? = null
            private set
        private val enabled = MutableStateFlow(false)
        internal val available = enabled.asStateFlow()
    }
}
