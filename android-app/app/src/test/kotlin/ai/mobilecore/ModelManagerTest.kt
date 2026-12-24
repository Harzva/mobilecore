package ai.mobilecore

import ai.mobilecore.runtime.ChatMessage
import ai.mobilecore.runtime.ChatOptions
import ai.mobilecore.runtime.ChatResult
import ai.mobilecore.runtime.ChatToken
import ai.mobilecore.runtime.BackendInfo
import ai.mobilecore.runtime.InMemoryDefaultModelStore
import ai.mobilecore.runtime.LoadOptions
import ai.mobilecore.runtime.LoadResult
import ai.mobilecore.runtime.ModelManager
import ai.mobilecore.runtime.RuntimeBackend
import ai.mobilecore.runtime.RuntimeMetrics
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

class ModelManagerTest {
    private lateinit var rootDir: File
    private lateinit var internalDir: File
    private lateinit var externalDir: File
    private lateinit var outsideDir: File

    @Before
    fun setUp() {
        rootDir = Files.createTempDirectory("mobilecore-model-manager-test").toFile()
        internalDir = File(rootDir, "internal").apply { mkdirs() }
        externalDir = File(rootDir, "external").apply { mkdirs() }
        outsideDir = File(rootDir, "outside").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        rootDir.deleteRecursively()
    }

    @Test
    fun `default model persists across manager instances and falls back if removed`() {
        val modelA = writeDummyGguf(internalDir, "alpha.gguf", 64)
        val modelB = writeDummyGguf(externalDir, "beta.gguf", 128)
        val store = InMemoryDefaultModelStore()
        val backend = FakeRuntimeBackend()

        val first = ModelManager(backend, internalDir, externalDir, store)
        assertTrue(first.setDefaultModelId("beta"))
        assertEquals("beta", first.defaultModelId())
        assertTrue(first.isDefaultModel("beta"))
        assertFalse(first.isDefaultModel("alpha"))

        // Recreate manager with the same store to simulate app restart
        val second = ModelManager(backend, internalDir, externalDir, store)
        assertEquals("beta", second.defaultModelId())

        // Removing the persisted default falls back cleanly to remaining model
        modelB.delete()
        assertEquals("alpha", second.defaultModelId())
        assertTrue(modelA.exists())
    }

    @Test
    fun `setDefaultModelId rejects unsafe ids and missing models`() {
        writeDummyGguf(internalDir, "alpha.gguf", 64)
        val store = InMemoryDefaultModelStore()
        val manager = ModelManager(FakeRuntimeBackend(), internalDir, externalDir, store)

        assertFalse(manager.setDefaultModelId(""))
        assertFalse(manager.setDefaultModelId("../alpha"))
        assertFalse(manager.setDefaultModelId("a/b"))
        assertFalse(manager.setDefaultModelId("a\\b"))
        assertFalse(manager.setDefaultModelId("does-not-exist"))
        assertNull(store.getDefaultModelId())
        assertEquals("alpha", manager.defaultModelId())
    }

    @Test
    fun `switchToModel loads and updates default only when load succeeds`() {
        writeDummyGguf(internalDir, "alpha.gguf", 64)
        writeDummyGguf(externalDir, "beta.gguf", 128)
        val store = InMemoryDefaultModelStore()
        val backend = FakeRuntimeBackend(shouldFailLoad = true)
        val manager = ModelManager(backend, internalDir, externalDir, store)

        val failed = manager.switchToModel("beta", setAsDefault = true)
        assertFalse(failed.ok)
        assertNull(store.getDefaultModelId())

        backend.shouldFailLoad = false
        val succeeded = manager.switchToModel("beta", setAsDefault = true)
        assertTrue(succeeded.ok)
        assertEquals("beta", store.getDefaultModelId())
        assertEquals("beta", manager.activeModel()?.id)
    }

    @Test
    fun `safe delete refuses loaded model until unloaded and clears default`() {
        val modelA = writeDummyGguf(internalDir, "alpha.gguf", 1024)
        val store = InMemoryDefaultModelStore()
        val backend = FakeRuntimeBackend()
        val manager = ModelManager(backend, internalDir, externalDir, store)

        assertTrue(manager.switchToModel("alpha", setAsDefault = true).ok)

        val blocked = manager.deleteModelFile(modelA)
        assertFalse(blocked.ok)
        assertEquals("model_loaded", blocked.code)
        assertTrue(modelA.exists())
        assertEquals("alpha", store.getDefaultModelId())

        assertTrue(manager.unloadModel())
        val deleted = manager.deleteModelFile(modelA)
        assertTrue(deleted.ok)
        assertEquals("deleted", deleted.code)
        assertEquals(1024L, deleted.reclaimedBytes)
        assertFalse(modelA.exists())
        assertNull(store.getDefaultModelId())
    }

    @Test
    fun `safe delete rejects path traversal outside root and non gguf files`() {
        val outsideGguf = writeDummyGguf(outsideDir, "secret.gguf", 256)
        val nonGguf = File(internalDir, "notes.txt").apply { writeText("hello") }
        val manager = ModelManager(FakeRuntimeBackend(), internalDir, externalDir)

        val traversal = manager.deleteModelFile(File(internalDir, "../outside/secret.gguf"))
        assertFalse(traversal.ok)
        assertEquals("path_outside_root", traversal.code)
        assertTrue(outsideGguf.exists())

        val directOutside = manager.deleteModelFile(outsideGguf)
        assertFalse(directOutside.ok)
        assertEquals("path_outside_root", directOutside.code)
        assertTrue(outsideGguf.exists())

        val wrongExt = manager.deleteModelFile(nonGguf)
        assertFalse(wrongExt.ok)
        assertEquals("invalid_model", wrongExt.code)
        assertTrue(nonGguf.exists())

        val badId = manager.deleteModelById("../outside/secret")
        assertFalse(badId.ok)
        assertEquals("invalid_model_id", badId.code)
    }

    private fun writeDummyGguf(dir: File, name: String, size: Int): File {
        return File(dir, name).apply {
            writeBytes(ByteArray(size) { 0x42 })
        }
    }

    private class FakeRuntimeBackend(
        var shouldFailLoad: Boolean = false,
    ) : RuntimeBackend {
        private var loadedPath: String? = null

        override fun backendInfo(): BackendInfo = BackendInfo(
            id = "fake",
            platform = "jvm",
            engine = "fake",
            modelFormats = listOf("gguf"),
            acceleration = listOf("cpu"),
            status = "ready",
        )

        override fun loadModel(modelPath: String, options: LoadOptions): LoadResult {
            if (shouldFailLoad) {
                return LoadResult(ok = false, modelId = "failed", loadTimeMs = 1L, memoryUsedMb = 0L)
            }
            loadedPath = File(modelPath).canonicalPath
            return LoadResult(ok = true, modelId = File(modelPath).nameWithoutExtension, loadTimeMs = 5L, memoryUsedMb = 12L)
        }

        override fun unloadModel(): Boolean {
            loadedPath = null
            return true
        }

        override fun isModelLoaded(): Boolean = loadedPath != null

        override fun activeModelPath(): String? = loadedPath

        override fun chat(messages: List<ChatMessage>, options: ChatOptions): ChatResult =
            ChatResult(model = options.model, message = "ok")

        override fun streamChat(messages: List<ChatMessage>, options: ChatOptions): Sequence<ChatToken> =
            emptySequence()

        override fun metrics(): RuntimeMetrics = RuntimeMetrics(activeModel = loadedPath, backend = "fake")
    }
}
