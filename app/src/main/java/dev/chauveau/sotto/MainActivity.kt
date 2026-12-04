package dev.chauveau.sotto

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import dev.chauveau.sotto.storage.ImportResult
import dev.chauveau.sotto.ui.SottoSettingsApp
import dev.chauveau.sotto.ui.theme.SottoTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val hasMicPermission = mutableStateOf(false)
    private val isImeEnabled = mutableStateOf(false)
    private val importStatus = mutableStateOf<String?>(null)
    private val isImporting = mutableStateOf(false)

    private val app: SottoApplication
        get() = application as SottoApplication

    private val micPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            hasMicPermission.value = granted
        }

    private val modelPickerLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri == null) return@registerForActivityResult
            isImporting.value = true
            importStatus.value = "Reading selected file..."
            lifecycleScope.launch {
                val result = app.modelImporter.importFromUri(uri) { progress ->
                    importStatus.value = progress
                }
                when (result) {
                    is ImportResult.AsrImported -> {
                        app.preferences.registerAsrModel(result.model, activate = true)
                        importStatus.value = "Imported ASR model: ${result.model.displayName}"
                    }
                    is ImportResult.LlmImported -> {
                        app.preferences.registerLlmModel(result.model, activate = true)
                        importStatus.value = "Imported LLM: ${result.model.displayName}"
                    }
                    is ImportResult.Error -> {
                        importStatus.value = result.message
                    }
                }
                isImporting.value = false
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        refreshSystemState()

        setContent {
            SottoTheme {
                val settings by app.preferences.settingsFlow.collectAsState(initial = dev.chauveau.sotto.storage.SottoSettings())
                SottoSettingsApp(
                    settings = settings,
                    hasMicPermission = hasMicPermission.value,
                    isImeEnabled = isImeEnabled.value,
                    isImporting = isImporting.value,
                    importStatus = importStatus.value,
                    onRequestMic = { micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO) },
                    onOpenImeSettings = {
                        startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                    },
                    onShowImePicker = {
                        getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
                    },
                    onPickModelFile = {
                        modelPickerLauncher.launch(arrayOf("*/*"))
                    },
                    onDismissImportStatus = { importStatus.value = null },
                    preferences = app.preferences,
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        refreshSystemState()
    }

    private fun refreshSystemState() {
        hasMicPermission.value = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED

        val imm = getSystemService(InputMethodManager::class.java)
        isImeEnabled.value = imm?.enabledInputMethodList.orEmpty().any { it.packageName == packageName }
    }
}
