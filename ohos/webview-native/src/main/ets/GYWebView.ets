import { deviceInfo } from '@kit.BasicServicesKit';
import { trackCacheController } from './OhosWebViewDataCleaner';
import { KRAny, KuiklyRenderBaseView, KuiklyRenderCallback } from '@kuikly-open/render';
import { ComponentContent } from '@ohos.arkui.node';
import { webview } from '@kit.ArkWeb';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { url, util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { common, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { FullscreenWindowLease, FullscreenWindowPolicy, WindowPolicyController } from '@gycrosskit/system-actions-native';
import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { CallbackLifetime, decodeRequest, guardedScript, matches, httpRequestAllowed, navigationAllowed, origin, trusted, WebViewRequest, WebViewSettings } from './WebViewWire';
import { createGYWebView } from './WebViewComponent';
import { createWebPermissionDialog, WebPermissionDialogOptions } from './WebPermissionDialog';

export interface WebFileSelectionRequest {
  acceptTypes: string[];
  multiple: boolean;
  capture: boolean;
  captureEnabled: boolean;
  valid: () => boolean;
  visible: () => boolean;
  waitVisible: () => Promise<void>;
  authorizeCapture: (video: boolean) => Promise<boolean>;
}
interface DiagnosticSubscription { enabled: boolean; }
interface EvalParams { script: string; }
interface PageReplyParams { replyId: string; data: string; }
interface PendingPageReply { nonce: string; channel: string; }
interface HostPermissionExplanation { requestId: string; complete: (accepted: boolean) => void; }
interface PermissionExplanationResponse { requestId: string; accepted: boolean; }
interface BridgeMessage { handlerName: string; data: string; }
/**
 * 发往 Kuikly 的中立事件，仅设置与 type 对应的字段，业务正文、URL 和文件地址不得直接记日志。
 * @property type 事件判别名，对应 WebViewWire.decodeEvent。
 * @property url 当前主文档或导航地址，可含敏感查询参数。
 * @property title 原始标题，尚未做业务展示过滤。
 * @property progress 加载进度百分比，0..100。
 * @property canGoBack 是否可消费历史返回。
 * @property canGoForward 是否可消费历史前进。
 * @property handlerName Bridge 协议处理器名。
 * @property data Bridge 原始业务正文。
 * @property isFullscreen 是否处于 H5 全屏。
 * @property kind 中立错误类型。
 * @property message 错误说明，不携带业务解析结果。
 * @property errorCode 原生错误码。
 * @property httpStatus HTTP 状态码。
 * @property isMainFrame 是否主文档导航/错误。
 * @property hasUserGesture 原生确认的用户手势。
 * @property target CURRENT_WINDOW 或 NEW_WINDOW。
 * @property blocked 是否同步拒绝导航。
 * @property permissions 需宿主提供设置入口的 CAMERA/MICROPHONE。
 * @property capability 不支持的中立能力名。
 */
export interface WebEvent {
  instanceId?: string; navigationId?: string; documentId?: string; action?: string; source?: string; binding?: string;
  scheme?: string; host?: string;
  type: string; url?: string; title?: string; progress?: number; canGoBack?: boolean; canGoForward?: boolean;
  handlerName?: string; data?: string; isFullscreen?: boolean; kind?: string; message?: string;
  errorCode?: number; httpStatus?: number; sslReason?: string; isMainFrame?: boolean; hasUserGesture?: boolean;
  target?: string; requestId?: string; blocked?: boolean; permissions?: string[]; capability?: string; channel?: string; replyId?: string;
}

// 端口只由原生发送给主文档；不使用注册到所有 iframe 的 JavaScriptProxy。
const BRIDGE_BOOTSTRAP: string = `(function(){
if(window!==window.top||window.GYWebViewBridge)return;
let port=null,queue=[],bytes=0,active=window.__GY_WEBVIEW_VISIBLE__!==false;
const bridge=Object.freeze({postMessage:function(handlerName,data){
 if(!active)return false;
 if(typeof handlerName!=='string'||!handlerName||handlerName.length>80)return false;
 let raw,size;try{const payload=typeof data==='string'?data:JSON.stringify(data==null?{}:data);if(typeof payload!=='string')return false;raw=JSON.stringify({handlerName:handlerName,data:payload});size=new TextEncoder().encode(raw).byteLength}catch(e){return false}
 if(size>65536)return false;
 if(port){try{port.postMessage(raw);return true}catch(e){return false}}
 if(queue.length>=32||bytes+size>65536)return false;queue.push(raw);bytes+=size;return true;
}});
Object.defineProperty(window,'GYWebViewBridge',{value:bridge,configurable:false,writable:false});
if(!window.JSAndroidBridge)Object.defineProperty(window,'JSAndroidBridge',{value:Object.freeze({handleJSBridgeMessage:bridge.postMessage}),writable:false});
if(!window.WebViewJavascriptBridge)Object.defineProperty(window,'WebViewJavascriptBridge',{value:Object.freeze({callHandler:bridge.postMessage,registerHandler:function(){}}),writable:false});
window.addEventListener('message',function(event){
 if(!active||!event.isTrusted||event.source!==null||event.data!=='GYWebViewChannel'||!event.ports||event.ports.length!==1)return;
 if(port)port.close();port=event.ports[0];const pending=queue;queue=[];bytes=0;
 pending.forEach(function(raw){try{port.postMessage(raw)}catch(e){}});
});
window.addEventListener('GYWebViewVisibility',function(){active=window.__GY_WEBVIEW_VISIBLE__===true;if(port)port.close();port=null;queue=[];bytes=0});
window.addEventListener('pagehide',function(){if(port)port.close();port=null;queue=[];bytes=0});
})();`;

/**
 * ArkWeb 原生 Kuikly 组件；在所属 UI 线程调用，输入变化重建 Web 节点，销毁后不可复用。
 * 文档能力随页面归属撤销；暂时隐藏仅撤销需要前台的系统交互。
 */
@Observed
export class GYWebView extends KuiklyRenderBaseView {
  /** Kuikly 原生注册名，三端保持一致。 */
  static readonly VIEW_NAME: string = 'GYWebView';
  // 仅用于下一次用户操作的设置引导，不能代替系统授权检查。
  private static readonly legacyDenials: Set<Permissions> = new Set();
  /** 仅属于当前 renderToken 的 ArkWeb Controller；不能跨页面持有。 */
  controller: webview.WebviewController = new webview.WebviewController();
  /** 当前已验证请求；无效输入或销毁时为 null。 */
  request: WebViewRequest | null = null;
  /** 初始 true，隐藏取消前台交互并停媒退出全屏。 */
  visible: boolean = true;
  /** 当前 Web 节点身份，输入变化后递增。 */
  renderToken: number = 0;
  /** 当前渲染节点列表，仅含当前身份，用于 ArkUI 替换旧 Controller。 */
  renderTokens: number[] = [0];
  fontScale: number = 1;
  darkTheme: boolean = false;
  private environmentContext: common.ApplicationContext | null = null;
  private environmentId: number | null = null;
  private documentReady: boolean = false;
  private pageMessageSecret: string = '';
  private pageMessageNonce: string = '';
  private pageMessageActive: boolean = false;
  private pageMessageStarted: boolean = false;
  private pageMessageIntercepted: boolean = false;
  private pageMessageReplies: Map<string, PendingPageReply> = new Map();
  private bridgeVisibilityPending: boolean = false;
  private renderFailed: boolean = false;
  private eventCallback: KuiklyRenderCallback | null = null;
  private diagnosticEventsEnabled: boolean = false;
  private diagnosticInstanceId: string = util.generateRandomUUID(true);
  private diagnosticNavigationId: string = '';
  private diagnosticDocumentId: string = '';
  private diagnosticCount: number = 0;
  private diagnosticWindow: number = 0;
  private diagnosticWindowCount: number = 0;
  private attached: boolean = false;
  private lifetime: CallbackLifetime = new CallbackLifetime();
  private pendingHtmlNavigation: boolean = false;
  private loadingRequest: boolean = false;
  private loadSubmitted: boolean = false;
  private ports: webview.WebMessagePort[] = [];
  private permissionRequests: Set<PermissionRequest> = new Set();
  private geolocationRequest: OnGeolocationShowEvent | null = null;
  private geolocationCancelExplanation: (() => void) | null = null;
  private cancelPermissionExplanation: (() => void) | null = null;
  private permissionExplanationForFile: boolean = false;
  private hostPermissionExplanation: HostPermissionExplanation | null = null;
  private requestRevision: number = 0;
  private sensitiveDiagnostics: boolean = false;
  private fileResults: Set<FileSelectorResult> = new Set();
  private pageOwnerActive: boolean | null = null;
  private mainDocumentFailed: boolean = false;
  private fileGeneration: number = 0;
  private fileVisibilityWaiters: Set<() => void> = new Set();
  private fullscreenHandler: FullScreenExitHandler | null = null;
  private fullscreenLease: FullscreenWindowLease | null = null;
  private fullscreenRevision: number = 0;
  // ArkWeb exit 事件没有 handler/id；主动退出确认前不接收同一 render 的下一次全屏。
  private nativeExitPending: boolean = false;
  private windowTask: Promise<void> = Promise.resolve();

  /** 返回当前声明配置；未设置输入时使用空对象的默认值。 */
  settings(): WebViewSettings { return this.request?.settings || {}; }

  private pageOwned(): boolean { return this.pageOwnerActive ?? this.visible; }

  textZoomPercent(): number {
    const settings = this.settings();
    if (settings.followSystemFontScale === false) return 100;
    return Math.min(settings.maximumTextZoomPercent || 200,
      Math.max(settings.minimumTextZoomPercent || 100, Math.round(this.fontScale * 100)));
  }

  private updateConfiguration(config: Configuration): void {
    if (this.lifetime.disposed) return;
    if (config.fontSizeScale !== undefined) this.fontScale = Number.isFinite(config.fontSizeScale) && config.fontSizeScale > 0 ? config.fontSizeScale : 1;
    if (config.colorMode !== undefined) this.darkTheme = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  private observeConfiguration(): void {
    if (this.environmentContext) return;
    const ui = this.getUIContext();
    if (!ui) return;
    const context = ui.getHostContext() as common.UIAbilityContext;
    if (!context) return;
    this.updateConfiguration(context.config);
    const application = context.getApplicationContext();
    try {
      const id = application.on('environment', {
        onConfigurationUpdated: (config: Configuration) => this.updateConfiguration(config),
        onMemoryLevel: () => {},
      });
      if (this.lifetime.disposed) {
        try { application.off('environment', id).catch(() => {}); } catch (_) {}
        return;
      }
      this.environmentId = id;
      this.environmentContext = application;
    } catch (_) { /* Environment observation must not prevent document loading. */ }
  }

  setProp(key: string, value: KRAny | KuiklyRenderCallback): boolean {
    if (this.lifetime.disposed) return true;
    if (key === 'onEvent') { this.diagnosticEventsEnabled = false; this.eventCallback = value as KuiklyRenderCallback; return true; }
    if (key === 'pageOwnerActive' || key === 'visible') {
      const wasOwned = this.pageOwned();
      const previousOwner = this.pageOwnerActive;
      const wasVisible = this.visible;
      if (key === 'pageOwnerActive') this.pageOwnerActive = typeof value === 'boolean' ? value : null;
      else this.visible = value === true;
      const owned = this.pageOwned();
      const ownerChanged = wasOwned !== owned || (previousOwner !== false && this.pageOwnerActive === false);
      if (!ownerChanged && wasVisible === this.visible) return true;
      const controllerOwner = this.controller;
      const ownerToken = this.renderToken;
      if (ownerChanged) this.revokePending(!owned, owned && this.fileResults.size > 0, key === 'visible');
      else if (!this.visible) this.revokeVisibleActions(this.pageOwnerActive === true, true, true);
      if (controllerOwner !== this.controller || !this.isRenderActive(ownerToken)) return true;
      if (this.attached) {
        try {
          if (!this.visible || !owned) { this.exitFullscreen(); this.controller.stopAllMedia(); }
          // 显式归属仍有效的后台页继续执行加载与 JS，避免 onInactive 暂停初始化。
          // 已失败的可见文档仍由内核绘制，页面归属撤销只关闭权限和媒体。
          const showFailedDocument = this.visible && this.mainDocumentFailed;
          if (owned || showFailedDocument) this.controller.onActive();
          else this.controller.onInactive();
          if (this.pageOwnerActive === false && !showFailedDocument) this.controller.stop();
          if (owned && !this.loadSubmitted) this.loadRequest();
          if (ownerChanged && this.settings().javaScriptEnabled === true) {
            const controller = this.controller;
            const generation = this.lifetime.generation;
            this.bridgeVisibilityPending = true;
            const script = this.bridgeVisibilityScript(true);
            controller.runJavaScript(script).then(() => {
              if (!this.lifetime.current(generation) || controller !== this.controller) return;
              this.bridgeVisibilityPending = false;
              if (this.pageOwned()) this.installBridge();
            }).catch(() => {
              if (this.lifetime.current(generation) && controller === this.controller) this.fail('LOAD_EXCEPTION', 'Bridge visibility update failed');
            });
          }
        } catch (_) { this.fail('LOAD_EXCEPTION', 'ArkWeb visibility update failed'); }
      }
      if (this.visible && this.pageOwned()) this.resumeFilePickers();
      return true;
    }
    if (key !== 'request') return super.setProp(key, value);
    const requestRevision = ++this.requestRevision;
    if (this.request && !this.renderFailed && typeof value === 'string') {
      try {
        const next = decodeRequest(value as string, false);
        this.sensitiveDiagnostics = this.sensitiveDiagnostics || next.sensitiveDiagnostics === true;
        next.sensitiveDiagnostics = this.sensitiveDiagnostics;
        this.request.sensitiveDiagnostics = this.sensitiveDiagnostics;
        if (JSON.stringify(this.request.navigationPolicy) !== JSON.stringify(next.navigationPolicy) &&
          JSON.stringify(this.request.content) === JSON.stringify(next.content) &&
          JSON.stringify(this.request.settings) === JSON.stringify(next.settings) &&
          JSON.stringify(this.request.security) === JSON.stringify(next.security) &&
          (this.request.permissionPresentation ?? 'NATIVE') === (next.permissionPresentation ?? 'NATIVE') &&
          JSON.stringify(this.request.scripts) === JSON.stringify(next.scripts) &&
          JSON.stringify(this.request.pageMessageChannels) === JSON.stringify(next.pageMessageChannels) &&
          JSON.stringify(this.request.allowedHttpOrigins) === JSON.stringify(next.allowedHttpOrigins) &&
          JSON.stringify(this.request.blockedResourceRules) === JSON.stringify(next.blockedResourceRules)) { this.request.navigationPolicy = next.navigationPolicy; return true; }
      } catch (_) {}
    }
    const controllerOwner = this.controller;
    const ownerToken = this.renderToken;
    this.revokePending();
    if (requestRevision !== this.requestRevision || controllerOwner !== this.controller || ownerToken !== this.renderToken || this.lifetime.disposed) return true;
    this.exitFullscreen();
    if (requestRevision !== this.requestRevision || controllerOwner !== this.controller || ownerToken !== this.renderToken || this.lifetime.disposed) return true;
    if (this.attached) { try { this.controller.stop(); this.controller.stopAllMedia(); } catch (_) {} }
    trackCacheController(this.controller, false);
    this.attached = false;
    this.renderFailed = false;
    this.documentReady = false;
    this.bridgeVisibilityPending = false;
    this.controller = new webview.WebviewController();
    this.diagnosticInstanceId = util.generateRandomUUID(true);
    this.diagnosticNavigationId = ''; this.diagnosticDocumentId = '';
    this.diagnosticCount = 0; this.diagnosticWindow = 0; this.diagnosticWindowCount = 0;
    this.request = null;
    this.pendingHtmlNavigation = false;
    this.loadingRequest = false;
    this.loadSubmitted = false;
    this.renderToken++;
    this.nativeExitPending = false;
    this.renderTokens = [this.renderToken];
    try {
      if (typeof value !== 'string') throw new Error('request must be a JSON string');
      this.request = decodeRequest(value as string);
      this.sensitiveDiagnostics = this.sensitiveDiagnostics || this.request.sensitiveDiagnostics === true;
      this.request.sensitiveDiagnostics = this.sensitiveDiagnostics;
      this.pageMessageStarted = false; this.pageMessageIntercepted = false;
      if (this.request.pageMessageChannels?.length && this.request.settings.javaScriptEnabled === true) {
        const bytes = cryptoFramework.createRandom().generateRandomSync(32).data;
        this.pageMessageSecret = Array.from(bytes).map(byte => byte.toString(16).padStart(2, '0')).join('');
        this.pageMessageActive = this.pageOwned();
      }
    } catch (_) {
      this.request = null; this.pageMessageSecret = '';
      this.fail('LOAD_EXCEPTION', 'Invalid or unsupported WebViewRequest');
    }
    return true;
  }

  createArkUIView(): ComponentContent<KuiklyRenderBaseView> {
    return new ComponentContent<KuiklyRenderBaseView>(this.getUIContext() as UIContext,
      wrapBuilder<[KuiklyRenderBaseView]>(createGYWebView), this);
  }

  /** ArkUI 回调入口核验节点身份、销毁状态及渲染进程状态。 */
  isRenderActive(token: number): boolean { return !this.lifetime.disposed && !this.renderFailed && token === this.renderToken; }

  /** 当前节点首次附着后提交内容，重复或旧节点附着安全忽略。 */
  onControllerAttached(token: number = this.renderToken): void {
    if (!this.isRenderActive(token) || this.attached) return;
    this.attached = true;
    trackCacheController(this.controller, true);
    this.observeConfiguration();
    this.loadRequest();
    if (!this.pageOwned()) { try { this.controller.onInactive(); } catch (_) {} }
  }

  private loadRequest(): void {
    const request = this.request;
    if (!this.attached || !request || this.lifetime.disposed || this.pageOwnerActive === false) return;
    try {
      this.mainDocumentFailed = false;
      this.revokePending(false);
      const suffix = request.settings.userAgentSuffix;
      if (suffix) this.controller.setCustomUserAgent(`${this.controller.getUserAgent()} ${suffix}`);
      const content = request.content;
      this.loadingRequest = true;
      if (content.type === 'html') {
        // 仅这一次、附着后的 loadData 可消费内部 data 导航。baseUrl 和 historyUrl 均原样交给 ArkWeb。
        this.pendingHtmlNavigation = true;
        this.controller.loadData(content.html || '', content.mimeType || 'text/html', content.encoding || 'UTF-8',
          content.baseUrl || '', content.historyUrl || '');
      } else {
        const headers: webview.WebHeader[] = [];
        const values = content.additionalHeaders || {};
        Object.keys(values).forEach(key => headers.push({ headerKey: key, headerValue: values[key] }));
        this.controller.loadUrl(content.url || '', headers);
      }
      this.loadSubmitted = true;
      this.diagnostic('LOAD_SUBMITTED', 'OHOS_LOAD', (content.type === 'url' ? content.url : content.baseUrl) ?? undefined, false, false);
    } catch (_) { this.loadingRequest = false; this.pendingHtmlNavigation = false; this.fail('LOAD_EXCEPTION', 'ArkWeb load failed'); }
  }

  /** 原生同步拦截导航；仅一次无手势内部 HTML 首航可消费例外。 */
  interceptNavigation(request: WebResourceRequest): boolean {
    const current = this.request;
    const controllerOwner = this.controller;
    const ownerToken = this.renderToken;
    const target = request.getRequestUrl();
    const mainFrame = request.isMainFrame();
    // 首个主帧回调消费附着后 loadData 的内部导航；用户手势或后续 data 均走拒绝规则。
    const internalHtml = mainFrame && this.pendingHtmlNavigation && this.loadingRequest &&
      !request.isRequestGesture() && target.split(/[;,]/)[0].toLowerCase() ===
        'data:' + (current?.content.mimeType || 'text/html').toLowerCase();
    if (mainFrame) this.pendingHtmlNavigation = false;
    if (internalHtml) return false;
    const gesture = request.isRequestGesture();
    if (current !== null && mainFrame && gesture && this.activeUserLink(target, current) &&
      !request.isRedirect() && request.getRequestMethod() === 'GET' && this.externalUserLink(target, current)) return true;
    const allowed = current !== null && navigationAllowed(target, mainFrame, current);
    this.emit({ type: 'navigation', url: target, isMainFrame: mainFrame, hasUserGesture: gesture,
      target: 'CURRENT_WINDOW', blocked: !allowed });
    if (this.request !== current || controllerOwner !== this.controller || !this.isRenderActive(ownerToken)) return true;
    if (mainFrame && allowed) {
      this.mainDocumentFailed = false;
      const initial = !this.pageMessageIntercepted && this.isInitialPageMessageUrl(target);
      this.pageMessageIntercepted = true; this.documentReady = false; this.revokePending(!initial);
      if (this.request !== current || controllerOwner !== this.controller || !this.isRenderActive(ownerToken)) return true;
    }
    return !allowed;
  }

  /** ArkWeb 未提供新窗口原始请求，取消弹窗以免 URL-only 转发把 POST 改成 GET。 */
  rejectNewWindow(event: OnWindowNewEvent): void {
    const controllerOwner = this.controller;
    const ownerToken = this.renderToken;
    const current = this.request;
    event.handler.setWebController(null!);
    if (controllerOwner === this.controller && this.isRenderActive(ownerToken)) this.diagnostic('POPUP_CANCELLED', 'OHOS_WINDOW_REJECTED', event.targetUrl, false, false);
    if (!this.isRenderActive(ownerToken) || this.request !== current || controllerOwner !== this.controller) return;
    this.emit({ type: 'navigation', url: event.targetUrl, isMainFrame: true, hasUserGesture: event.isUserTrigger,
      target: 'NEW_WINDOW', blocked: true });
  }

  private activeUserLink(target: string, current: WebViewRequest): boolean {
    const policy = current.navigationPolicy;
    const targetOrigin = origin(target);
    return this.visible && this.pageOwned() && this.isRenderActive(this.renderToken) &&
      (policy.userLinkPolicy === 'IN_CURRENT_PAGE' || policy.userLinkPolicy === 'OPEN_SEPARATELY') &&
      !!targetOrigin && policy.allowedSchemes.includes(targetOrigin.split(':')[0]) && httpRequestAllowed(target, current);
  }

  private externalUserLink(target: string, current: WebViewRequest): boolean {
    const policy = current.navigationPolicy;
    if (policy.userLinkPolicy !== 'OPEN_SEPARATELY') return false;
    const source = origin(this.currentUrl());
    const urls = policy.allowedUrls;
    const deniedUrl = !!urls?.length && !urls.includes(target);
    const outsideBusinessOrigins = source !== origin(target) && (!policy.navigationOrigins || !navigationAllowed(target, true, current));
    if (!source || (!deniedUrl && !outsideBusinessOrigins)) return false;
    this.emit({ type: 'externalLinkRequested', url: target, isMainFrame: true, hasUserGesture: true, target: 'CURRENT_WINDOW' });
    return true;
  }

  /** 拒绝命中规则及本地资源；null 表示继续内核网络请求。 */
  interceptResource(request: WebResourceRequest): WebResourceResponse {
    const current = this.request;
    // SDK 回调类型未写 nullable；ArkWeb 契约用 null 表示沿用内核网络请求。
    if (!current || request.isMainFrame()) return null!;
    const target = request.getRequestUrl();
    const localBlocked = /^(content|resource):/i.test(target) ||
      (/^file:/i.test(target) && current.settings.allowFileAccess !== true);
    if (httpRequestAllowed(target, current) && !current.blockedResourceRules.some(rule => matches(target, rule)) && !localBlocked) return null!;
    const response = new WebResourceResponse();
    response.setResponseCode(403); response.setReasonMessage('Blocked by WebView policy'); response.setResponseData('');
    return response;
  }

  /** 开始新文档并撤销上一文档能力请求/端口。 */
  onPageBegin(value: string): void {
    this.diagnosticNavigationId = util.generateRandomUUID(true);
    this.diagnosticDocumentId = util.generateRandomUUID(true);
    const diagnosticNavigationId = this.diagnosticNavigationId;
    this.documentReady = false;
    this.loadingRequest = false;
    this.pendingHtmlNavigation = false;
    const controllerOwner = this.controller; const ownerToken = this.renderToken;
    const initial = !this.pageMessageStarted && this.isInitialPageMessageUrl(value);
    this.pageMessageStarted = true;
    this.revokePending(!initial);
    if (controllerOwner === this.controller && this.isRenderActive(ownerToken)) this.emit({ type: 'pageStarted', url: value });
    if (controllerOwner === this.controller && this.isRenderActive(ownerToken) && diagnosticNavigationId === this.diagnosticNavigationId) this.diagnostic('DOCUMENT_STARTED', 'OHOS_PAGE_BEGIN', value, true);
  }

  /** 当前文档可绘制时执行 DOM_READY 脚本并尝试主文档端口握手。 */
  onPageVisible(value: string): void {
    const controllerOwner = this.controller; const ownerToken = this.renderToken;
    this.documentReady = true;
    this.emit({ type: 'firstContentVisible', url: value });
    if (controllerOwner !== this.controller || !this.isRenderActive(ownerToken)) return;
    this.runScripts('DOM_READY');
    this.installBridge();
    this.emitHistory();
    if (controllerOwner === this.controller && this.isRenderActive(ownerToken)) this.diagnostic('CONTENT_COMMITTED', 'OHOS_PAGE_VISIBLE', value);
  }

  /** 当前文档完成时执行完成脚本并更新历史。 */
  onPageEnd(value: string): void {
    const controllerOwner = this.controller; const ownerToken = this.renderToken;
    this.documentReady = true;
    this.emit({ type: 'pageFinished', url: value });
    if (controllerOwner !== this.controller || !this.isRenderActive(ownerToken)) return;
    this.runScripts('DOM_READY');
    this.runScripts('DOCUMENT_FINISHED');
    this.installBridge();
    this.emitHistory();
    if (controllerOwner === this.controller && this.isRenderActive(ownerToken)) this.diagnostic('DOCUMENT_FINISHED', 'OHOS_PAGE_END', value);
  }

  /** 返回原生首航注入脚本；JS 关闭为空，可信限定由页面内主文档门禁再次检查。 */
  documentStartScripts(): ScriptItem[] {
    const request = this.request;
    if (!request || this.pageOwnerActive === false || request.settings.javaScriptEnabled !== true) return [];
    const scripts: ScriptItem[] = [];
    const pageScript = this.pageMessageScript();
    if (pageScript) scripts.push({ script: pageScript, scriptRules: ['*'] });
    if (request.security.appBridgeEnabled || request.security.pageBridgeEnabled) scripts.push({
      script: `window.__GY_WEBVIEW_VISIBILITY_REVISION__=${this.lifetime.generation};window.__GY_WEBVIEW_VISIBLE__=${this.pageOwned()};${BRIDGE_BOOTSTRAP}`,
      scriptRules: ['*']
    });
    request.scripts.filter(script => script.injectionTime !== 'DOCUMENT_FINISHED').forEach(script =>
      scripts.push({ script: guardedScript(script, request), scriptRules: ['*'] }));
    // 旧 ArkWeb 按脚本文本排序并去重。保留独立脚本，避免单条语法错误影响通道和后续初始化。
    if (deviceInfo.sdkApiVersion < 15 && request.pageMessageChannels?.length) {
      scripts.forEach((item, index) => {
        item.script = '/*' + index.toString().padStart(10, '0') + '*/' + item.script;
      });
    }
    return scripts;
  }

  private initialPageMessageUrl(): string {
    return this.request?.content.type === 'url' ? this.request.content.url || '' : this.request?.content.baseUrl || '';
  }

  private isInitialPageMessageUrl(value: string): boolean {
    const actualOrigin = origin(value);
    if (!actualOrigin || actualOrigin !== origin(this.initialPageMessageUrl())) return false;
    try {
      const actual = new url.URL(value); const initial = new url.URL(this.initialPageMessageUrl());
      const suffix = (address: string): string => {
        const tail = address.substring(address.indexOf('://') + 3).replace(/^[^/?#]*/, '');
        return tail.startsWith('/') ? tail : '/' + tail;
      };
      return actual.hostname.toLowerCase() === initial.hostname.toLowerCase() &&
        suffix(value) === suffix(this.initialPageMessageUrl());
    }
    catch (_) { return false; }
  }

  private pageMessageAllowed(): boolean {
    return this.pageMessageActive && this.pageOwned() && this.attached && this.isRenderActive(this.renderToken) &&
      this.request?.settings.javaScriptEnabled === true && !!this.pageMessageSecret &&
      navigationAllowed(this.currentUrl() || this.initialPageMessageUrl(), true, this.request) &&
      (!this.currentUrl() || this.isInitialPageMessageUrl(this.currentUrl()));
  }

  /** URL 只辅助初始文档检查；消息授权依赖私有主文档 capability，不能把 URL 当 frame 认证。 */
  pageMessageBootstrap(key: string, nonce: string): boolean {
    if (key !== this.pageMessageSecret || !this.pageMessageAllowed() || this.pageMessageNonce || !/^[a-f0-9]{64}$/.test(nonce)) return false;
    try {
      if (!this.isInitialPageMessageUrl(this.controller.getLastJavascriptProxyCallingFrameUrl())) return false;
    } catch (_) { return false; }
    // 首次门禁在同步宿主回调前消费；同一 owner 的后续同 URL 文档不能再次引导。
    this.pageMessageNonce = nonce;
    return true;
  }

  pageMessagePost(key: string, nonce: string, channel: string, data: string): void {
    if (key !== this.pageMessageSecret || nonce !== this.pageMessageNonce || !nonce || !this.pageMessageAllowed() ||
      !this.request?.pageMessageChannels?.includes(channel) || !this.validPageMessageData(data) || this.pageMessageReplies.size >= 128) return;
    const replyId = util.generateRandomUUID(true);
    this.pageMessageReplies.set(replyId, { nonce: nonce, channel: channel });
    this.emit({ type: 'pageMessage', channel: channel, data: data, replyId: replyId });
  }

  pageMessageRevoke(key: string, nonce: string): void {
    if (key === this.pageMessageSecret && nonce === this.pageMessageNonce && !!nonce) this.revokePending();
  }

  private validPageMessageData(data: string): boolean {
    return typeof data === 'string' && data.length <= 65536 && new util.TextEncoder().encodeInto(data).length <= 65536;
  }

  private pageMessageScript(): string {
    if (!this.pageMessageActive || !this.pageMessageSecret || !this.request?.pageMessageChannels?.length) return '';
    return `window.__GY_WEBVIEW_VISIBILITY_REVISION__=${this.lifetime.generation};window.__GY_WEBVIEW_VISIBLE__=${this.pageOwned()};(function(key,channels,url){
try{const parsed=new URL(url);const tail=url.substring(url.indexOf('://')+3).replace(/^[^/?#]*/,'');url=parsed.protocol+'//'+parsed.host+(tail.startsWith('/')?tail:'/'+tail);}catch(_){return;}
if(window!==window.top||location.href!==url)return;
const proxy=window.GYWebViewPageMessageNative;
if(!proxy)return;
const listen=window.addEventListener.bind(window);
const bootstrap=proxy.pageMessageBootstrap.bind(proxy),post=proxy.pageMessagePost.bind(proxy),revoke=proxy.pageMessageRevoke.bind(proxy);
const bytes=new Uint8Array(32);crypto.getRandomValues(bytes);const nonce=Array.from(bytes).map(b=>b.toString(16).padStart(2,'0')).join('');
let active=bootstrap(key,nonce);const entries=Object.create(null);
channels.forEach(function(channel){const entry={onmessage:null,postMessage:function(data){
if(active&&window===window.top&&location.href===url&&typeof data==='string')post(key,nonce,channel,data);
}};entries[channel]=entry;Object.defineProperty(window,channel,{value:entry,configurable:true});});
window.__GY_WEBVIEW_PAGE_MESSAGE_REPLY__=function(expected,channel,data){
if(!active||nonce!==expected||window!==window.top||location.href!==url||typeof data!=='string')return false;
const entry=entries[channel];if(!entry||typeof entry.onmessage!=='function')return false;entry.onmessage({data:data});return true;
};
window.__GY_WEBVIEW_PAGE_MESSAGE_REVOKE__=function(){active=false;};
listen('GYWebViewVisibility',function(){if(window.__GY_WEBVIEW_VISIBLE__!==true)active=false;});
listen('pagehide',function(){active=false;revoke(key,nonce)});
})(${JSON.stringify(this.pageMessageSecret)},${JSON.stringify(this.request.pageMessageChannels)},${JSON.stringify(this.initialPageMessageUrl())});`;
  }

  private replyPageMessage(params: KRAny, callback: KuiklyRenderCallback | null): void {
    let args: PageReplyParams;
    try { args = JSON.parse(typeof params === 'string' ? params : '{}') as PageReplyParams; }
    catch (_) { callback?.({ result: false }); return; }
    if (!args || typeof args.replyId !== 'string' || !this.pageMessageAllowed() || !this.validPageMessageData(args.data)) { callback?.({ result: false }); return; }
    const pending = this.pageMessageReplies.get(args.replyId);
    const nonce = pending?.nonce;
    this.pageMessageReplies.delete(args.replyId);
    if (!nonce || nonce !== this.pageMessageNonce) { callback?.({ result: false }); return; }
    const script = `(function(){const reply=window.__GY_WEBVIEW_PAGE_MESSAGE_REPLY__;return typeof reply==='function'&&reply(${JSON.stringify(nonce)},${JSON.stringify(pending?.channel)},${JSON.stringify(args.data)});})();`;
    // Boolean 与 A/i 一致，只表示已向当前 native Controller 提交，不是 H5 delivery/业务 ACK。
    try { this.controller.runJavaScript(script).catch(() => {}); }
    catch (_) { callback?.({ result: false }); return; }
    callback?.({ result: true });
  }

  private runScripts(time: string): void {
    const request = this.request;
    if (!request || !this.attached || this.pageOwnerActive === false || !this.isRenderActive(this.renderToken) || request.settings.javaScriptEnabled !== true) return;
    // 兼容旧调用方的隐藏初始化；显式离页不得继续注入。
    const generation = this.lifetime.generation;
    request.scripts.filter(script => script.injectionTime === time).forEach(script => {
      this.controller.runJavaScript(guardedScript(script, request)).catch(() => {
        if (this.lifetime.current(generation)) this.fail('LOAD_EXCEPTION', 'Script execution failed');
      });
    });
  }

  private bridgeAllowedAt(value: string): boolean {
    const request = this.request;
    if (!request || request.settings.javaScriptEnabled !== true) return false;
    if (request.security.appBridgeEnabled) return trusted(value, request.security);
    const initial = request.content.type === 'url' ? request.content.url || '' : request.content.baseUrl || '';
    return request.security.pageBridgeEnabled === true && !!origin(initial) && origin(initial) === origin(value);
  }

  private bridgeVisibilityScript(changed: boolean): string {
    return `(function(){const revision=${this.lifetime.generation};if((window.__GY_WEBVIEW_VISIBILITY_REVISION__||0)>revision)return;` +
      `window.__GY_WEBVIEW_PAGE_OWNER_ACTIVE__=${this.pageOwnerActive !== false};const changed=${changed}||window.__GY_WEBVIEW_VISIBLE__!==${this.pageOwned()};window.__GY_WEBVIEW_VISIBILITY_REVISION__=revision;window.__GY_WEBVIEW_VISIBLE__=${this.pageOwned()};` +
      `if(changed)window.dispatchEvent(new Event('GYWebViewVisibility'));})();`;
  }

  private installBridge(): void {
    if (!this.attached || !this.documentReady || !this.pageOwned() || this.bridgeVisibilityPending || !this.isRenderActive(this.renderToken) || this.ports.length > 0) return;
    const currentUrl = this.currentUrl();
    if (!this.bridgeAllowedAt(currentUrl)) return;
    const generation = this.lifetime.generation;
    this.controller.runJavaScript(this.bridgeVisibilityScript(false) + BRIDGE_BOOTSTRAP).then(() => {
      if (!this.lifetime.current(generation) || !this.pageOwned() || !this.bridgeAllowedAt(this.currentUrl()) ||
        origin(currentUrl) !== origin(this.currentUrl()) || this.ports.length > 0) return;
      try {
        this.ports = this.controller.createWebMessagePorts();
        this.ports[0].onMessageEvent((message: webview.WebMessage) => {
          if (!this.lifetime.current(generation) || !this.pageOwned() || !this.bridgeAllowedAt(this.currentUrl())) return;
          if (typeof message !== 'string' || message.length > 65536 || new util.TextEncoder().encodeInto(message).length > 65536) return;
          try {
            const data = JSON.parse(message) as BridgeMessage;
            if (typeof data.handlerName !== 'string' || !data.handlerName || data.handlerName.length > 80 || typeof data.data !== 'string') return;
            this.emit({ type: 'bridgeMessage', handlerName: data.handlerName, data: data.data });
          } catch (_) {}
        });
        // postMessage 的 NWeb 公开契约只投递主文档；target origin 使用真实当前文档，永不使用 '*'。
        this.controller.postMessage('GYWebViewChannel', [this.ports[1]], new url.URL(currentUrl).origin);
      } catch (_) { this.closePorts(); this.fail('LOAD_EXCEPTION', 'Main-document Bridge channel failed'); }
    }).catch(() => { if (this.lifetime.current(generation)) this.fail('LOAD_EXCEPTION', 'Bridge bootstrap failed'); });
  }

  private requirePermissionSettings(denied: Permissions[]): void {
    this.emit({ type: 'permissionSettingsRequired', permissions: denied.map(permission => permission === 'ohos.permission.APPROXIMATELY_LOCATION' ? 'LOCATION' : (permission === 'ohos.permission.CAMERA' ? 'CAMERA' : 'MICROPHONE')) });
  }

  private async authorizeCapture(context: common.UIAbilityContext, permissions: Permissions[],
    valid: () => boolean, fileCapture: boolean): Promise<boolean> {
    if (!this.visible || !this.pageOwned() || !valid()) return false;
    const access = abilityAccessCtrl.createAtManager();
    if (deviceInfo.sdkApiVersion >= 20) {
      const states = permissions.map(permission => access.getSelfPermissionStatus(permission));
      if (states.some(status => status === abilityAccessCtrl.PermissionStatus.RESTRICTED)) return false;
      const denied = permissions.filter((_permission, index) => states[index] === abilityAccessCtrl.PermissionStatus.DENIED);
      if (denied.length > 0) {
        this.requirePermissionSettings(denied);
        return false;
      }
      if (states.every(status => status === abilityAccessCtrl.PermissionStatus.GRANTED)) return true;
      if (states.some(status => status === abilityAccessCtrl.PermissionStatus.NOT_DETERMINED) &&
        !await this.explainCapture(context, permissions.filter((_permission, index) => states[index] === abilityAccessCtrl.PermissionStatus.NOT_DETERMINED), valid, fileCapture)) return false;
      if (!this.visible || !this.pageOwned() || !valid()) return false;
      const result = await access.requestPermissionsFromUser(context, permissions);
      if (!valid()) return false;
      if (result.authResults.length === permissions.length && result.authResults.every(state => state === 0)) return true;
      return false;
    }
    // 旧接口无法预判首次申请和拒绝。仅对缺失权限说明用途，系统回执与当前授权必须同时成立。
    const granted = (permission: Permissions): boolean => {
      const allowed = access.checkAccessTokenSync(context.applicationInfo.accessTokenId, permission) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      if (allowed) GYWebView.legacyDenials.delete(permission);
      return allowed;
    };
    const missing = permissions.filter(permission => !granted(permission));
    if (missing.length === 0) return true;
    const denied = missing.filter(permission => GYWebView.legacyDenials.has(permission));
    if (denied.length > 0) {
      this.requirePermissionSettings(denied);
      return false;
    }
    if (!await this.explainCapture(context, missing, valid, fileCapture) || !this.visible || !this.pageOwned() || !valid()) return false;
    const result = await access.requestPermissionsFromUser(context, missing);
    if (!valid() || result.permissions.length !== missing.length || result.authResults.length !== missing.length) return false;
    // 系统回执可能重排。完整校验后再记录明确拒绝，首次拒绝不立即引导跳转。
    const outcomes = missing.map(permission => result.authResults[result.permissions.indexOf(permission)]);
    if (outcomes.some(state => state !== 0 && state !== -1)) return false;
    missing.forEach((permission, index) => {
      if (outcomes[index] === -1) GYWebView.legacyDenials.add(permission);
    });
    return outcomes.every(state => state === 0) && permissions.every(granted);
  }

  private explainCapture(context: common.UIAbilityContext, permissions: Permissions[], valid: () => boolean,
    fileCapture: boolean): Promise<boolean> {
    if (this.cancelPermissionExplanation || !this.visible || !valid()) return Promise.resolve(false);
    if (this.request?.permissionPresentation === 'HOST') {
      return new Promise<boolean>(resolve => {
        const requestId = util.generateRandomUUID(true);
        const finish = (accepted: boolean, revoked: boolean): void => {
          if (this.hostPermissionExplanation?.requestId !== requestId) return;
          this.hostPermissionExplanation = null;
          if (this.cancelPermissionExplanation === cancel) { this.cancelPermissionExplanation = null; this.permissionExplanationForFile = false; }
          if (revoked) { try { this.emit({ type: 'permissionExplanationCancelled', requestId: requestId }); } catch (_) {} }
          resolve(accepted && this.visible && valid());
        };
        const cancel = (): void => finish(false, true);
        this.hostPermissionExplanation = { requestId: requestId, complete: accepted => finish(accepted, false) };
        this.cancelPermissionExplanation = cancel; this.permissionExplanationForFile = fileCapture;
        try { this.emit({ type: 'permissionExplanationRequested', requestId: requestId,
          permissions: permissions.map(permission => permission === 'ohos.permission.APPROXIMATELY_LOCATION' ? 'LOCATION' : (permission === 'ohos.permission.CAMERA' ? 'CAMERA' : 'MICROPHONE')) }); }
        catch (_) { cancel(); }
      });
    }
    const chinese = context.config.language?.startsWith('zh') === true;
    const camera = permissions.indexOf('ohos.permission.CAMERA') >= 0;
    const microphone = permissions.indexOf('ohos.permission.MICROPHONE') >= 0;
    const location = permissions.indexOf('ohos.permission.APPROXIMATELY_LOCATION') >= 0;
    const name = location ? (chinese ? '位置' : 'location') : camera && microphone ? (chinese ? '相机和麦克风' : 'camera and microphone') :
      microphone ? (chinese ? '麦克风' : 'microphone') : (chinese ? '相机' : 'camera');
    const scenario = location ? (chinese ? '用于当前网页获取附近位置。' : 'Used to obtain nearby location for the current page.') : fileCapture ? (chinese ? '用于拍摄并上传照片或视频。' : 'Used to capture and upload photos or videos.') :
      (chinese ? '用于当前网页的音视频采集或通话。' : 'Used for audio/video capture or calls on the current page.');
    const uiContext = this.getUIContext();
    if (!uiContext) return Promise.resolve(false);
    const prompt = uiContext.getPromptAction();
    return new Promise<boolean>(resolve => {
      let completed = false;
      let opened = false;
      let disposed = false;
      const dispose = (): void => { if (!disposed) { disposed = true; try { content.dispose(); } catch (_) {} } };
      const close = async (): Promise<boolean> => {
        try { await prompt.closeCustomDialog(content); dispose(); return true; }
        catch (_) { dispose(); return false; }
      };
      const finish = (accepted: boolean): void => {
        if (completed) return;
        completed = true;
        if (this.cancelPermissionExplanation === cancel) {
          this.cancelPermissionExplanation = null; this.permissionExplanationForFile = false;
        }
        // 确认须等说明退出；取消发生在异步打开期间时，也不能留下失去 owner 的弹窗。
        if (opened) close().then(closed => resolve(accepted && closed && this.visible && valid()));
        else resolve(false);
      };
      const cancel = (): void => finish(false);
      const options: WebPermissionDialogOptions = {
        title: chinese ? '权限使用说明' : 'Permission usage',
        message: chinese ? `需要${name}权限。\n\n${scenario}拒绝后将无法使用对应功能，其他浏览功能不受影响。` :
          `${name} access is required.\n\n${scenario} If declined, this feature is unavailable; other browsing is unaffected.`,
        cancel: chinese ? '取消' : 'Cancel', confirm: chinese ? '我已了解，继续' : 'Continue', complete: finish
      };
      const content = new ComponentContent<WebPermissionDialogOptions>(uiContext,
        wrapBuilder<[WebPermissionDialogOptions]>(createWebPermissionDialog), options);
      this.cancelPermissionExplanation = cancel; this.permissionExplanationForFile = fileCapture;
      Promise.resolve().then(() => prompt.openCustomDialog(content, { autoCancel: false, onWillDismiss: action => { action.dismiss(); finish(false); } })).then(() => {
        opened = true;
        if (completed) close();
        else if (!this.visible || !valid()) cancel();
      }).catch(() => { finish(false); dispose(); });
    });
  }

  /** ArkWeb 仅提供 origin，授权范围包含当前可信主页面及其同源 iframe，不持久保存。 */
  geolocationShow(event: OnGeolocationShowEvent): void {
    this.geolocationHide();
    const current = this.request;
    const generation = this.lifetime.generation;
    const valid = (): boolean => this.geolocationRequest === event && this.lifetime.current(generation) &&
      this.pageOwned() && this.request === current &&
      !!current?.security.geolocationEnabled && trusted(this.currentUrl(), current.security) &&
      trusted(event.origin, current.security) && !!origin(event.origin) && origin(event.origin) === origin(this.currentUrl());
    this.geolocationRequest = event;
    if (!this.visible || !valid()) { this.geolocationHide(); return; }
    const context = (this.getUIContext() as UIContext).getHostContext() as common.UIAbilityContext;
    const previousExplanation = this.cancelPermissionExplanation;
    const authorization = this.authorizeCapture(context, ['ohos.permission.APPROXIMATELY_LOCATION'], valid, false);
    this.geolocationCancelExplanation = this.cancelPermissionExplanation !== previousExplanation ? this.cancelPermissionExplanation : null;
    authorization.then(granted => {
      if (this.geolocationRequest !== event) return;
      const allowed = granted && valid();
      this.geolocationRequest = null; this.geolocationCancelExplanation = null;
      event.geolocation.invoke(event.origin, allowed, false);
    }).catch(() => { if (this.geolocationRequest === event) this.geolocationHide(); });
  }

  geolocationHide(): void {
    const old = this.geolocationRequest;
    this.geolocationRequest = null;
    const cancel = this.geolocationCancelExplanation; this.geolocationCancelExplanation = null;
    cancel?.();
    if (old) { try { old.geolocation.invoke(old.origin, false, false); } catch (_) {} }
  }

  /** 主文档来源授权通过后申请系统权限；取消/异源/部分授权均 deny，结果只结算一次。 */
  permissionRequest(request: PermissionRequest): void {
    try {
      const current = this.request;
      const resources = request.getAccessibleResource();
      const value = request.getOrigin();
      if (!current || !this.visible || this.pageOwnerActive === false || !current.security.mediaCaptureEnabled || !trusted(value, current.security) ||
        origin(value) !== origin(this.currentUrl()) || resources.length === 0 ||
        resources.some(resource => resource !== ProtectedResourceType.VIDEO_CAPTURE && resource !== ProtectedResourceType.AUDIO_CAPTURE)) {
        request.deny(); return;
      }
      const permissions: Permissions[] = resources.map(resource => resource === ProtectedResourceType.VIDEO_CAPTURE ? 'ohos.permission.CAMERA' : 'ohos.permission.MICROPHONE');
      const context = (this.getUIContext() as UIContext).getHostContext() as common.UIAbilityContext;
      const generation = this.lifetime.generation;
      this.permissionRequests.add(request);
      const valid = (): boolean => this.lifetime.current(generation) && this.visible && this.pageOwnerActive !== false &&
        this.request === current && this.permissionRequests.has(request) && trusted(this.currentUrl(), current.security) &&
        origin(value) === origin(this.currentUrl());
      this.authorizeCapture(context, permissions, valid, false).then(granted => {
        if (!this.permissionRequests.delete(request)) return;
        if (granted && this.lifetime.current(generation) && this.visible && this.pageOwnerActive !== false &&
          this.request === current && trusted(this.currentUrl(), current.security) && origin(value) === origin(this.currentUrl())) {
          request.grant(resources);
        } else request.deny();
      }).catch(() => { if (this.permissionRequests.delete(request)) request.deny(); });
    } catch (_) {
      this.permissionRequests.delete(request);
      try { request.deny(); } catch (_) {}
    }
  }

  /** 接管原生选择/拍摄；结果只结算一次，拍摄临时文件保留到文档撤销，供内核上传读取。 */
  selectFile(event: OnShowFileSelectorEvent): boolean {
    this.fileResults.add(event.result);
    let valid = (): boolean => false;
    const complete = (files: string[]): void => {
      if (files.length > 0 && !this.visible && valid()) {
        this.fileVisibilityWaiters.add(() => complete(valid() ? files : []));
        return;
      }
      // 先移出 pending，再调用系统结果；同步抛错或迟到 Promise 都不能二次结算。
      if (!this.fileResults.delete(event.result)) return;
      try { event.result.handleFileList(files); } catch (_) {}
    };
    try {
      const current = this.request;
      const value = this.currentUrl();
      // SDK 未提供真实来源 frame；仅允许就绪的可信当前主文档。
      if (!current || !this.visible || this.pageOwnerActive === false || !this.documentReady || this.lifetime.disposed ||
        !current.security.fileChooserEnabled || !trusted(value, current.security)) {
        complete([]); return true;
      }
      const context = (this.getUIContext() as UIContext).getHostContext() as common.UIAbilityContext;
      const generation = this.fileGeneration;
      valid = (): boolean => !this.lifetime.disposed && this.fileGeneration === generation && this.fileResults.has(event.result) &&
        (this.visible || this.pageOwnerActive === true) && this.pageOwnerActive !== false && this.request === current && this.documentReady &&
        origin(value) === origin(this.currentUrl()) && trusted(this.currentUrl(), current.security);
      this.selectHostFiles({
        acceptTypes: event.fileSelector.getAcceptType(),
        multiple: !event.fileSelector.isCapture() && event.fileSelector.getMode() === FileSelectorMode.FileOpenMultipleMode,
        capture: event.fileSelector.isCapture(), captureEnabled: current.security.mediaCaptureEnabled === true,
        valid, visible: () => this.visible,
        waitVisible: () => new Promise<void>(resolve => this.fileVisibilityWaiters.add(resolve)),
        authorizeCapture: (video: boolean) => this.authorizeCapture(context, video ?
          ['ohos.permission.CAMERA', 'ohos.permission.MICROPHONE'] : ['ohos.permission.CAMERA'], valid, true),
      }, files => complete(valid() ? files : []));
      return true;
    } catch (_) {
      complete([]);
      return true;
    }
  }

  /** 宿主提供文件选择；组件自身不依赖媒体能力。 */
  selectHostFiles(_request: WebFileSelectionRequest, complete: (uris: string[]) => void): void { complete([]); }
  revokeHostFiles(): void {}

  /** 默认保持原生 View 的 layout/orientation 语义；应用可覆写方向与系统栏目标。 */
  fullscreenPolicy(width: number, height: number): FullscreenWindowPolicy {
    return {
      enterOrientation: width > height && width > 0 ? window.Orientation.AUTO_ROTATION_LANDSCAPE : undefined,
      enterLayoutFullscreen: true
    };
  }

  /** 同一 Ability 的组件共用 controller；多 Ability 宿主可覆写以隔离窗口 owner。 */
  windowPolicyController(): WindowPolicyController { return WindowPolicyController.shared; }

  /** 申请所属 Window owner，width/height 单位像素；冲突或失活立即退出原生 handler。 */
  enterFullscreen(handler: FullScreenExitHandler, width: number, height: number): void {
    if (!this.visible || !this.pageOwned() || this.lifetime.disposed || this.fullscreenHandler || this.nativeExitPending) { handler.exitFullScreen(); return; }
    this.fullscreenHandler = handler;
    const revision = ++this.fullscreenRevision;
    const lease = this.windowPolicyController().createFullscreenLease(async () => {
      const context = (this.getUIContext() as UIContext).getHostContext();
      if (!context) throw new Error('Window unavailable');
      return await window.getLastWindow(context);
    }, this.fullscreenPolicy(width, height), () => {
      // 新 View 接管时仅退出旧 ArkWeb handler；旧 lease 不恢复新 owner 的窗口。
      if (this.fullscreenLease === lease) this.exitFullscreen();
    });
    this.fullscreenLease = lease;
    this.emit({ type: 'fullscreenChanged', isFullscreen: true });
    this.windowTask = lease.enter().then(entered => {
      if (!entered && this.fullscreenRevision === revision && this.fullscreenHandler === handler) this.exitFullscreen();
    }).catch(() => {
      if (this.fullscreenRevision === revision && this.fullscreenHandler === handler) {
        this.exitFullscreen();
        this.fail('LOAD_EXCEPTION', 'Fullscreen window update failed');
      }
    });
  }

  /** 主动退出并恢复所属 Window lease；true 表示消费全屏，无参原生确认前拒绝同节点再次进入。 */
  exitFullscreen(): boolean {
    const consumed = this.fullscreenHandler !== null || this.fullscreenLease !== null;
    const handler = this.fullscreenHandler;
    if (handler) {
      // 在调用 handler 前设门禁，兼容其同步触发原生退出确认。
      this.nativeExitPending = true;
      try { handler.exitFullScreen(); } catch (_) {}
    }
    this.leaveFullscreen();
    return consumed;
  }

  /** 处理原生无参退出确认；旧节点不得撤销新节点全屏。 */
  nativeFullscreenExited(token: number = this.renderToken): void {
    if (!this.isRenderActive(token)) return;
    if (this.nativeExitPending) {
      this.nativeExitPending = false;
      return;
    }
    // 系统/网页主动退出当前全屏，尚未由本实例退出时才释放 active lease。
    this.leaveFullscreen();
  }

  /** 撤销当前 lease 并异步恢复 Window；重复调用安全忽略。 */
  leaveFullscreen(): void {
    const lease = this.fullscreenLease;
    const hadHandler = this.fullscreenHandler !== null;
    this.fullscreenHandler = null;
    this.fullscreenLease = null;
    if (!lease && !hadHandler) return;
    const revision = ++this.fullscreenRevision;
    this.windowTask = (lease?.release() ?? Promise.resolve()).then(() => {
      if (this.fullscreenRevision === revision) this.emit({ type: 'fullscreenChanged', isFullscreen: false });
    }).catch(() => {
      if (this.fullscreenRevision === revision) this.fail('LOAD_EXCEPTION', 'Fullscreen window restoration failed');
    });
  }

  call(method: string, params: KRAny, callback: KuiklyRenderCallback | null): KRAny {
    if (method === 'subscribeDiagnostics') {
      let accepted = false;
      try {
        const args = JSON.parse(typeof params === 'string' ? params : '{}') as DiagnosticSubscription;
        if (!this.lifetime.disposed && this.eventCallback && typeof args.enabled === 'boolean') {
          this.diagnosticEventsEnabled = args.enabled; accepted = true;
        }
      } catch (_) {}
      callback?.({ result: accepted }); return null;
    }
    if (method === 'completePermissionExplanation') {
      let accepted = false;
      try {
        const response = JSON.parse(typeof params === 'string' ? params : '{}') as PermissionExplanationResponse;
        const pending = this.hostPermissionExplanation;
        if (!this.lifetime.disposed && pending && response.requestId === pending.requestId && typeof response.accepted === 'boolean') {
          accepted = true; pending.complete(response.accepted);
        }
      } catch (_) {}
      callback?.({ result: accepted }); return null;
    }
    if (method === 'replyPageMessage') { this.replyPageMessage(params, callback); return null; }
    if (this.lifetime.disposed) return null;
    if (!this.attached || !this.request) { callback?.({ result: null }); return null; }
    try {
      if (method === 'evaluateJavascript') {
        const args = JSON.parse(typeof params === 'string' ? params : '{}') as EvalParams;
        if (!this.pageOwned() || !this.documentReady || this.request.settings.javaScriptEnabled !== true ||
          !(trusted(this.currentUrl(), this.request.security) || this.bridgeAllowedAt(this.currentUrl())) ||
          typeof args.script !== 'string' || !args.script.trim()) {
          callback?.({ result: null }); return null;
        }
        const generation = this.lifetime.generation;
        this.controller.runJavaScript(args.script).then(result => {
          if (this.lifetime.current(generation)) callback?.({ result: result });
        }).catch(() => { if (this.lifetime.current(generation)) callback?.({ result: null }); });
        return null;
      }
      const controllerOwner = this.controller; const ownerToken = this.renderToken;
      const currentOwner = (): boolean => controllerOwner === this.controller && ownerToken === this.renderToken && !this.lifetime.disposed;
      let result = true;
      if (method === 'reload') {
        if (this.renderFailed || !this.loadSubmitted || this.request.pageMessageChannels?.length) this.setProp('request', JSON.stringify(this.request));
        else { this.documentReady = false; this.revokePending(); if (currentOwner()) controllerOwner.refresh(); else result = false; }
      }
      else if (method === 'goBack') {
        if (this.exitFullscreen()) result = true;
        else { result = this.controller.accessBackward(); if (result) { this.documentReady = false; this.revokePending(); if (currentOwner()) controllerOwner.backward(); else result = false; } }
      }
      else if (method === 'goForward') { result = this.controller.accessForward(); if (result) { this.documentReady = false; this.revokePending(); if (currentOwner()) controllerOwner.forward(); else result = false; } }
      else if (method === 'stopLoading') { this.revokePending(); if (currentOwner()) controllerOwner.stop(); else result = false; }
      else if (method === 'exitFullscreen') result = this.exitFullscreen();
      else { super.call(method, params, callback); return null; }
      callback?.({ result: result });
      if (currentOwner()) this.emitHistory();
    } catch (_) { callback?.({ result: null }); this.fail('LOAD_EXCEPTION', 'ArkWeb method failed'); }
    return null;
  }

  private currentUrl(): string {
    if (!this.attached || this.lifetime.disposed) return '';
    try { return this.controller.getUrl(); } catch (_) { return ''; }
  }

  private diagnostic(action: string, source: string, target?: string, exact: boolean = false, related: boolean = true): void {
    if (!this.diagnosticEventsEnabled || !this.eventCallback || this.lifetime.disposed || this.diagnosticCount >= 128) return;
    const now = Date.now();
    if (now - this.diagnosticWindow >= 1000 || now < this.diagnosticWindow) { this.diagnosticWindow = now; this.diagnosticWindowCount = 0; }
    if (this.diagnosticWindowCount >= 8) return;
    this.diagnosticCount++; this.diagnosticWindowCount++;
    const event: WebEvent = { type: 'diagnostic', instanceId: this.diagnosticInstanceId, action: action, source: source,
      binding: related && this.diagnosticNavigationId ? (exact ? 'EXACT' : 'CANDIDATE') : 'UNKNOWN' };
    if (related && this.diagnosticNavigationId) { event.navigationId = this.diagnosticNavigationId; event.documentId = this.diagnosticDocumentId; }
    const safeOrigin = this.sensitiveDiagnostics ? '' : origin(target || '');
    const match = /^(https?):\/\/([a-z0-9.-]{1,253})(?::[0-9]+)?$/.exec(safeOrigin);
    if (match) { event.scheme = match[1]; event.host = match[2]; }
    try { this.emit(event); } catch (_) {}
  }

  /** 交付当前实例事件；销毁后静默丢弃，回调在所属 UI 执行链执行。 */
  emit(event: WebEvent): void { if (!this.lifetime.disposed) this.eventCallback?.(event); }
  /** 发布中立主文档错误，errorCode/httpStatus 可缺省。 */
  fail(kind: string, message: string, errorCode?: number, httpStatus?: number, sslReason?: string): void {
    const controllerOwner = this.controller; const ownerToken = this.renderToken;
    this.revokePending();
    if (controllerOwner !== this.controller || ownerToken !== this.renderToken || this.lifetime.disposed) return;
    this.mainDocumentFailed = true;
    this.emit({ type: 'loadFailed', kind: kind, message: message, url: this.attached ? this.currentUrl() : '',
      errorCode: errorCode, httpStatus: httpStatus, sslReason: sslReason, isMainFrame: true });
    if (controllerOwner === this.controller && ownerToken === this.renderToken && !this.lifetime.disposed) this.diagnostic('LOAD_FAILED', 'OHOS_LOAD_ERROR');
  }
  /** 当前 Controller 存活时发布历史可用性和地址。 */
  emitHistory(): void {
    if (!this.attached || this.lifetime.disposed) return;
    try { this.emit({ type: 'historyChanged', canGoBack: this.controller.accessBackward(), canGoForward: this.controller.accessForward(), url: this.currentUrl() }); }
    catch (_) { this.fail('LOAD_EXCEPTION', 'ArkWeb history unavailable'); }
  }
  /** 标记渲染进程失败，撤销所有能力；reload 会重建 Controller。 */
  renderExited(): void {
    const controllerOwner = this.controller; const ownerToken = this.renderToken;
    trackCacheController(controllerOwner, false);
    this.renderFailed = true; this.documentReady = false; this.revokePending();
    if (controllerOwner !== this.controller || ownerToken !== this.renderToken || this.lifetime.disposed) return;
    this.exitFullscreen();
    this.fail('RENDER_PROCESS', 'Web renderer exited');
  }
  private closePorts(): void { this.ports.forEach(port => { try { port.close(); } catch (_) {} }); this.ports = []; }
  private resumeFilePickers(): void {
    const waiters = Array.from(this.fileVisibilityWaiters); this.fileVisibilityWaiters.clear();
    waiters.forEach(waiter => waiter());
  }
  private revokeFilePickers(preserveHostFiles: boolean = false): void {
    const cancel = this.permissionExplanationForFile ? this.cancelPermissionExplanation : null;
    this.fileGeneration++;
    const results = Array.from(this.fileResults); this.fileResults.clear();
    if (!preserveHostFiles) this.revokeHostFiles();
    cancel?.();
    this.resumeFilePickers();
    results.forEach(result => { try { result.handleFileList([]); } catch (_) {} });
  }
  private revokePending(revokePageChannels: boolean = true, preserveFilePickers: boolean = false, preserveHostFiles: boolean = false): void {
    if (revokePageChannels) {
      this.pageMessageActive = false; this.pageMessageSecret = ''; this.pageMessageNonce = '';
      this.pageMessageReplies.clear();
      if (this.attached && this.request?.pageMessageChannels?.length) {
        try { this.controller.runJavaScript("if(typeof window.__GY_WEBVIEW_PAGE_MESSAGE_REVOKE__==='function')window.__GY_WEBVIEW_PAGE_MESSAGE_REVOKE__();").catch(() => {}); } catch (_) {}
        try { this.controller.deleteJavaScriptRegister('GYWebViewPageMessageNative'); } catch (_) {}
      }
    }
    this.bridgeVisibilityPending = false;
    this.lifetime.invalidate(); this.closePorts();
    this.revokeVisibleActions(preserveFilePickers, preserveHostFiles);
  }
  private revokeVisibleActions(preserveFilePickers: boolean = false, preserveHostFiles: boolean = false, preserveGeolocation: boolean = false): void {
    const cancel = this.cancelPermissionExplanation;
    const requests = Array.from(this.permissionRequests); this.permissionRequests.clear();
    // 系统授权弹窗会暂时隐藏宿主；同文档结果按归属交付，用途说明仍由 cancel 关闭。
    if (!preserveGeolocation) this.geolocationHide();
    if (!preserveFilePickers) this.revokeFilePickers(preserveHostFiles);
    cancel?.();
    requests.forEach(request => { try { request.deny(); } catch (_) {} });
  }
  onDestroy(): void {
    trackCacheController(this.controller, false);
    if (this.environmentContext && this.environmentId !== null) {
      try { this.environmentContext.off('environment', this.environmentId).catch(() => {}); } catch (_) {}
    }
    this.environmentContext = null; this.environmentId = null;
    this.lifetime.dispose(); this.revokePending(); this.eventCallback = null; this.exitFullscreen();
    this.pendingHtmlNavigation = false; this.request = null;
    if (this.attached) {
      try { this.controller.stopAllMedia(); this.controller.closeAllMediaPresentations(); this.controller.stop(); this.controller.onInactive(); } catch (_) {}
    }
    this.attached = false;
    super.onDestroy();
  }
}
