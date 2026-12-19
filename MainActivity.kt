package com.dijisa.dijisa

import android.app.SearchManager
import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.BatteryManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import java.util.Locale
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Dijisa'nın Android tarafı: WhatsApp sesli / görüntülü arama.
// WhatsApp, rehberdeki her kişi için "vnd.com.whatsapp.voip.call" türünde bir kayıt ekler.
// O kaydı ACTION_VIEW ile açmak, WhatsApp'ın kendi "ara" düğmesine basmakla aynı şeydir.
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dijisa/whatsapp")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "apps" -> { result.success(launcherApps()); return@setMethodCallHandler }
                        "findByLabel" -> {
                            val labels = (call.argument<List<String>>("labels") ?: emptyList()).map { it.lowercase(tr) }
                            result.success(launcherApps().firstOrNull { (it["label"] ?: "").lowercase(tr).trim() in labels }?.get("pkg"))
                            return@setMethodCallHandler
                        }
                        "launch" -> {
                            val i = packageManager.getLaunchIntentForPackage(call.argument<String>("pkg") ?: "")
                            if (i == null) result.success(false) else {
                                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i); result.success(true)
                            }
                            return@setMethodCallHandler
                        }
                        // Otomatik gönder/ara servisi açık mı?
                        "a11y" -> {
                            val on = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
                                ?.contains("$packageName/") == true
                            result.success(on && DijisaAccessibility.instance != null)
                            return@setMethodCallHandler
                        }
                        "openA11y" -> {
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        // Servise bir görev ver: send, voice, video, confirm
                        "arm" -> {
                            DijisaAccessibility.arm(call.argument<String>("task") ?: "")
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        // WhatsApp'ta kişinin sohbetini mesaj yazılı olarak açar.
                        "waOpen" -> {
                            val n = call.argument<String>("number") ?: ""
                            val text = call.argument<String>("text") ?: ""
                            val u = "https://api.whatsapp.com/send?phone=$n" +
                                (if (text.isEmpty()) "" else "&text=" + Uri.encode(text))
                            val i = Intent(Intent.ACTION_VIEW, Uri.parse(u))
                            i.setPackage("com.whatsapp")
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            if (i.resolveActivity(packageManager) == null) result.success(false) else {
                                startActivity(i); result.success(true)
                            }
                            return@setMethodCallHandler
                        }
                        // Metni bir uygulamanın "paylaş" ekranına gönderir (Telegram, Instagram, Messenger...).
                        "share" -> {
                            val i = Intent(Intent.ACTION_SEND)
                            i.type = "text/plain"
                            i.putExtra(Intent.EXTRA_TEXT, call.argument<String>("text") ?: "")
                            i.setPackage(call.argument<String>("pkg") ?: "")
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            if (i.resolveActivity(packageManager) == null) result.success(false) else {
                                startActivity(i); result.success(true)
                            }
                            return@setMethodCallHandler
                        }
                        // El feneri aç / kapat.
                        "torch" -> {
                            val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
                            val id = cm.cameraIdList.firstOrNull {
                                cm.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                            }
                            if (id == null) result.success(false) else {
                                cm.setTorchMode(id, call.argument<Boolean>("on") ?: true); result.success(true)
                            }
                            return@setMethodCallHandler
                        }
                        // Medya sesi: up, down, mute, unmute, max.
                        "volume" -> {
                            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val s = AudioManager.STREAM_MUSIC
                            val ui = AudioManager.FLAG_SHOW_UI
                            when (call.argument<String>("dir")) {
                                "up" -> { am.adjustStreamVolume(s, AudioManager.ADJUST_UNMUTE, 0); repeat(3) { am.adjustStreamVolume(s, AudioManager.ADJUST_RAISE, ui) } }
                                "down" -> repeat(3) { am.adjustStreamVolume(s, AudioManager.ADJUST_LOWER, ui) }
                                "mute" -> am.adjustStreamVolume(s, AudioManager.ADJUST_MUTE, ui)
                                "unmute" -> am.adjustStreamVolume(s, AudioManager.ADJUST_UNMUTE, ui)
                                "max" -> am.setStreamVolume(s, am.getStreamMaxVolume(s), ui)
                            }
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        // Şarj yüzdesi ve şarj oluyor mu.
                        "battery" -> {
                            val bm = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
                            result.success(mapOf(
                                "level" to bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY),
                                "charging" to bm.isCharging
                            ))
                            return@setMethodCallHandler
                        }
                        "playSearch" -> {
                            val q = call.argument<String>("query") ?: ""
                            val playlist = call.argument<Boolean>("playlist") ?: false
                            val i = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH)
                            i.setPackage(call.argument<String>("pkg") ?: "")
                            i.putExtra(SearchManager.QUERY, q)
                            if (playlist) {
                                i.putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/playlist")
                                i.putExtra("android.intent.extra.playlist", q)
                            } else {
                                i.putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/*")
                            }
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            if (i.resolveActivity(packageManager) == null) result.success(false) else {
                                startActivity(i); result.success(true)
                            }
                            return@setMethodCallHandler
                        }
                    }
                } catch (e: Exception) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                if (call.method != "call") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val number = call.argument<String>("number") ?: ""
                    val video = call.argument<Boolean>("video") ?: false
                    result.success(whatsappCall(number, video))
                } catch (e: Exception) {
                    result.success(false)
                }
            }
    }

    private val tr = Locale("tr")

    // Telefondaki, ana ekranda simgesi olan bütün uygulamalar: (ad, paket adı).
    private fun launcherApps(): List<Map<String, String>> {
        val i = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return packageManager.queryIntentActivities(i, 0)
            .map { mapOf("label" to it.loadLabel(packageManager).toString(), "pkg" to it.activityInfo.packageName) }
            .filter { it["pkg"] != packageName }
            .distinctBy { it["pkg"] }
            .sortedBy { (it["label"] ?: "").lowercase(tr) }
    }

    private fun whatsappCall(number: String, video: Boolean): Boolean {
        val mime = if (video) "vnd.android.cursor.item/vnd.com.whatsapp.video.call"
        else "vnd.android.cursor.item/vnd.com.whatsapp.voip.call"
        val digits = number.filter { it.isDigit() }
        if (digits.length < 7) return false
        // Numaranın son 10 hanesini karşılaştır (0532..., +90532..., 90532... aynı sayılsın).
        val tail = if (digits.length > 10) digits.takeLast(10) else digits
        var dataId: Long? = null
        contentResolver.query(
            ContactsContract.Data.CONTENT_URI,
            arrayOf(ContactsContract.Data._ID, ContactsContract.Data.DATA1),
            ContactsContract.Data.MIMETYPE + "=?",
            arrayOf(mime),
            null
        )?.use { c ->
            while (c.moveToNext()) {
                val d1 = (c.getString(1) ?: "").filter { it.isDigit() }
                if (d1.endsWith(tail)) {
                    dataId = c.getLong(0)
                    break
                }
            }
        }
        val id = dataId ?: return false
        val intent = Intent(Intent.ACTION_VIEW)
        intent.setDataAndType(Uri.withAppendedPath(ContactsContract.Data.CONTENT_URI, id.toString()), mime)
        intent.setPackage("com.whatsapp")
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        return true
    }
}
