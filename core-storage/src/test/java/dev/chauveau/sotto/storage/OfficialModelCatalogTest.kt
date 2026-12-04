package dev.chauveau.sotto.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OfficialModelCatalogTest {
    private val trustedPrefixes = listOf(
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/",
        "https://huggingface.co/Qwen/",
        "https://huggingface.co/ggml-org/",
    )

    @Test
    fun allEntriesUseTrustedOfficialUpstreamUrlsAndValidSha256() {
        val hexRegex = Regex("^[0-9a-f]{64}$")
        val ids = mutableSetOf<String>()
        for (spec in OfficialModelCatalog.all) {
            assertTrue("Duplicate catalog ID: ${spec.id}", ids.add(spec.id))
            assertTrue(
                "Untrusted URL for ${spec.id}: ${spec.downloadUrl}",
                trustedPrefixes.any { spec.downloadUrl.startsWith(it) },
            )
            assertTrue(
                "Invalid SHA-256 for ${spec.id}: ${spec.sha256}",
                hexRegex.matches(spec.sha256),
            )
            assertEquals(spec, OfficialModelCatalog.findBySha256(spec.sha256.uppercase()))
            assertNotNull(OfficialModelCatalog.findById(spec.id))
        }
    }
}
