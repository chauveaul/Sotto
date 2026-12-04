package dev.chauveau.sotto.storage

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

private val Context.sottoDataStore: DataStore<Preferences> by preferencesDataStore(name = "sotto_settings")

class SottoPreferencesStore(context: Context) {
    private val appContext = context.applicationContext
    private val dataStore = appContext.sottoDataStore

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    private object Keys {
        val ACTIVE_ASR_ID = stringPreferencesKey("active_asr_id")
        val ACTIVE_LLM_ID = stringPreferencesKey("active_llm_id")
        val CLEANUP_MODE = stringPreferencesKey("cleanup_mode")
        val THEME_PREFERENCE = stringPreferencesKey("theme_preference")
        val CAPITALIZATION_MODE = stringPreferencesKey("capitalization_mode")
        val DEFAULT_TONE = stringPreferencesKey("default_tone")
        val PREFER_BLUETOOTH_MIC = booleanPreferencesKey("prefer_bluetooth_mic")
        val AUTO_RETURN_IME = booleanPreferencesKey("auto_return_ime")
        val AUTO_START_LISTENING = booleanPreferencesKey("auto_start_listening")
        val HAPTIC_FEEDBACK = booleanPreferencesKey("haptic_feedback")
        val HANDS_FREE_AUTO_STOP = booleanPreferencesKey("hands_free_auto_stop")
        val VAD_SILENCE_MS = intPreferencesKey("vad_silence_ms")
        val REMOVE_FILLERS = booleanPreferencesKey("remove_fillers")
        val SMART_PUNCTUATION = booleanPreferencesKey("smart_punctuation")
        val INSTALLED_ASR_JSON = stringPreferencesKey("installed_asr_json")
        val INSTALLED_LLM_JSON = stringPreferencesKey("installed_llm_json")
        val DICTIONARY_JSON = stringPreferencesKey("dictionary_json")
        val SNIPPETS_JSON = stringPreferencesKey("snippets_json")
        val APP_STYLES_JSON = stringPreferencesKey("app_styles_json")
    }

    val settingsFlow: Flow<SottoSettings> = dataStore.data.map { prefs ->
        val customAsr = decodeList<InstalledAsrModel>(prefs[Keys.INSTALLED_ASR_JSON])
            .filter { it.isBundled || File(it.path).exists() }
        val allAsr = buildList {
            add(SottoSettings.BUNDLED_MOONSHINE_MODEL)
            addAll(customAsr.filterNot { it.id == SottoSettings.BUNDLED_MOONSHINE_ID })
        }

        val installedLlm = decodeList<InstalledLlmModel>(prefs[Keys.INSTALLED_LLM_JSON])
            .filter { File(it.filePath).exists() }

        val cleanupMode = prefs[Keys.CLEANUP_MODE]
            ?.let { runCatching { CleanupMode.valueOf(it) }.getOrNull() }
            ?: CleanupMode.FAST

        val themePreference = prefs[Keys.THEME_PREFERENCE]
            ?.let { runCatching { ThemePreference.valueOf(it) }.getOrNull() }
            ?: ThemePreference.DARK

        val capitalizationMode = prefs[Keys.CAPITALIZATION_MODE]
            ?.let { runCatching { CapitalizationMode.valueOf(it) }.getOrNull() }
            ?: CapitalizationMode.AUTO

        val defaultTone = prefs[Keys.DEFAULT_TONE]
            ?.let { runCatching { StyleTone.valueOf(it) }.getOrNull() }
            ?: StyleTone.NATURAL

        val activeLlmId = prefs[Keys.ACTIVE_LLM_ID]
            ?.takeIf { id -> installedLlm.any { it.id == id } }

        SottoSettings(
            activeAsrModelId = prefs[Keys.ACTIVE_ASR_ID] ?: SottoSettings.BUNDLED_MOONSHINE_ID,
            activeLlmModelId = activeLlmId,
            cleanupMode = cleanupMode,
            themePreference = themePreference,
            capitalizationMode = capitalizationMode,
            defaultTone = defaultTone,
            preferBluetoothMic = prefs[Keys.PREFER_BLUETOOTH_MIC] ?: true,
            autoReturnToPreviousIme = prefs[Keys.AUTO_RETURN_IME] ?: false,
            autoStartListening = prefs[Keys.AUTO_START_LISTENING] ?: false,
            hapticFeedback = prefs[Keys.HAPTIC_FEEDBACK] ?: true,
            handsFreeAutoStop = prefs[Keys.HANDS_FREE_AUTO_STOP] ?: true,
            vadSilenceMs = prefs[Keys.VAD_SILENCE_MS] ?: 1100,
            removeFillers = prefs[Keys.REMOVE_FILLERS] ?: true,
            smartPunctuation = prefs[Keys.SMART_PUNCTUATION] ?: true,
            installedAsrModels = allAsr,
            installedLlmModels = installedLlm,
            dictionary = prefs[Keys.DICTIONARY_JSON]?.let { decodeList<DictionaryEntry>(it) }
                ?: SottoSettings.DEFAULT_DICTIONARY,
            snippets = decodeList(prefs[Keys.SNIPPETS_JSON]),
            appStyles = prefs[Keys.APP_STYLES_JSON]?.let { decodeList<AppStyleRule>(it) }
                ?: SottoSettings.DEFAULT_APP_STYLES,
        )
    }

    suspend fun currentSettings(): SottoSettings = settingsFlow.first()

    suspend fun setActiveAsrModel(modelId: String) {
        dataStore.edit { it[Keys.ACTIVE_ASR_ID] = modelId }
    }

    suspend fun setActiveLlmModel(modelId: String?) {
        dataStore.edit { prefs ->
            if (modelId == null) prefs.remove(Keys.ACTIVE_LLM_ID)
            else prefs[Keys.ACTIVE_LLM_ID] = modelId
        }
    }

    suspend fun setCleanupMode(mode: CleanupMode) {
        dataStore.edit { it[Keys.CLEANUP_MODE] = mode.name }
    }

    suspend fun setThemePreference(theme: ThemePreference) {
        dataStore.edit { it[Keys.THEME_PREFERENCE] = theme.name }
    }

    suspend fun setCapitalizationMode(mode: CapitalizationMode) {
        dataStore.edit { it[Keys.CAPITALIZATION_MODE] = mode.name }
    }

    suspend fun setDefaultTone(tone: StyleTone) {
        dataStore.edit { it[Keys.DEFAULT_TONE] = tone.name }
    }

    suspend fun setPreferBluetoothMic(enabled: Boolean) {
        dataStore.edit { it[Keys.PREFER_BLUETOOTH_MIC] = enabled }
    }

    suspend fun exportVocabularyJson(): String {
        val current = currentSettings()
        return VocabularyBackupCodec.encode(
            VocabularyBackup(
                dictionary = current.dictionary,
                snippets = current.snippets,
                appStyles = current.appStyles,
            ),
        )
    }

    suspend fun importVocabularyJson(rawJson: String): VocabularyBackup {
        val parsed = VocabularyBackupCodec.decode(rawJson)
        val current = currentSettings()
        val mergedDict = (current.dictionary + parsed.dictionary)
            .distinctBy { it.spoken.trim().lowercase() }
        val mergedSnippets = (current.snippets + parsed.snippets)
            .distinctBy { it.trigger.trim().lowercase() }
        val mergedStyles = if (parsed.appStyles.isNotEmpty()) {
            val byPkg = current.appStyles.associateBy { it.packageName }.toMutableMap()
            parsed.appStyles.forEach { byPkg[it.packageName] = it }
            byPkg.values.toList()
        } else {
            current.appStyles
        }
        saveDictionary(mergedDict)
        saveSnippets(mergedSnippets)
        saveAppStyles(mergedStyles)
        return parsed
    }

    suspend fun setAutoReturnToPreviousIme(enabled: Boolean) {
        dataStore.edit { it[Keys.AUTO_RETURN_IME] = enabled }
    }

    suspend fun setAutoStartListening(enabled: Boolean) {
        dataStore.edit { it[Keys.AUTO_START_LISTENING] = enabled }
    }

    suspend fun setHapticFeedback(enabled: Boolean) {
        dataStore.edit { it[Keys.HAPTIC_FEEDBACK] = enabled }
    }

    suspend fun setHandsFreeAutoStop(enabled: Boolean) {
        dataStore.edit { it[Keys.HANDS_FREE_AUTO_STOP] = enabled }
    }

    suspend fun setVadSilenceMs(ms: Int) {
        dataStore.edit { it[Keys.VAD_SILENCE_MS] = ms.coerceIn(500, 3000) }
    }

    suspend fun setRemoveFillers(enabled: Boolean) {
        dataStore.edit { it[Keys.REMOVE_FILLERS] = enabled }
    }

    suspend fun setSmartPunctuation(enabled: Boolean) {
        dataStore.edit { it[Keys.SMART_PUNCTUATION] = enabled }
    }

    suspend fun registerAsrModel(model: InstalledAsrModel, activate: Boolean = true) {
        dataStore.edit { prefs ->
            val existing = decodeList<InstalledAsrModel>(prefs[Keys.INSTALLED_ASR_JSON])
                .filterNot { it.id == model.id }
            prefs[Keys.INSTALLED_ASR_JSON] = json.encodeToString(existing + model)
            if (activate) prefs[Keys.ACTIVE_ASR_ID] = model.id
        }
    }

    suspend fun removeAsrModel(modelId: String) {
        if (modelId == SottoSettings.BUNDLED_MOONSHINE_ID) return
        val current = currentSettings()
        val target = current.installedAsrModels.firstOrNull { it.id == modelId }
        if (target != null && !target.isBundled) {
            File(target.path).deleteRecursively()
        }
        dataStore.edit { prefs ->
            val updated = decodeList<InstalledAsrModel>(prefs[Keys.INSTALLED_ASR_JSON])
                .filterNot { it.id == modelId }
            prefs[Keys.INSTALLED_ASR_JSON] = json.encodeToString(updated)
            if (prefs[Keys.ACTIVE_ASR_ID] == modelId) {
                prefs[Keys.ACTIVE_ASR_ID] = SottoSettings.BUNDLED_MOONSHINE_ID
            }
        }
    }

    suspend fun registerLlmModel(model: InstalledLlmModel, activate: Boolean = true) {
        dataStore.edit { prefs ->
            val existing = decodeList<InstalledLlmModel>(prefs[Keys.INSTALLED_LLM_JSON])
                .filterNot { it.id == model.id }
            prefs[Keys.INSTALLED_LLM_JSON] = json.encodeToString(existing + model)
            if (activate) {
                prefs[Keys.ACTIVE_LLM_ID] = model.id
            }
        }
    }

    suspend fun removeLlmModel(modelId: String) {
        val current = currentSettings()
        val target = current.installedLlmModels.firstOrNull { it.id == modelId }
        if (target != null) {
            File(target.filePath).delete()
        }
        dataStore.edit { prefs ->
            val updated = decodeList<InstalledLlmModel>(prefs[Keys.INSTALLED_LLM_JSON])
                .filterNot { it.id == modelId }
            prefs[Keys.INSTALLED_LLM_JSON] = json.encodeToString(updated)
            if (prefs[Keys.ACTIVE_LLM_ID] == modelId) {
                prefs.remove(Keys.ACTIVE_LLM_ID)
                prefs[Keys.CLEANUP_MODE] = CleanupMode.FAST.name
            }
        }
    }

    suspend fun saveDictionary(entries: List<DictionaryEntry>) {
        val cleaned = entries
            .map { DictionaryEntry(it.spoken.trim(), it.replacement.trim()) }
            .filter { it.spoken.isNotEmpty() && it.replacement.isNotEmpty() }
            .distinctBy { it.spoken.lowercase() }
        dataStore.edit { it[Keys.DICTIONARY_JSON] = json.encodeToString(cleaned) }
    }

    suspend fun saveSnippets(snippets: List<VoiceSnippet>) {
        val cleaned = snippets
            .map { VoiceSnippet(it.trigger.trim(), it.expansion.trim()) }
            .filter { it.trigger.isNotEmpty() && it.expansion.isNotEmpty() }
            .distinctBy { it.trigger.lowercase() }
        dataStore.edit { it[Keys.SNIPPETS_JSON] = json.encodeToString(cleaned) }
    }

    suspend fun saveAppStyles(rules: List<AppStyleRule>) {
        val cleaned = rules
            .filter { it.packageName.isNotBlank() }
            .distinctBy { it.packageName }
        dataStore.edit { it[Keys.APP_STYLES_JSON] = json.encodeToString(cleaned) }
    }

    private inline fun <reified T> decodeList(raw: String?): List<T> {
        if (raw.isNullOrBlank()) return emptyList()
        return runCatching { json.decodeFromString<List<T>>(raw) }.getOrDefault(emptyList())
    }
}
