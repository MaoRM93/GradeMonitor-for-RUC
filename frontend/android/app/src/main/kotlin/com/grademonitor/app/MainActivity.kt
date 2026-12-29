package com.grademonitor.app

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AndroidPlatformBridge.attach(this, flutterEngine)
        QrInputBridge.attach(this, flutterEngine)
        ScheduleWidgetChannel.attach(this, flutterEngine, intent)
        PortalWebViewBridge.attach(this, flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        ScheduleWidgetChannel.handleNewIntent(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (QrInputBridge.onActivityResult(requestCode, resultCode, data)) return
        if (PortalWebViewBridge.onActivityResult(this, requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (QrInputBridge.onRequestPermissionsResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        ScheduleWidgetChannel.dispose()
        QrInputBridge.dispose()
        PortalWebViewBridge.dispose(this)
        super.onDestroy()
    }
}
