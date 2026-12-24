package dev.chauveau.sotto

import android.app.Application
import android.content.ComponentCallbacks2
import dev.chauveau.sotto.storage.SafModelImporter
import dev.chauveau.sotto.storage.SottoPreferencesStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class SottoApplication : Application() {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    lateinit var preferences: SottoPreferencesStore
        private set

    lateinit var modelImporter: SafModelImporter
        private set

    lateinit var engineManager: SottoEngineManager
        private set

    override fun onCreate() {
        super.onCreate()
        preferences = SottoPreferencesStore(this)
        modelImporter = SafModelImporter(this)
        engineManager = SottoEngineManager(this, preferences, appScope)
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        when (level) {
            ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL,
            ComponentCallbacks2.TRIM_MEMORY_MODERATE,
            ComponentCallbacks2.TRIM_MEMORY_COMPLETE,
            -> {
                appScope.launch {
                    engineManager.releaseAllIfIdle()
                }
            }
            ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW,
            ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN,
            ComponentCallbacks2.TRIM_MEMORY_BACKGROUND,
            -> {
                appScope.launch {
                    engineManager.releaseLlmForMemoryPressure()
                }
            }
        }
    }
}
