package com.example.token_taker

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "token_taker/whatsapp"
    private val printerChannel = "token_taker/btprinter"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
super.configureFlutterEngine(flutterEngine)

        io.flutter.plugin.common.MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "token_taker/edge"
        ).setMethodCallHandler { call, result ->
            if (call.method != "set") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                val view = window.decorView
                val on = call.arguments == true
                view.post {
                    val d = resources.displayMetrics.density
                    val h = (200 * d).toInt()
                    val top = (view.height - h) / 2
                    view.systemGestureExclusionRects =
                        if (on) listOf(
                            android.graphics.Rect(
                                view.width - (40 * d).toInt(), top, view.width, top + h
                            )
                        ) else emptyList()
                }
            }
            result.success(null)
        }
                var buzz: android.media.AudioTrack? = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "token_taker/buzz")
            .setMethodCallHandler { call, result ->
                buzz?.release()
                buzz = null
                if (call.method == "play") {
                    val rate = 22050
                    val random = java.util.Random(7)
                    var soft = 0.0
                    // 2 seconds of static with a low hum and crackle
                    val samples = ShortArray(rate * 2) { i ->
                        val noise = random.nextDouble() * 2 - 1
                        soft += 0.45 * (noise - soft)
                        val hum = Math.sin(2 * Math.PI * 100 * i / rate)
                        val crackle = if (random.nextInt(1800) == 0) noise * 0.5 else 0.0
                        ((soft * 0.13 + hum * 0.05 + crackle * 0.6) * 32767).toInt().toShort()
                    }
                    buzz = android.media.AudioTrack(
                        android.media.AudioManager.STREAM_MUSIC,
                        rate,
                        android.media.AudioFormat.CHANNEL_OUT_MONO,
                        android.media.AudioFormat.ENCODING_PCM_16BIT,
                        samples.size * 2,
                        android.media.AudioTrack.MODE_STATIC
                    ).apply {
                        write(samples, 0, samples.size)
                        setLoopPoints(0, samples.size, -1)
                        play()
                    }
                }
                result.success(null)
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "share") {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    val phone = call.argument<String>("phone") ?: ""
                    val texts = call.argument<List<String>>("texts") ?: emptyList()
                    try {
                        result.success(shareToWhatsApp(paths, phone, texts))
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, printerChannel)
            .setMethodCallHandler { call, result ->
                val main = Handler(Looper.getMainLooper())
                Thread {
                    try {
                        when (call.method) {
                            "connect" -> {
                                val err = BtPrinter.connect(call.argument<String>("mac")!!)
                                main.post { result.success(err) }
                            }
                            "write" -> {
                                BtPrinter.write(call.argument<ByteArray>("data")!!)
                                main.post { result.success(true) }
                            }
                            "close" -> {
                                BtPrinter.close()
                                main.post { result.success(true) }
                            }
                            else -> main.post { result.notImplemented() }
                        }
                    } catch (e: Exception) {
                        main.post { result.error("BT", e.message, null) }
                    }
                }.start()
            }
    }

    private fun isInstalled(pkg: String): Boolean =
        try {
            packageManager.getPackageInfo(pkg, 0)
            true
        } catch (e: PackageManager.NameNotFoundException) {
            false
        }

    /** Returns false if WhatsApp is not installed. */
    private fun shareToWhatsApp(
        paths: List<String>,
        phone: String,
        texts: List<String>
    ): Boolean {
        val pkg = when {
            isInstalled("com.whatsapp") -> "com.whatsapp"
            isInstalled("com.whatsapp.w4b") -> "com.whatsapp.w4b"
            else -> return false
        }
        if (paths.isEmpty()) return false

        val authority = "$packageName.tokentaker.fileprovider"
        val uris = ArrayList<Uri>()
        for (p in paths) {
            val uri = FileProvider.getUriForFile(this, authority, File(p))
            grantUriPermission(pkg, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            uris.add(uri)
        }

        val intent =
            if (uris.size == 1) {
                Intent(Intent.ACTION_SEND).apply {
                    putExtra(Intent.EXTRA_STREAM, uris[0])
                }
            } else {
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                }
            }

        intent.type = "image/jpeg"
        intent.setPackage(pkg)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

        if (texts.isNotEmpty()) {
            if (uris.size == 1) {
                intent.putExtra(Intent.EXTRA_TEXT, texts[0])
            } else {
                intent.putCharSequenceArrayListExtra(
                    Intent.EXTRA_TEXT,
                    ArrayList<CharSequence>(texts)
                )
            }
        }

        if (phone.isNotEmpty()) {
            intent.putExtra("jid", "$phone@s.whatsapp.net")
        }

        startActivity(intent)
        return true
    }
}