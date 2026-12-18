package com.dijisa.dijisa

import android.content.Intent
import android.net.Uri
import android.provider.ContactsContract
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
