package com.vidbee.vidbee_flutter

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var platformPlugin: VidBeePlatformPlugin? = null
    private var pendingPasteDownload = false
    private var shareReturnPending = false
    private var activityResumed = false
    private var returnChannel: MethodChannel? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        return cache.get(ENGINE_ID) ?: FlutterEngine(context.applicationContext).also {
            cache.put(ENGINE_ID, it)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val existingPlugin =
            flutterEngine.plugins.get(VidBeePlatformPlugin::class.java) as? VidBeePlatformPlugin
        platformPlugin = existingPlugin ?: VidBeePlatformPlugin().also {
            flutterEngine.plugins.add(it)
        }
        returnChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.vidbee.share_return",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "returnToSource") {
                    result.notImplemented()
                } else if (shareReturnPending && activityResumed &&
                    !isFinishing && !isDestroyed) {
                    // Consume once. Do not finish the cached Flutter engine
                    // or launch a specific external app/package.
                    shareReturnPending = false
                    result.success(moveTaskToBack(true))
                } else {
                    result.success(false)
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        returnChannel?.setMethodCallHandler(null)
        returnChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
    }

    override fun onPause() {
        activityResumed = false
        shareReturnPending = false
        super.onPause()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) handleLaunch(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunch(intent)
    }

    private fun handleLaunch(intent: Intent?) {
        shareReturnPending = intent?.action == Intent.ACTION_SEND &&
            intent.type == "text/plain"
        if (intent?.action == ACTION_PASTE_DOWNLOAD) {
            pendingPasteDownload = true
            window.decorView.post { dispatchPasteDownload() }
        } else if (intent?.action == ACTION_OPEN_DOWNLOADS) {
            platformPlugin?.receiveDownloadsNavigation()
        } else {
            platformPlugin?.receiveShare(intent)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) dispatchPasteDownload()
    }

    private fun dispatchPasteDownload() {
        if (!pendingPasteDownload || !hasWindowFocus()) return
        val plugin = platformPlugin ?: return
        pendingPasteDownload = false
        // Clipboard access occurs only in the visible activity after this
        // explicit action; normal launches never read it.
        val text = try {
            val clipboard = getSystemService(ClipboardManager::class.java)
            val clip = clipboard?.primaryClip
            if (clip != null && clip.itemCount > 0) {
                clip.getItemAt(0).text?.toString().orEmpty()
            } else ""
        } catch (_: Exception) {
            ""
        }
        plugin.receivePasteDownload(text)
    }

    // The foreground service protects the process; retaining the engine keeps
    // extractor callbacks and Dart queue/history handling alive without a UI.
    override fun shouldDestroyEngineWithHost(): Boolean = false

    companion object {
        private const val ENGINE_ID = "vidbee_download_engine"
        const val ACTION_PASTE_DOWNLOAD = "com.vidbee.vidbee_flutter.PASTE_DOWNLOAD"
        const val ACTION_OPEN_DOWNLOADS = "com.vidbee.vidbee_flutter.OPEN_DOWNLOADS"
    }
}
