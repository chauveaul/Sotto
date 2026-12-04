package dev.chauveau.sotto.storage

import org.junit.Assert.assertEquals
import org.junit.Test

class VocabularyBackupCodecTest {
    @Test
    fun roundTripsDictionarySnippetsAndAppStyles() {
        val original = VocabularyBackup(
            dictionary = listOf(DictionaryEntry("vibe rpc", "vibe-rpc")),
            snippets = listOf(VoiceSnippet("my email", "lucas@chauveau.dev")),
            appStyles = listOf(AppStyleRule("org.thoughtcrime.securesms", "Signal", StyleTone.CASUAL)),
        )
        val encoded = VocabularyBackupCodec.encode(original)
        val decoded = VocabularyBackupCodec.decode(encoded)
        assertEquals(original, decoded)
    }
}
