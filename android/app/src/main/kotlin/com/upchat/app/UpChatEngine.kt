package com.upchat.app

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache

/**
 * One Flutter engine for the whole process, not one per window: when the user
 * closes the app while UpChat is on, the window goes away but the app
 * (links to the phones around, history, notifications) keeps running in [MeshService].
 * Reopening shows the same running app.
 */
object UpChatEngine {
    const val ID = "upchat"

    fun get(context: Context): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        cache.get(ID)?.let { return it }
        // The activity starts the Dart code on its first attach.
        val engine = FlutterEngine(context.applicationContext)
        cache.put(ID, engine)
        return engine
    }
}
