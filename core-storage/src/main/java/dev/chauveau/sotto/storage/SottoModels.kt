package dev.chauveau.sotto.storage

import kotlinx.serialization.Serializable

@Serializable
enum class CleanupMode {
    FAST,
    SMART,
}

@Serializable
enum class StyleTone {
    NATURAL,
    CASUAL,
    FORMAL,
}

@Serializable
enum class ThemePreference {
    SYSTEM,
    DARK,
    LIGHT,
}

@Serializable
enum class CapitalizationMode {
    AUTO,
    LOWERCASE,
    PRESERVE,
}

@Serializable
enum class AsrModelKind {
    MOONSHINE_V2,
    MOONSHINE_V1,
    PARAKEET_TDT,
}

@Serializable
data class InstalledAsrModel(
    val id: String,
    val displayName: String,
    val kind: AsrModelKind,
    val isBundled: Boolean,
    val path: String,
    val sizeBytes: Long,
    val sha256: String = "",
    val catalogId: String? = null,
    val verifiedSha256: Boolean = false,
)

@Serializable
data class InstalledLlmModel(
    val id: String,
    val displayName: String,
    val filePath: String,
    val sizeBytes: Long,
    val sha256: String = "",
    val catalogId: String? = null,
    val verifiedSha256: Boolean = false,
)

@Serializable
data class DictionaryEntry(
    val spoken: String,
    val replacement: String,
)

@Serializable
data class VoiceSnippet(
    val trigger: String,
    val expansion: String,
)

@Serializable
data class AppStyleRule(
    val packageName: String,
    val label: String,
    val tone: StyleTone,
)

@Serializable
data class VocabularyBackup(
    val version: Int = 1,
    val dictionary: List<DictionaryEntry> = emptyList(),
    val snippets: List<VoiceSnippet> = emptyList(),
    val appStyles: List<AppStyleRule> = emptyList(),
)

@Serializable
data class SottoSettings(
    val activeAsrModelId: String = BUNDLED_MOONSHINE_ID,
    val activeLlmModelId: String? = null,
    val cleanupMode: CleanupMode = CleanupMode.FAST,
    val themePreference: ThemePreference = ThemePreference.DARK,
    val capitalizationMode: CapitalizationMode = CapitalizationMode.AUTO,
    val defaultTone: StyleTone = StyleTone.NATURAL,
    val preferBluetoothMic: Boolean = true,
    val autoReturnToPreviousIme: Boolean = false,
    val autoStartListening: Boolean = false,
    val hapticFeedback: Boolean = true,
    val handsFreeAutoStop: Boolean = true,
    val vadSilenceMs: Int = 1100,
    val removeFillers: Boolean = true,
    val smartPunctuation: Boolean = true,
    val installedAsrModels: List<InstalledAsrModel> = listOf(BUNDLED_MOONSHINE_MODEL),
    val installedLlmModels: List<InstalledLlmModel> = emptyList(),
    val dictionary: List<DictionaryEntry> = DEFAULT_DICTIONARY,
    val snippets: List<VoiceSnippet> = emptyList(),
    val appStyles: List<AppStyleRule> = DEFAULT_APP_STYLES,
) {
    fun activeAsrModel(): InstalledAsrModel =
        installedAsrModels.firstOrNull { it.id == activeAsrModelId }
            ?: installedAsrModels.firstOrNull()
            ?: BUNDLED_MOONSHINE_MODEL

    fun activeLlmModel(): InstalledLlmModel? =
        activeLlmModelId?.let { id -> installedLlmModels.firstOrNull { it.id == id } }

    fun toneForPackage(packageName: String?): StyleTone {
        if (packageName.isNullOrBlank()) return defaultTone
        return appStyles.firstOrNull { it.packageName == packageName }?.tone ?: defaultTone
    }

    companion object {
        const val BUNDLED_MOONSHINE_ID = "bundled-moonshine-v2-tiny-en"
        const val BUNDLED_MOONSHINE_ASSET_DIR =
            "models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27"
        const val BUNDLED_SILERO_VAD_ASSET = "models/silero_vad_v5.onnx"

        val BUNDLED_MOONSHINE_MODEL = InstalledAsrModel(
            id = BUNDLED_MOONSHINE_ID,
            displayName = "Moonshine v2 Tiny EN (Bundled)",
            kind = AsrModelKind.MOONSHINE_V2,
            isBundled = true,
            path = BUNDLED_MOONSHINE_ASSET_DIR,
            sizeBytes = 44_000_000L,
        )

        val DEFAULT_DICTIONARY = listOf(
            DictionaryEntry("graphene os", "GrapheneOS"),
            DictionaryEntry("sotto", "Sotto"),
        )

        val DEFAULT_APP_STYLES = listOf(
            AppStyleRule("org.thoughtcrime.securesms", "Signal", StyleTone.CASUAL),
            AppStyleRule("im.molly.app", "Molly", StyleTone.CASUAL),
            AppStyleRule("io.element.android.x", "Element X", StyleTone.CASUAL),
            AppStyleRule("com.fsck.k9", "Thunderbird / K-9", StyleTone.FORMAL),
            AppStyleRule("ch.protonmail.android", "Proton Mail", StyleTone.FORMAL),
        )
    }
}
