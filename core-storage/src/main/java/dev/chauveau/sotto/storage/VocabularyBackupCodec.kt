package dev.chauveau.sotto.storage

import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

object VocabularyBackupCodec {
    private val json = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    fun encode(backup: VocabularyBackup): String = json.encodeToString(backup)

    fun decode(raw: String): VocabularyBackup = json.decodeFromString(raw)
}
