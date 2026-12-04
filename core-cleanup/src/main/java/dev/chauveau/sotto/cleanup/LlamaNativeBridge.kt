package dev.chauveau.sotto.cleanup

/**
 * Thin JNI wrapper around libsotto_llama.so (compiled against third_party/llama.cpp).
 */
object LlamaNativeBridge {
    @Volatile
    private var libraryLoaded = false

    fun ensureLibraryLoaded(): Boolean {
        if (libraryLoaded) return true
        return synchronized(this) {
            if (!libraryLoaded) {
                libraryLoaded = runCatching {
                    System.loadLibrary("sotto_llama")
                    true
                }.getOrDefault(false)
            }
            libraryLoaded
        }
    }

    fun isAvailable(): Boolean = ensureLibraryLoaded() && nativeIsCompiledWithLlama()

    external fun nativeIsCompiledWithLlama(): Boolean
    external fun nativeLoadModel(modelPath: String, nThreads: Int): Boolean
    external fun nativeUnloadModel()
    external fun nativeRewrite(
        systemPrompt: String,
        userText: String,
        maxTokens: Int,
        timeoutMs: Long,
    ): String?
}
