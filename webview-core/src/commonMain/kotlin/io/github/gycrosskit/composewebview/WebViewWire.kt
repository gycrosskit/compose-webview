package io.github.gycrosskit.composewebview

import kotlinx.serialization.json.*

/** UI 无关的 wire 编解码；原生收到不合法请求时必须拒绝整个请求。 */
object WebViewWire {
    /** 编码完整声明式请求，Native 应按同一 wire 字段解释来源与能力门禁。 */
    fun encodeRequest(request: WebViewRequest): String = buildJsonObject {
        put("content", when (val content = request.content) {
            is WebViewContent.Url -> buildJsonObject {
                put("type", "url"); put("url", content.url)
                put("additionalHeaders", buildJsonObject { content.additionalHeaders.forEach { (key, value) -> put(key, value) } })
            }
            is WebViewContent.Html -> buildJsonObject {
                put("type", "html"); put("html", content.html); put("baseUrl", content.baseUrl)
                put("mimeType", content.mimeType); put("encoding", content.encoding); put("historyUrl", content.historyUrl)
            }
        })
        if (request.permissionPresentation != WebViewPermissionPresentation.NATIVE) put("permissionPresentation", request.permissionPresentation.name)
        put("sensitiveDiagnostics", request.sensitiveDiagnostics)
        request.allowedHttpOrigins?.let { put("allowedHttpOrigins", strings(it)) }
        put("settings", settings(request.settings))
        put("security", buildJsonObject {
            val security = request.security
            put("trustedOrigins", buildJsonObject {
                put("urls", strings(security.trustedOrigins.urls))
                put("trustedHostSuffixes", strings(security.trustedOrigins.trustedHostSuffixes))
            })
            put("appBridgeEnabled", security.appBridgeEnabled); put("pageBridgeEnabled", security.pageBridgeEnabled)
            put("fileChooserEnabled", security.fileChooserEnabled); put("mediaCaptureEnabled", security.mediaCaptureEnabled); put("geolocationEnabled", security.geolocationEnabled)
        })
        put("scripts", JsonArray(request.scripts.map { script -> buildJsonObject {
            put("id", script.id); put("source", script.source); put("injectionTime", script.injectionTime.name)
            put("onlyForTrustedMainFrame", script.onlyForTrustedMainFrame)
        } }))
        put("pageMessageChannels", strings(request.pageMessageChannels))
        put("blockedResourceRules", rules(request.blockedResourceRules))
        put("navigationPolicy", buildJsonObject {
            put("allowedSchemes", strings(request.navigationPolicy.allowedSchemes))
            put("allowedOrigins", strings(request.navigationPolicy.allowedOrigins))
            put("allowedUrls", strings(request.navigationPolicy.allowedUrls))
            request.navigationPolicy.navigationOrigins?.let { origins -> put("navigationOrigins", buildJsonObject {
                put("exactOrigins", strings(origins.exactOrigins)); put("hostSuffixOrigins", strings(origins.hostSuffixOrigins))
                put("hostSuffixAnyPortOrigins", strings(origins.hostSuffixAnyPortOrigins))
                if (origins.allowAnyHttpOrigin) put("allowAnyHttpOrigin", true)
            }) }
            put("blockedRules", rules(request.navigationPolicy.blockedRules))
            put("allowNewWindows", request.navigationPolicy.allowNewWindows)
            if (request.navigationPolicy.userLinkPolicy != WebViewUserLinkPolicy.DEFAULT) {
                put("userLinkPolicy", request.navigationPolicy.userLinkPolicy.name)
            }
        })
    }.toString()

    /** 解码请求；缺省字段沿用模型默认值，错误 JSON 类型或非法契约抛出异常，不能部分授权。 */
    fun decodeRequest(raw: String): WebViewRequest {
        val value = Json.parseToJsonElement(raw).jsonObject
        val content = value.getValue("content").jsonObject
        val security = value["security"]?.jsonObject ?: JsonObject(emptyMap())
        val origins = security["trustedOrigins"]?.jsonObject ?: JsonObject(emptyMap())
        val policy = value["navigationPolicy"]?.jsonObject ?: JsonObject(emptyMap())
        return WebViewRequest(
            content = when (content.requiredString("type")) {
                "url" -> WebViewContent.Url(content.requiredString("url"), content["additionalHeaders"]?.jsonObject?.mapValues { (_, value) -> value.jsonPrimitive.let { require(it.isString); it.content } } ?: emptyMap())
                "html" -> WebViewContent.Html(content.requiredString("html"), content.stringOrNull("baseUrl"), content.string("mimeType", "text/html"), content.string("encoding", "UTF-8"), content.stringOrNull("historyUrl"))
                else -> error("Unsupported WebView content")
            },
            settings = decodeSettings(value["settings"]?.jsonObject ?: JsonObject(emptyMap())),
            security = WebViewSecurity(
                WebViewTrustPolicy(origins.strings("urls"), origins.strings("trustedHostSuffixes").toSet()),
                security.boolean("appBridgeEnabled", false), security.boolean("pageBridgeEnabled", false),
                security.boolean("fileChooserEnabled", false), security.boolean("mediaCaptureEnabled", false),
                security.boolean("geolocationEnabled", false),
            ),
            scripts = value["scripts"]?.jsonArray?.map { item ->
                val script = item.jsonObject
                WebViewScript(script.requiredString("id"), script.requiredString("source"), script.enum("injectionTime", WebViewScriptInjectionTime.DOM_READY), script.boolean("onlyForTrustedMainFrame", true))
            } ?: emptyList(),
            blockedResourceRules = decodeRules(value["blockedResourceRules"]),
            navigationPolicy = WebViewNavigationPolicy(
                if ("allowedSchemes" in policy) policy.strings("allowedSchemes").toSet() else setOf("http", "https"),
                decodeRules(policy["blockedRules"]), policy.boolean("allowNewWindows", false),
                policy.strings("allowedOrigins").toSet(),
                policy.strings("allowedUrls").toSet(),
                policy["navigationOrigins"]?.jsonObject?.let {
                    require("exactOrigins" in it && "hostSuffixOrigins" in it)
                    WebViewNavigationOrigins(
                        it.strings("exactOrigins").toSet(), it.strings("hostSuffixOrigins").toSet(),
                        it.strings("hostSuffixAnyPortOrigins").toSet(), it.boolean("allowAnyHttpOrigin", false),
                    )
                },
                policy.enum("userLinkPolicy", WebViewUserLinkPolicy.DEFAULT),
            ),
            pageMessageChannels = value.strings("pageMessageChannels").toSet(),
            permissionPresentation = value.enum("permissionPresentation", WebViewPermissionPresentation.NATIVE),
            sensitiveDiagnostics = value.boolean("sensitiveDiagnostics", false),
            allowedHttpOrigins = value["allowedHttpOrigins"]?.let { value.strings("allowedHttpOrigins").toSet() },
        )
    }

    /** 生成 Kuikly Native 回调字典；保留 null，时间单位为毫秒，消息正文不记录日志。 */
    fun eventValues(event: WebViewEvent): Map<String, Any?> = when (event) {
        is WebViewEvent.Diagnostic -> with(event.observation) { mapOf("type" to "diagnostic", "instanceId" to instanceId,
            "action" to action.name, "source" to source.name, "binding" to binding.name,
            "navigationId" to navigationId, "documentId" to documentId, "scheme" to scheme, "host" to host) }
        is WebViewEvent.PageStarted -> mapOf("type" to "pageStarted", "url" to event.url)
        is WebViewEvent.FirstContentVisible -> mapOf("type" to "firstContentVisible", "url" to event.url)
        is WebViewEvent.PageFinished -> mapOf("type" to "pageFinished", "url" to event.url)
        is WebViewEvent.TitleChanged -> mapOf("type" to "titleChanged", "title" to event.title)
        is WebViewEvent.ProgressChanged -> mapOf("type" to "progressChanged", "progress" to event.progress)
        is WebViewEvent.BridgeMessage -> mapOf("type" to "bridgeMessage", "handlerName" to event.value.handlerName, "data" to event.value.data)
        is WebViewEvent.PageMessage -> mapOf("type" to "pageMessage", "channel" to event.channel, "data" to event.data, "replyId" to event.replyId)
        is WebViewEvent.FullscreenChanged -> mapOf("type" to "fullscreenChanged", "isFullscreen" to event.isFullscreen)
        is WebViewEvent.LoadFailed -> with(event.error) { mapOf("type" to "loadFailed", "kind" to kind.name, "message" to message, "url" to url, "errorCode" to errorCode, "httpStatus" to httpStatus, "isMainFrame" to isMainFrame, "sslReason" to sslReason?.name) }
        is WebViewEvent.CapabilityUnsupported -> mapOf("type" to "capabilityUnsupported", "capability" to event.capability.name)
        is WebViewEvent.PermissionExplanationRequested -> mapOf("type" to "permissionExplanationRequested", "requestId" to event.requestId, "permissions" to event.permissions.map { it.name })
        is WebViewEvent.PermissionExplanationCancelled -> mapOf("type" to "permissionExplanationCancelled", "requestId" to event.requestId)
        is WebViewEvent.PermissionSettingsRequired -> mapOf("type" to "permissionSettingsRequired", "permissions" to event.permissions.map { it.name })
        is WebViewEvent.PerformanceMetric -> mapOf("type" to "performanceMetric", "name" to event.name.name, "navigationDurationMillis" to event.navigationDurationMillis)
        is WebViewEvent.Navigation -> with(event.request) { mapOf("type" to "navigation", "url" to url, "isMainFrame" to isMainFrame, "hasUserGesture" to hasUserGesture, "target" to target.name, "blocked" to event.blocked) }
        is WebViewEvent.ExternalLinkRequested -> with(event.request) { mapOf("type" to "externalLinkRequested", "url" to url, "isMainFrame" to isMainFrame, "hasUserGesture" to hasUserGesture, "target" to target.name) }
        is WebViewEvent.HistoryChanged -> mapOf("type" to "historyChanged", "canGoBack" to event.canGoBack, "canGoForward" to event.canGoForward, "url" to event.url)
    }

    /** 解码已确认的 Native 事件；未知事件、非法枚举或数值拒绝，不推断成功状态。 */
    fun decodeEvent(raw: String): WebViewEvent {
        val value = Json.parseToJsonElement(raw).jsonObject
        return when (value.requiredString("type")) {
            "diagnostic" -> WebViewEvent.Diagnostic(WebViewDiagnostic(value.requiredString("instanceId"),
                enumValueOf(value.requiredString("action")), enumValueOf(value.requiredString("source")),
                enumValueOf(value.requiredString("binding")), value.stringOrNull("navigationId"), value.stringOrNull("documentId"),
                value.stringOrNull("scheme"), value.stringOrNull("host")))
            "pageStarted" -> WebViewEvent.PageStarted(value.stringOrNull("url"))
            "firstContentVisible" -> WebViewEvent.FirstContentVisible(value.stringOrNull("url"))
            "pageFinished" -> WebViewEvent.PageFinished(value.stringOrNull("url"))
            "titleChanged" -> WebViewEvent.TitleChanged(value.stringOrNull("title"))
            "progressChanged" -> WebViewEvent.ProgressChanged(value.integer("progress", 0))
            "bridgeMessage" -> WebViewEvent.BridgeMessage(WebViewBridgeMessage(value.requiredString("handlerName"), value.requiredString("data")))
            "pageMessage" -> WebViewEvent.PageMessage(value.requiredString("channel"), value.requiredString("data"), value.requiredString("replyId"))
            "fullscreenChanged" -> WebViewEvent.FullscreenChanged(value.boolean("isFullscreen", false))
            "loadFailed" -> WebViewEvent.LoadFailed(WebViewLoadError(
                kind = value.enum("kind", WebViewErrorKind.UNKNOWN),
                message = value.string("message", ""),
                url = value.stringOrNull("url"),
                errorCode = value["errorCode"]?.takeUnless { it == JsonNull }?.jsonPrimitive?.int,
                httpStatus = value["httpStatus"]?.takeUnless { it == JsonNull }?.jsonPrimitive?.int,
                isMainFrame = value.boolean("isMainFrame", true),
                sslReason = value.stringOrNull("sslReason")?.let { name -> WebViewSslReason.entries.firstOrNull { it.name == name } },
            ))
            "capabilityUnsupported" -> WebViewEvent.CapabilityUnsupported(enumValueOf(value.requiredString("capability")))
            "permissionExplanationRequested" -> WebViewEvent.PermissionExplanationRequested(value.requiredString("requestId"), value.strings("permissions").map { enumValueOf<WebViewPermission>(it) }.toSet())
            "permissionExplanationCancelled" -> WebViewEvent.PermissionExplanationCancelled(value.requiredString("requestId"))
            "permissionSettingsRequired" -> WebViewEvent.PermissionSettingsRequired(value.strings("permissions").map { enumValueOf<WebViewPermission>(it) }.toSet())
            "performanceMetric" -> WebViewEvent.PerformanceMetric(enumValueOf(value.requiredString("name")), value.getValue("navigationDurationMillis").jsonPrimitive.long)
            "navigation" -> WebViewEvent.Navigation(WebViewNavigationRequest(value.requiredString("url"), value.boolean("isMainFrame", true), value.boolean("hasUserGesture", false), value.enum("target", WebViewNavigationTarget.CURRENT_WINDOW)), value.boolean("blocked", true))
            "externalLinkRequested" -> WebViewEvent.ExternalLinkRequested(WebViewNavigationRequest(value.requiredString("url"), value.boolean("isMainFrame", false), value.boolean("hasUserGesture", false), value.enum("target", WebViewNavigationTarget.CURRENT_WINDOW)))
            "historyChanged" -> WebViewEvent.HistoryChanged(value.boolean("canGoBack", false), value.boolean("canGoForward", false), value.stringOrNull("url"))
            else -> error("Unsupported WebView event")
        }
    }

    private fun settings(value: WebViewSettings) = buildJsonObject {
            put("javaScriptEnabled", value.javaScriptEnabled)
            put("domStorageEnabled", value.domStorageEnabled)
            put("allowFileAccess", value.allowFileAccess)
            put("allowContentAccess", value.allowContentAccess)
            put("mixedContentPolicy", value.mixedContentPolicy.name)
            put("cachePolicy", value.cachePolicy.name)
            put("acceptsThirdPartyCookies", value.acceptsThirdPartyCookies)
            put("supportMultipleWindows", value.supportMultipleWindows)
            put("javaScriptCanOpenWindowsAutomatically", value.javaScriptCanOpenWindowsAutomatically)
            put("mediaPlaybackRequiresUserGesture", value.mediaPlaybackRequiresUserGesture)
            put("loadsImagesAutomatically", value.loadsImagesAutomatically)
            put("blockNetworkImage", value.blockNetworkImage)
            put("builtInZoomControls", value.builtInZoomControls)
            put("displayZoomControls", value.displayZoomControls)
            put("supportZoom", value.supportZoom)
            put("useWideViewPort", value.useWideViewPort)
            put("loadWithOverviewMode", value.loadWithOverviewMode)
            put("followSystemFontScale", value.followSystemFontScale)
            put("minimumTextZoomPercent", value.minimumTextZoomPercent)
            put("maximumTextZoomPercent", value.maximumTextZoomPercent)
            put("algorithmicDarkeningAllowed", value.algorithmicDarkeningAllowed)
            put("userAgentSuffix", value.userAgentSuffix)
            put("verifyServerCertificate", value.verifyServerCertificate)
    }

    private fun decodeSettings(value: JsonObject): WebViewSettings {
        val defaults = WebViewSettings()
        return WebViewSettings(
            javaScriptEnabled = value.boolean("javaScriptEnabled", defaults.javaScriptEnabled),
            domStorageEnabled = value.boolean("domStorageEnabled", defaults.domStorageEnabled),
            allowFileAccess = value.boolean("allowFileAccess", defaults.allowFileAccess),
            allowContentAccess = value.boolean("allowContentAccess", defaults.allowContentAccess),
            mixedContentPolicy = value.enum<WebViewMixedContentPolicy>("mixedContentPolicy", defaults.mixedContentPolicy),
            cachePolicy = value.enum<WebViewCachePolicy>("cachePolicy", defaults.cachePolicy),
            acceptsThirdPartyCookies = value.boolean("acceptsThirdPartyCookies", defaults.acceptsThirdPartyCookies),
            supportMultipleWindows = value.boolean("supportMultipleWindows", defaults.supportMultipleWindows),
            javaScriptCanOpenWindowsAutomatically = value.boolean("javaScriptCanOpenWindowsAutomatically", defaults.javaScriptCanOpenWindowsAutomatically),
            mediaPlaybackRequiresUserGesture = value.boolean("mediaPlaybackRequiresUserGesture", defaults.mediaPlaybackRequiresUserGesture),
            loadsImagesAutomatically = value.boolean("loadsImagesAutomatically", defaults.loadsImagesAutomatically),
            blockNetworkImage = value.boolean("blockNetworkImage", defaults.blockNetworkImage),
            builtInZoomControls = value.boolean("builtInZoomControls", defaults.builtInZoomControls),
            displayZoomControls = value.boolean("displayZoomControls", defaults.displayZoomControls),
            supportZoom = value.boolean("supportZoom", defaults.supportZoom),
            useWideViewPort = value.boolean("useWideViewPort", defaults.useWideViewPort),
            loadWithOverviewMode = value.boolean("loadWithOverviewMode", defaults.loadWithOverviewMode),
            followSystemFontScale = value.boolean("followSystemFontScale", defaults.followSystemFontScale),
            minimumTextZoomPercent = value.integer("minimumTextZoomPercent", defaults.minimumTextZoomPercent),
            maximumTextZoomPercent = value.integer("maximumTextZoomPercent", defaults.maximumTextZoomPercent),
            algorithmicDarkeningAllowed = value.boolean("algorithmicDarkeningAllowed", defaults.algorithmicDarkeningAllowed),
            userAgentSuffix = value.stringOrNull("userAgentSuffix"),
            verifyServerCertificate = value.boolean("verifyServerCertificate", defaults.verifyServerCertificate),
        )
    }

    private fun rules(values: List<WebViewUrlRule>) = JsonArray(values.map { rule -> buildJsonObject {
        when (rule) {
            is WebViewUrlRule.Contains -> { put("type", "contains"); put("value", rule.value); put("ignoreCase", rule.ignoreCase) }
            is WebViewUrlRule.ExactHost -> { put("type", "exactHost"); put("host", rule.host) }
            is WebViewUrlRule.HostSuffix -> { put("type", "hostSuffix"); put("suffix", rule.suffix); put("scheme", rule.scheme); put("includeRoot", rule.includeRoot); put("rejectUserInfo", rule.rejectUserInfo) }
        }
    } })

    private fun decodeRules(value: JsonElement?): List<WebViewUrlRule> = value?.jsonArray?.map {
        val rule = it.jsonObject
        when (rule.requiredString("type")) {
            "contains" -> WebViewUrlRule.Contains(rule.requiredString("value"), rule.boolean("ignoreCase", false))
            "exactHost" -> WebViewUrlRule.ExactHost(rule.requiredString("host"))
            "hostSuffix" -> WebViewUrlRule.HostSuffix(rule.requiredString("suffix"), rule.stringOrNull("scheme"), rule.boolean("includeRoot", true), rule.boolean("rejectUserInfo", false))
            else -> error("Unsupported URL rule")
        }
    } ?: emptyList()

    private fun strings(values: Collection<String>) = JsonArray(values.map(::JsonPrimitive))
    private fun JsonObject.strings(key: String): List<String> = get(key)?.jsonArray?.map { it.jsonPrimitive.let { value -> require(value.isString); value.content } } ?: emptyList()
    private fun JsonObject.requiredString(key: String): String = getValue(key).jsonPrimitive.let { require(it.isString); it.content }
    private fun JsonObject.stringOrNull(key: String): String? = get(key)?.takeUnless { it == JsonNull }?.jsonPrimitive?.let { require(it.isString); it.content }
    private fun JsonObject.string(key: String, default: String): String = stringOrNull(key) ?: default
    // JsonPrimitive 的转换会接受带引号的 "true"/"1"；wire 必须保持 JSON 原始类型，不能静默放宽能力开关。
    private fun JsonObject.boolean(key: String, default: Boolean): Boolean = get(key)?.jsonPrimitive?.let { require(!it.isString); it.boolean } ?: default
    private fun JsonObject.integer(key: String, default: Int): Int = get(key)?.jsonPrimitive?.let { require(!it.isString); it.int } ?: default
    private inline fun <reified T : Enum<T>> JsonObject.enum(key: String, default: T): T = stringOrNull(key)?.let { enumValueOf<T>(it) } ?: default
}
