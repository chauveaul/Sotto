package dev.chauveau.sotto

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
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
import dev.chauveau.sotto.storage.OfficialModelSpec
import dev.chauveau.sotto.ui.SottoSettingsApp
import dev.chauveau.sotto.ui.theme.SottoTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val hasMicPermission = mutableStateOf(false)
    private val isImeEnabled = mutableStateOf(false)
    private val importStatus = mutableStateOf<String?>(null)
    private val isImporting = mutableStateOf(false)
    private val vocabBackupStatus = mutableStateOf<String?>(null)
    private var pendingCatalogSpec: OfficialModelSpec? = null

    private val app: SottoApplication
        get() = application as SottoApplication

    private val micPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            hasMicPermission.value = granted
        }

    private val modelPickerLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            val expectedSpec = pendingCatalogSpec
            pendingCatalogSpec = null
            if (uri == null) return@registerForActivityResult
            isImporting.value = true
            importStatus.value = if (expectedSpec != null) {
                "Verifying SHA-256 & importing ${expectedSpec.displayName}..."
            } else {
                "Reading selected file..."
            }
            lifecycleScope.launch {
                val result = app.modelImporter.importFromUri(uri, expectedSpec = expectedSpec) { progress ->
                    runOnUiThread { importStatus.value = progress }
                }
                when (result) {
                    is ImportResult.AsrImported -> {
                        app.preferences.registerAsrModel(result.model, activate = true)
                        val badge = if (result.model.verifiedSha256) " (SHA-256 verified)" else ""
                        importStatus.value = "Active speech model: ${result.model.displayName}$badge"
                    }
                    is ImportResult.LlmImported -> {
                        app.preferences.registerLlmModel(result.model, activate = true)
                        val badge = if (result.model.verifiedSha256) " (SHA-256 verified)" else ""
                        importStatus.value = "Active Smart LLM: ${result.model.displayName}$badge"
                    }
                    is ImportResult.Error -> {
                        importStatus.value = result.message
                    }
                }
                isImporting.value = false
            }
        }

    private val exportVocabLauncher =
        registerForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
            if (uri == null) return@registerForActivityResult
            lifecycleScope.launch {
                val result = runCatching {
                    val json = app.preferences.exportVocabularyJson()
                    contentResolver.openOutputStream(uri)?.use { out ->
                        out.write(json.toByteArray(Charsets.UTF_8))
                    } ?: error("Cannot open destination file")
                }
                vocabBackupStatus.value = if (result.isSuccess) {
                    "Exported dictionary, snippets & tone rules to JSON."
                } else {
                    "Export failed: ${result.exceptionOrNull()?.message ?: "unknown error"}"
                }
            }
        }

    private val importVocabLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri == null) return@registerForActivityResult
            lifecycleScope.launch {
                val result = runCatching {
                    val raw = contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.use {
                        it.readText()
                    } ?: error("Cannot open selected file")
                    app.preferences.importVocabularyJson(raw)
                }
                vocabBackupStatus.value = result.fold(
                    onSuccess = { b ->
                        "Imported ${b.dictionary.size} terms, ${b.snippets.size} snippets & ${b.appStyles.size} app rules."
                    },
                    onFailure = { err ->
                        "Import failed: ${err.message ?: "invalid JSON"}"
                    },
                )
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        refreshSystemState()

        setContent {
            val settings by app.preferences.settingsFlow.collectAsState(initial = dev.chauveau.sotto.storage.SottoSettings())
            SottoTheme(themePreference = settings.themePreference) {
                SottoSettingsApp(
                    settings = settings,
                    hasMicPermission = hasMicPermission.value,
                    isImeEnabled = isImeEnabled.value,
                    isImporting = isImporting.value,
                    importStatus = importStatus.value,
                    vocabBackupStatus = vocabBackupStatus.value,
                    onRequestMic = { micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO) },
                    onOpenImeSettings = {
                        startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                    },
                    onShowImePicker = {
                        getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
                    },
                    onDownloadOfficialModel = { spec ->
                        openOfficialDownloadInBrowser(spec)
                    },
                    onPickModelFile = { spec ->
                        pendingCatalogSpec = spec
                        modelPickerLauncher.launch(arrayOf("*/*"))
                    },
                    onExportVocabulary = {
                        exportVocabLauncher.launch("sotto-vocabulary-backup.json")
                    },
                    onImportVocabulary = {
                        importVocabLauncher.launch(arrayOf("application/json", "text/plain", "*/*"))
                    },
                    onDismissVocabStatus = { vocabBackupStatus.value = null },
                    onDismissImportStatus = { importStatus.value = null },
                    preferences = app.preferences,
                )
            }
        }
    }

    private fun openOfficialDownloadInBrowser(spec: OfficialModelSpec) {
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(spec.downloadUrl))
            startActivity(intent)
            importStatus.value =
                "Opened official download for ${spec.displayName} in your browser. " +
                "Once saved, tap \"Import & Use\" on its card to verify SHA-256 and activate."
        } catch (_: ActivityNotFoundException) {
            importStatus.value = "No browser app found to open ${spec.downloadUrl}"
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
