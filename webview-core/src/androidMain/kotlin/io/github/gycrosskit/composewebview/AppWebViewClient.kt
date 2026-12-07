package io.github.gycrosskit.composewebview

import android.graphics.Bitmap
import android.net.http.SslError
import android.os.Build
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient

/**
 * 统一处理主帧级 WebView 生命周期和错误的 Client。
 *
 * 子资源失败不会覆盖整页内容；主帧网络、HTTP、SSL 和渲染进程错误通过
 * [Listener.onPageLoadFailed] 汇总。一次导航最多派发一次失败，避免多个系统回调重复刷新 UI。
 * UI 线程创建和接收原生回调；所属实例释放后不复用。
 * @property listener 当前原生实例的状态回调，继承实现应继续转发该合同。
 * @param isOwner 回执发生时复核当前 owner；默认仍拒绝已释放实例。
 */
open class AppWebViewClient(
    protected val listener: Listener,
    private val isOwner: (WebView) -> Boolean = { it.isActiveAppWebView() },
) : WebViewClient() {

    /** 接收主帧加载状态；实现方不应在回调中直接持有 WebView。 */
    interface Listener {
        /** 新的主帧导航开始。 */
        fun onPageLoadStarted(url: String?) {}

        /** 主帧成功结束且本次导航没有已记录错误。 */
        fun onPageLoadFinished(url: String?) {}

        /** Chromium 已提交首个可绘制主文档；同一实例只由状态层消费第一次。 */
        fun onPageCommitVisible(url: String?) {}


        /** 主帧加载失败，错误已转换为平台无关的页面模型。 */
        fun onPageLoadFailed(error: WebViewLoadError)
    }

    /** 只观察首内容来源，不改变已有 Listener ABI；true 表示实际内核 commit 回调。 */
    var onContentDiagnostic: ((String?, Boolean) -> Unit)? = null

    /** 系统可能先报告错误再回调 onPageFinished，因此暂存到本轮主框架导航结束。 */
    private var pendingError: WebViewLoadError? = null
    private var pendingHttpError: WebViewLoadError? = null
    private var startedUrl: String? = null
    private var callbackOwner: WebView? = null
    private val rejectedCertificates = linkedMapOf<String, WebViewLoadError>()
    /** SSL、渲染进程和结束回调可能报告同一失败，只允许向状态层派发一次。 */
    private var failureDispatched = false
    /** 极少数旧内核不回调 commit visible，完成时需要补发一次首屏可见。 */
    private var commitVisibleDispatched = false

    override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
        if (!view.isActiveAppWebView() || !isOwner(view)) {
            WebViewDiagnostics.ignoredCallback(view, "client-page-start")
            return
        }
        callbackOwner = view
        rejectedCertificates.keys.retainAll { it == url }
        startedUrl = url
        // Chromium 可先交付响应错误，再通知同一主文档开始。
        pendingError = pendingHttpError?.takeIf { it.url == url }
        pendingHttpError = null
        failureDispatched = false
        commitVisibleDispatched = false
        WebViewDiagnostics.pageStarted(view, url)
        listener.onPageLoadStarted(url)
        super.onPageStarted(view, url, favicon)
    }

    override fun onPageFinished(view: WebView, url: String?) {
        if (!view.isActiveAppWebView() || !isOwner(view)) {
            WebViewDiagnostics.ignoredCallback(view, "client-page-finish")
            return
        }
        rejectedCertificates.remove(url)
        if (startedUrl == url) startedUrl = null
        val httpError = pendingHttpError?.takeIf { it.url == url }
        if (httpError != null) pendingHttpError = null
        val error = pendingError ?: httpError
        if (error != null) {
            pendingError = error
            dispatchFailure(error)
        } else {
            dispatchCommitVisible(view, url, false)
            WebViewDiagnostics.pageFinished(view, url)
            listener.onPageLoadFinished(url)
        }
        super.onPageFinished(view, url)
    }

    override fun onPageCommitVisible(view: WebView, url: String?) {
        if (!view.isActiveAppWebView() || !isOwner(view)) {
            WebViewDiagnostics.ignoredCallback(view, "client-page-commit-visible")
            return
        }
        dispatchCommitVisible(view, url)
        super.onPageCommitVisible(view, url)
    }

    override fun onReceivedError(
        view: WebView,
        request: WebResourceRequest,
        error: WebResourceError,
    ) {
        if (!view.isActiveAppWebView() || !isOwner(view)) return
        WebViewErrorHelper.fromResourceError(request, error)?.let { loadError ->
            val certificate = rejectedCertificates.remove(loadError.url)
            // Chromium 把已由 SSL 回调处理的证书错误映射为 0；其他失败仍以资源回调为准。
            val failure = if (loadError.errorCode == 0) certificate ?: loadError else loadError
            pendingError = failure
            WebViewDiagnostics.loadFailure(view, failure)
        }
        super.onReceivedError(view, request, error)
    }

    override fun onReceivedHttpError(
        view: WebView,
        request: WebResourceRequest,
        errorResponse: WebResourceResponse,
    ) {
        if (!view.isActiveAppWebView() || !isOwner(view)) return
        WebViewErrorHelper.fromHttpError(request, errorResponse)?.let {
            // 已开始的文档使用同代次错误槽，避免中断后同 URL 的下一轮继承旧 HTTP 错误。
            if (it.url == startedUrl) pendingError = it else pendingHttpError = it
            WebViewDiagnostics.loadFailure(view, it)
        }
        super.onReceivedHttpError(view, request, errorResponse)
    }

    protected open val verifyServerCertificate: Boolean get() = true

    override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
        val active = view.isActiveAppWebView() && isOwner(view)
        if (active && !verifyServerCertificate) {
            handler.proceed()
            return
        }
        if (active) {
            // SSL 回调可能早于 PageStarted，也可能来自子资源。等待有主帧信息的失败回调确认。
            error.url?.takeIf(String::isNotBlank)?.let { url ->
                if (url !in rejectedCertificates && rejectedCertificates.size == 8) {
                    rejectedCertificates.remove(rejectedCertificates.keys.first())
                }
                rejectedCertificates[url] = WebViewErrorHelper.fromSslError(url, error.primaryError)
            }
        }
        handler.cancel()
        if (view.isActiveAppWebView() && isOwner(view)) super.onReceivedSslError(view, handler, error)
    }

    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        if (!view.isActiveAppWebView() || !isOwner(view)) return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val loadError = WebViewErrorHelper.fromRenderProcessGone(detail.didCrash())
            pendingError = loadError
            WebViewDiagnostics.loadFailure(view, loadError)
            dispatchFailure(loadError)
            return true
        }
        return super.onRenderProcessGone(view, detail)
    }

    /**
     * 主动上报整页失败，例如加载地址由接口返回而接口本身失败。
     * 与系统错误共用单次派发保护，同一轮导航中重复调用只通知一次。
     */
    fun reportFailure(error: WebViewLoadError) {
        callbackOwner?.let { if (!it.isActiveAppWebView() || !isOwner(it)) return }
        pendingError = error
        dispatchFailure(error)
    }

    /** 保证一次主框架导航最多产生一个整页错误状态。 */
    private fun dispatchFailure(error: WebViewLoadError) {
        if (failureDispatched) return
        failureDispatched = true
        listener.onPageLoadFailed(error)
    }

    private fun dispatchCommitVisible(view: WebView, url: String?, nativeCallback: Boolean = true) {
        if (commitVisibleDispatched) return
        commitVisibleDispatched = true
        WebViewDiagnostics.firstContentVisible(view, url)
        listener.onPageCommitVisible(url)
        runCatching { onContentDiagnostic?.invoke(url, nativeCallback) }
    }
}
