package io.github.gycrosskit.composewebview.kuikly

import android.net.Uri
import android.app.Activity
import android.os.Handler
import android.os.Message
import android.os.Looper
import android.view.View
import android.webkit.WebResourceRequest
import android.webkit.WebView
import io.github.gycrosskit.composewebview.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode
import org.robolectric.shadow.api.Shadow

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], shadows = [RecordingWebView::class, LegacyWebViewFeatures::class])
@LooperMode(LooperMode.Mode.PAUSED)
class AndroidPostNavigationNativeTest {
    private val allowed = "https://page.test/form"
    private fun resource(url: String, main: Boolean = true, method: String = "POST", redirect: Boolean = false) = object : WebResourceRequest {
        override fun getUrl() = Uri.parse(url)
        override fun isForMainFrame() = main
        override fun isRedirect() = redirect
        override fun hasGesture() = true
        override fun getMethod() = method
        override fun getRequestHeaders() = emptyMap<String, String>()
    }

    @Test fun `protected user GET is handed off once and does not load into the current owner`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val native = GYWebViewNative(activity)
        activity.setContentView(native)
        val events = mutableListOf<Map<String, Any?>>()
        var hideDuringHandoff = false
        native.setProp("onEvent", { event: Any? ->
            @Suppress("UNCHECKED_CAST") events.add(event as Map<String, Any?>)
            if (hideDuringHandoff && events.last()["type"] == "externalLinkRequested") native.visibility = View.GONE
        })
        val protectedRequest = WebViewRequest(
            WebViewContent.Url(allowed),
            settings = WebViewSettings(supportMultipleWindows = true),
            navigationPolicy = WebViewNavigationPolicy(
                allowedUrls = setOf(allowed),
                userLinkPolicy = WebViewUserLinkPolicy.OPEN_SEPARATELY,
            ),
        )
        native.setProp("request", WebViewWire.encodeRequest(protectedRequest))
        val owner = native.getChildAt(0) as WebView
        val shadow = Shadow.extract<RecordingWebView>(owner)
        val client = shadow.webViewClient
        val outside = "https://external.test/guide"
        assertTrue(client.shouldOverrideUrlLoading(owner, resource(outside, method = "GET", redirect = true)))
        assertEquals("navigation", events.last()["type"])
        events.clear()
        assertTrue(client.shouldOverrideUrlLoading(owner, resource(outside, method = "GET")))
        assertEquals("externalLinkRequested", events.single()["type"])
        events.clear()
        assertTrue(client.shouldOverrideUrlLoading(owner, resource("https://page.test/help", method = "GET")))
        assertEquals("externalLinkRequested", events.single()["type"])
        events.clear()
        fun clickPopup(): WebView {
            val transport = owner.WebViewTransport()
            val message = Message.obtain(Handler(Looper.getMainLooper())).apply { obj = transport }
            assertTrue(shadow.webChromeClient.onCreateWindow(owner, false, true, message))
            val popup = requireNotNull(transport.webView)
            val popupClient = Shadow.extract<RecordingWebView>(popup).webViewClient
            assertTrue(popupClient.shouldOverrideUrlLoading(popup, resource(outside, method = "GET")))
            return popup
        }
        hideDuringHandoff = true
        assertFalse(clickPopup().isActiveAppWebView())
        hideDuringHandoff = false
        native.visibility = View.VISIBLE
        assertEquals("externalLinkRequested", events.single()["type"])
        assertEquals("NEW_WINDOW", events.single()["target"])
        assertEquals(allowed, shadow.lastLoadedUrl)
        native.setProp("request", WebViewWire.encodeRequest(protectedRequest.copy(
            navigationPolicy = protectedRequest.navigationPolicy.copy(
                allowedUrls = emptySet(),
                navigationOrigins = WebViewNavigationOrigins(exactOrigins = setOf(allowed, outside)),
            ),
        )))
        events.clear()
        assertFalse(client.shouldOverrideUrlLoading(owner, resource(outside, method = "GET")))
        assertEquals("navigation", events.single()["type"])
        events.clear()
        clickPopup()
        assertEquals("navigation", events.single()["type"])
        assertEquals(false, events.single()["blocked"])
        assertEquals(outside, shadow.lastLoadedUrl)
        native.onDestroy()
        activity.finish()
    }

    @Test fun `popup cannot bypass explicit navigation origins even when callback allows`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val parent = WebView(activity)
        activity.setContentView(parent)
        var request = WebViewRequest(WebViewContent.Url(allowed), navigationPolicy = WebViewNavigationPolicy(
            allowNewWindows = true, navigationOrigins = WebViewNavigationOrigins(exactOrigins = setOf("https://page.test"))))
        var changePolicy = false
        val router = AndroidPopupRouter({ request }) {
            if (changePolicy) request = request.copy(navigationPolicy = request.navigationPolicy.copy(navigationOrigins = WebViewNavigationOrigins()))
            WebViewNavigationDecision.ALLOW
        }
        fun route(url: String) {
            val transport = parent.WebViewTransport()
            assertTrue(router.createWindow(parent, true, Message.obtain(Handler(Looper.getMainLooper())).apply { obj = transport }))
            val popup = requireNotNull(transport.webView)
            Shadow.extract<RecordingWebView>(popup).webViewClient.shouldOverrideUrlLoading(popup, resource(url, method = "GET"))
        }
        route("https://evil.test/")
        assertNull(shadowOf(parent).lastLoadedUrl)
        changePolicy = true
        route(allowed)
        assertNull(shadowOf(parent).lastLoadedUrl)
        changePolicy = false
        request = request.copy(navigationPolicy = request.navigationPolicy.copy(navigationOrigins = WebViewNavigationOrigins(exactOrigins = setOf("https://page.test"))))
        route(allowed)
        assertEquals(allowed, shadowOf(parent).lastLoadedUrl)
        router.release()
        activity.finish()
    }

    @Test fun `Kuikly uses latest policy for POST and drops replaced owner notifications`() {
        val native = GYWebViewNative(RuntimeEnvironment.getApplication())
        val events = mutableListOf<Map<String, Any?>>()
        native.setProp("onEvent", { event: Any? ->
            assertEquals(Looper.getMainLooper(), Looper.myLooper())
            @Suppress("UNCHECKED_CAST") events.add(event as Map<String, Any?>)
        })
        val request = WebViewRequest(WebViewContent.Url(allowed))
        native.setProp("request", WebViewWire.encodeRequest(request))
        val owner = native.getChildAt(0) as WebView
        val client = Shadow.extract<RecordingWebView>(owner).webViewClient
        assertNull(client.shouldInterceptRequest(owner, resource(allowed)))
        val restricted = request.copy(navigationPolicy = WebViewNavigationPolicy(allowedUrls = setOf(allowed)))
        native.setProp("request", WebViewWire.encodeRequest(restricted))
        assertSame(owner, native.getChildAt(0))
        var response: android.webkit.WebResourceResponse? = null
        Thread { response = client.shouldInterceptRequest(owner, resource("https://page.test/other")) }.apply { start(); join() }
        assertNotNull(response)
        assertTrue(events.isEmpty())
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("navigation", events.single()["type"])
        assertEquals(true, events.single()["blocked"])
        assertNotNull(client.shouldInterceptRequest(owner, resource(allowed)))
        assertNull(client.shouldInterceptRequest(owner, resource("https://page.test/other", main = false)))
        assertNull(client.shouldInterceptRequest(owner, resource(allowed, method = "GET")))
        native.setProp("request", WebViewWire.encodeRequest(restricted.copy(
            content = WebViewContent.Url("$allowed?fresh"),
            navigationPolicy = WebViewNavigationPolicy(allowedUrls = setOf("$allowed?fresh")),
        )))
        assertNotSame(owner, native.getChildAt(0))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, events.size)
        native.onDestroy()
    }

    @Test fun `popup POST never sends its body or replays a parent GET and GET fallback still routes`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val parent = WebView(activity)
        activity.setContentView(parent)
        var routes = 0
        val rejected = mutableListOf<WebViewNavigationRequest>()
        val router = AndroidPopupRouter({ WebViewRequest(WebViewContent.Url(allowed)) }, {
            assertEquals(Looper.getMainLooper(), Looper.myLooper())
            rejected += it
        }) { routes++; WebViewNavigationDecision.ALLOW }
        fun popup(): Pair<WebView, android.webkit.WebViewClient> {
            val transport = parent.WebViewTransport()
            assertTrue(router.createWindow(parent, true, Message.obtain(Handler(Looper.getMainLooper())).apply { obj = transport }))
            return requireNotNull(transport.webView).let { it to Shadow.extract<RecordingWebView>(it).webViewClient }
        }
        val diagnostics = mutableListOf<WebViewDiagnosticAction>()
        router.onDiagnostic = { action, _ -> diagnostics += action }
        val (post, postClient) = popup()
        postClient.onPageStarted(post, allowed, null)
        assertNull(shadowOf(parent).lastLoadedUrl)
        var response: android.webkit.WebResourceResponse? = null
        Thread { response = postClient.shouldInterceptRequest(post, resource(allowed)) }.apply { start(); join() }
        assertNotNull(response)
        assertTrue(rejected.isEmpty())
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(WebViewNavigationRequest(allowed, true, true, WebViewNavigationTarget.NEW_WINDOW)), rejected)
        assertEquals(0, routes)
        assertEquals(listOf(WebViewDiagnosticAction.POPUP_CANCELLED), diagnostics)
        assertNull(shadowOf(parent).lastLoadedUrl)
        val (get, getClient) = popup()
        assertNotNull(getClient.shouldInterceptRequest(get, resource(allowed, method = "GET")))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, routes)
        assertEquals(allowed, shadowOf(parent).lastLoadedUrl)
        assertEquals(listOf(WebViewDiagnosticAction.POPUP_CANCELLED, WebViewDiagnosticAction.POPUP_PARENT_LOAD_SUBMITTED), diagnostics)
        getClient.shouldInterceptRequest(get, resource("https://page.test/late", method = "GET"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, routes)
        router.release()
        activity.finish()
    }
}
