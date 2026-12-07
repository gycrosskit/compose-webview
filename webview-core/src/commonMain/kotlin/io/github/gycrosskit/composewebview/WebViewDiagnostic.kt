package io.github.gycrosskit.composewebview

/** 仅由显式订阅的新 Renderer 接收；不包含 URL、正文、headers 或原生错误文本。 */
data class WebViewDiagnostic(
    val instanceId: String,
    val action: WebViewDiagnosticAction,
    val source: WebViewDiagnosticSource,
    val binding: WebViewDiagnosticBinding,
    val navigationId: String? = null,
    val documentId: String? = null,
    val scheme: String? = null,
    val host: String? = null,
) {
    init {
        for (id in listOfNotNull(instanceId, navigationId, documentId)) {
            require(id.length in 1..64 && id.all { it.isLetterOrDigit() && it.code < 128 || it == '-' })
        }
        require(scheme == null || scheme in setOf("http", "https"))
        require(host == null || host.length in 1..253 && host.all { it in 'a'..'z' || it in '0'..'9' || it == '.' || it == '-' })
        require(binding != WebViewDiagnosticBinding.EXACT || navigationId != null && documentId != null)
    }
}

enum class WebViewDiagnosticAction { LOAD_SUBMITTED, DOCUMENT_STARTED, CONTENT_COMMITTED, DOCUMENT_FINISHED, LOAD_FAILED, POPUP_PARENT_LOAD_SUBMITTED, POPUP_CANCELLED }
enum class WebViewDiagnosticSource { ANDROID_PAGE_STARTED, ANDROID_COMMIT_VISIBLE, ANDROID_FINISH_FALLBACK, ANDROID_PAGE_FINISHED, ANDROID_LOAD_ERROR, ANDROID_POPUP, IOS_LOAD_REQUEST, IOS_LOAD_DATA, IOS_WK_START, IOS_WK_COMMIT, IOS_WK_FINISH, IOS_WK_ERROR, IOS_HTTP_RESPONSE, IOS_POPUP, OHOS_LOAD, OHOS_PAGE_BEGIN, OHOS_PAGE_VISIBLE, OHOS_PAGE_END, OHOS_LOAD_ERROR, OHOS_WINDOW_REJECTED }
enum class WebViewDiagnosticBinding { EXACT, CANDIDATE, UNKNOWN }

/** 一个实际原生实例的有界观察，不用 URL 相等将迟到回调认作当前文档。 */
class WebViewDiagnosticObserver(val instanceId: String) {
    private var navigationId: String? = null
    private var documentId: String? = null
    private var count = 0
    private var window = Long.MIN_VALUE
    private var windowCount = 0

    fun started(navigationId: String, documentId: String) {
        this.navigationId = navigationId
        this.documentId = documentId
    }

    fun observe(action: WebViewDiagnosticAction, source: WebViewDiagnosticSource, nowMillis: Long,
        url: String?, sensitive: Boolean, exact: Boolean = false): WebViewDiagnostic? {
        if (count >= 128) return null
        if (window == Long.MIN_VALUE || nowMillis - window >= 1000 || nowMillis < window) { window = nowMillis; windowCount = 0 }
        if (windowCount >= 8) return null
        count++; windowCount++
        val origin = if (sensitive) null else url?.toHttpOrigin()
        val safeHost = origin?.host?.takeIf { it.length <= 253 && it.all { c -> c in 'a'..'z' || c in '0'..'9' || c == '.' || c == '-' } }
        val related = action in setOf(WebViewDiagnosticAction.DOCUMENT_STARTED, WebViewDiagnosticAction.CONTENT_COMMITTED,
            WebViewDiagnosticAction.DOCUMENT_FINISHED, WebViewDiagnosticAction.LOAD_FAILED)
        return WebViewDiagnostic(instanceId, action, source,
            if (!related || navigationId == null) WebViewDiagnosticBinding.UNKNOWN else if (exact) WebViewDiagnosticBinding.EXACT else WebViewDiagnosticBinding.CANDIDATE,
            navigationId.takeIf { related }, documentId.takeIf { related }, origin?.scheme, safeHost)
    }
}
