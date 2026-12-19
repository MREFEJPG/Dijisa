package com.dijisa.dijisa

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.util.Locale

// Dijisa'nın erişilebilirlik servisi: sadece WhatsApp ekranını görür (dijisa_accessibility.xml).
// Dijisa bir görev "kurmadıkça" hiçbir şeye basmaz; görev 15 saniye içinde yapılmazsa iptal olur.
//   "send"  -> sohbet açılınca Gönder düğmesine basar
//   "voice" / "video" -> sohbetteki sesli / görüntülü arama düğmesine basar, sonra onay penceresini onaylar
//   "confirm" -> sadece "Ara?" onay penceresini onaylar
class DijisaAccessibility : AccessibilityService() {
    companion object {
        @Volatile var instance: DijisaAccessibility? = null
        @Volatile private var task: String? = null
        @Volatile private var until: Long = 0

        fun arm(t: String) {
            task = t
            until = System.currentTimeMillis() + 15000
        }
    }

    private val tr = Locale("tr")

    override fun onServiceConnected() {
        instance = this
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onInterrupt() {}

    override fun onAccessibilityEvent(e: AccessibilityEvent?) {
        val t = task ?: return
        if (System.currentTimeMillis() > until) {
            task = null
            return
        }
        if (e?.packageName?.toString() != "com.whatsapp") return
        val root = rootInActiveWindow ?: return
        when (t) {
            "send" -> {
                if (clickIds(root, listOf("com.whatsapp:id/send", "com.whatsapp:id/send_container")) ||
                    clickLabel(root, setOf("gönder", "send"))
                ) task = null
            }
            "voice" -> {
                if (clickIds(root, listOf("com.whatsapp:id/menuitem_call", "com.whatsapp:id/voice_call_btn")) ||
                    clickLabel(root, setOf("sesli arama", "voice call"))
                ) arm("confirm")
            }
            "video" -> {
                if (clickIds(root, listOf("com.whatsapp:id/menuitem_videocall", "com.whatsapp:id/video_call_btn")) ||
                    clickLabel(root, setOf("görüntülü arama", "video call"))
                ) arm("confirm")
            }
            "confirm" -> {
                if (clickLabel(root, setOf("ara", "call", "sesli ara", "görüntülü ara", "başlat", "start call"), buttonsOnly = true)) {
                    task = null
                }
            }
        }
    }

    private fun clickIds(root: AccessibilityNodeInfo, ids: List<String>): Boolean {
        for (id in ids) {
            for (n in root.findAccessibilityNodeInfosByViewId(id)) {
                if (n.isVisibleToUser && click(n)) return true
            }
        }
        return false
    }

    private fun clickLabel(root: AccessibilityNodeInfo, labels: Set<String>, buttonsOnly: Boolean = false): Boolean {
        val stack = ArrayDeque<AccessibilityNodeInfo>()
        stack.add(root)
        var seen = 0
        while (stack.isNotEmpty() && seen < 800) {
            val n = stack.removeLast()
            seen++
            val label = (n.contentDescription ?: n.text)?.toString()?.lowercase(tr)?.trim()
            val isButton = (n.className?.toString() ?: "").contains("Button")
            if (label != null && label in labels && n.isVisibleToUser && (!buttonsOnly || isButton)) {
                if (click(n)) return true
            }
            for (i in 0 until n.childCount) n.getChild(i)?.let { stack.add(it) }
        }
        return false
    }

    private fun click(node: AccessibilityNodeInfo): Boolean {
        var n: AccessibilityNodeInfo? = node
        while (n != null && !n.isClickable) n = n.parent
        return n?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true
    }
}
