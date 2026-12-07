package io.github.gycrosskit.composewebview

import kotlin.test.*

class WebViewDiagnosticTest {
    @Test fun callbackWithoutNativeIdentityRemainsCandidateForRepeatedUrl() {
        val observer = WebViewDiagnosticObserver("instance")
        observer.started("nav1", "doc1")
        val first = observer.observe(WebViewDiagnosticAction.DOCUMENT_STARTED, WebViewDiagnosticSource.ANDROID_PAGE_STARTED, 0, null, false, true)!!
        observer.started("nav2", "doc2")
        val late = observer.observe(WebViewDiagnosticAction.CONTENT_COMMITTED, WebViewDiagnosticSource.ANDROID_COMMIT_VISIBLE, 1, "https://shop.test/same", false)!!
        assertEquals(WebViewDiagnosticBinding.EXACT, first.binding)
        assertEquals("nav1", first.navigationId)
        assertEquals(WebViewDiagnosticBinding.CANDIDATE, late.binding)
        assertEquals("nav2", late.navigationId)
    }
    @Test fun wireProjectsOnlyControlledFieldsAndRejectsMalformedIdentity() {
        val raw = """{"type":"diagnostic","instanceId":"i","action":"DOCUMENT_STARTED","source":"IOS_WK_START","binding":"EXACT","navigationId":"n","documentId":"d","scheme":"https","host":"shop.test"}"""
        val decoded = WebViewWire.decodeEvent(raw) as WebViewEvent.Diagnostic
        assertEquals("shop.test", decoded.observation.host)
        assertEquals("diagnostic", WebViewWire.eventValues(decoded)["type"])
        assertFails { WebViewWire.decodeEvent(raw.replace("shop.test", "user@shop.test/path?token=secret")) }
        assertFails { WebViewWire.decodeEvent(raw.replace(""""navigationId":"n",""", "")) }
        assertFails { WebViewWire.decodeEvent(raw.replace("IOS_WK_START", "arbitrary text")) }
        assertEquals(WebViewEvent.PageStarted(null), WebViewWire.decodeEvent("""{"type":"pageStarted"}"""))
        assertFails { WebViewWire.decodeEvent("""{"type":"future"}""") }
    }
    @Test fun summaryNeverContainsUserInfoPathQueryFragmentOrSensitiveHost() {
        for (url in listOf("https://shop.test/pay?token=secret#secret", "https://user:secret@shop.test/pay", "custom://secret")) {
            val observer = WebViewDiagnosticObserver("i")
            val diagnostic = observer.observe(WebViewDiagnosticAction.POPUP_CANCELLED, WebViewDiagnosticSource.ANDROID_POPUP, 0, url, false)!!
            val values = WebViewWire.eventValues(WebViewEvent.Diagnostic(diagnostic))
            assertFalse(values.toString().contains("secret"))
            assertEquals(WebViewDiagnosticBinding.UNKNOWN, diagnostic.binding)
            val sensitive = observer.observe(WebViewDiagnosticAction.LOAD_FAILED, WebViewDiagnosticSource.ANDROID_LOAD_ERROR, 1, url, true)!!
            assertNull(sensitive.host); assertNull(sensitive.scheme)
        }
    }
    @Test fun perInstanceRateAndLifetimeCapsRemainBounded() {
        val observer = WebViewDiagnosticObserver("i")
        fun observe(time: Long) = observer.observe(WebViewDiagnosticAction.LOAD_FAILED, WebViewDiagnosticSource.ANDROID_LOAD_ERROR, time, null, false)
        repeat(8) { assertNotNull(observe(0)) }
        assertNull(observe(999))
        assertNotNull(observe(1000))
        repeat(119) { assertNotNull(observe(2000L + it * 1000)) }
        assertNull(observe(200000))
    }
}
