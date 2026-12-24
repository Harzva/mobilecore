package ai.mobilecore.ui

/**
 * User-facing lifecycle for a local model. Downloading and loading are deliberately separate:
 * a file on disk is not advertised as an active runtime model until the runtime confirms it.
 */
enum class ModelLifecyclePhase {
    NOT_DOWNLOADED,
    DOWNLOADING,
    PAUSED,
    DOWNLOADED,
    LOADING,
    LOADED,
    DOWNLOAD_FAILED,
    LOAD_FAILED,
}

enum class ModelLifecycleTone {
    NEUTRAL,
    PROGRESS,
    READY,
    ACTIVE,
    WARNING,
    ERROR,
}

data class ModelLifecycleUiModel(
    val phase: ModelLifecyclePhase,
    val statusLabel: String,
    val supportingText: String,
    val actionLabel: String,
    val actionEnabled: Boolean,
    val tone: ModelLifecycleTone,
    val isDefault: Boolean = false,
)

object ModelLifecyclePresenter {
    fun present(
        downloaded: Boolean,
        active: Boolean,
        loading: Boolean,
        downloadStatus: String? = null,
        loadFailed: Boolean = false,
        progressPercent: Int = 0,
        isDefault: Boolean = false,
    ): ModelLifecycleUiModel {
        val normalizedDownloadStatus = downloadStatus?.lowercase()
        val phase = when {
            active && downloaded -> ModelLifecyclePhase.LOADED
            loading && downloaded -> ModelLifecyclePhase.LOADING
            loadFailed && downloaded -> ModelLifecyclePhase.LOAD_FAILED
            normalizedDownloadStatus == "downloading" -> ModelLifecyclePhase.DOWNLOADING
            normalizedDownloadStatus == "paused" -> ModelLifecyclePhase.PAUSED
            normalizedDownloadStatus in setOf("failed", "cancelled") -> ModelLifecyclePhase.DOWNLOAD_FAILED
            downloaded -> ModelLifecyclePhase.DOWNLOADED
            else -> ModelLifecyclePhase.NOT_DOWNLOADED
        }
        return when (phase) {
            ModelLifecyclePhase.NOT_DOWNLOADED -> ModelLifecycleUiModel(
                phase, "未下载", "模型文件尚未保存在本机", "下载", true, ModelLifecycleTone.NEUTRAL, isDefault,
            )
            ModelLifecyclePhase.DOWNLOADING -> ModelLifecycleUiModel(
                phase,
                "下载中 ${progressPercent.coerceIn(0, 100)}%",
                "正在写入应用模型库",
                "暂停",
                true,
                ModelLifecycleTone.PROGRESS,
                isDefault,
            )
            ModelLifecyclePhase.PAUSED -> ModelLifecycleUiModel(
                phase, "已暂停", "下载进度已保留", "继续", true, ModelLifecycleTone.WARNING, isDefault,
            )
            ModelLifecyclePhase.DOWNLOADED -> ModelLifecycleUiModel(
                phase, "已下载", "文件已在本机，尚未加载到内存", "加载", true, ModelLifecycleTone.READY, isDefault,
            )
            ModelLifecyclePhase.LOADING -> ModelLifecycleUiModel(
                phase, "加载中", "运行时正在校验并映射模型", "加载中", false, ModelLifecycleTone.PROGRESS, isDefault,
            )
            ModelLifecyclePhase.LOADED -> ModelLifecycleUiModel(
                phase, "已加载", "模型正在本机运行时中使用", "使用中", false, ModelLifecycleTone.ACTIVE, isDefault,
            )
            ModelLifecyclePhase.DOWNLOAD_FAILED -> ModelLifecycleUiModel(
                phase, "下载失败", "未获得完整模型文件", "重新下载", true, ModelLifecycleTone.ERROR, isDefault,
            )
            ModelLifecyclePhase.LOAD_FAILED -> ModelLifecycleUiModel(
                phase, "加载失败", "文件已下载，但运行时未能加载", "重试加载", true, ModelLifecycleTone.ERROR, isDefault,
            )
        }
    }
}

data class ModelDeleteDialogUi(
    val allowed: Boolean,
    val title: String,
    val message: String,
    val confirmLabel: String,
    val cancelLabel: String,
    val reclaimableBytes: Long,
    val requiresUnloadFirst: Boolean,
)

object ModelDeleteDialogPresenter {
    fun present(
        modelName: String,
        sizeBytes: Long,
        isLoaded: Boolean,
        isDefault: Boolean = false,
        pathAllowed: Boolean = true,
    ): ModelDeleteDialogUi {
        val safeBytes = sizeBytes.coerceAtLeast(0L)
        val sizeText = formatReclaimableSize(safeBytes)
        if (!pathAllowed) {
            return ModelDeleteDialogUi(
                allowed = false,
                title = "无法删除模型",
                message = "文件路径超出应用模型目录允许范围，已拒绝删除。",
                confirmLabel = "知道了",
                cancelLabel = "关闭",
                reclaimableBytes = 0L,
                requiresUnloadFirst = false,
            )
        }
        if (isLoaded) {
            return ModelDeleteDialogUi(
                allowed = false,
                title = "请先卸载模型",
                message = "「$modelName」当前正在运行时中使用（约 $sizeText）。为避免推理异常，请先卸载后再删除。",
                confirmLabel = "先去卸载",
                cancelLabel = "取消",
                reclaimableBytes = safeBytes,
                requiresUnloadFirst = true,
            )
        }
        val defaultNote = if (isDefault) "\n删除后将清除默认模型偏好。" else ""
        return ModelDeleteDialogUi(
            allowed = true,
            title = "确认删除模型？",
            message = "将从本机私有模型目录删除「$modelName」，预计释放 $sizeText。$defaultNote",
            confirmLabel = "确认删除",
            cancelLabel = "取消",
            reclaimableBytes = safeBytes,
            requiresUnloadFirst = false,
        )
    }

    fun formatReclaimableSize(bytes: Long): String {
        if (bytes <= 0L) return "0 MB"
        val mb = bytes / (1024.0 * 1024.0)
        return if (mb >= 1024.0) "%.2f GB".format(java.util.Locale.US, mb / 1024.0) else "%.1f MB".format(java.util.Locale.US, mb)
    }
}
