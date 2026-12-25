import { WindowPolicyController } from '@gycrosskit/system-actions-native';
import { GYWebView, OhosWebViewDataCleaner, FullscreenWindowPolicy, WebViewRequest, WebEvent, KuiklyRenderBaseView } from '@gycrosskit/webview';

export const request: WebViewRequest = {
  content: { type: 'url', url: 'https://example.test' },
  settings: { javaScriptEnabled: false },
  security: { trustedOrigins: { urls: [], trustedHostSuffixes: [] } },
  scripts: [], blockedResourceRules: [],
  navigationPolicy: { allowedSchemes: ['https'], allowedUrls: ['https://example.test'], blockedRules: [], allowNewWindows: false }
};

/** 只编译产物的公开类型、属性与注册工厂，不启动网页或系统权限。 */
export function createWebView(): KuiklyRenderBaseView {
  const view = new GYWebView();
  view.setProp('request', JSON.stringify(request));
  view.setProp('visible', true);
  view.setProp('onEvent', (event) => {});
  view.call('exitFullscreen', null, (result) => {});
  return view;
}
export function consumeEvent(event: WebEvent): string { return event.type; }
export const viewName: string = GYWebView.VIEW_NAME;

/** 只编译 HAR 公开清理 API；执行时由宿主保证 UI 线程及 Web 组件已加载。 */
export async function clearWebData(websiteData: boolean, ui?: UIContext): Promise<void> {
  if (ui) {
    await OhosWebViewDataCleaner.clearFromUI(ui, websiteData ? 'website' : 'resource');
    return;
  }
  if (websiteData) {
    await OhosWebViewDataCleaner.clearWebsiteData();
  } else {
    OhosWebViewDataCleaner.clearResourceCache();
  }
}

export class HostPolicyWebView extends GYWebView {
  private readonly policy: WindowPolicyController = new WindowPolicyController();
  windowPolicyController(): WindowPolicyController { return this.policy; }
  fullscreenPolicy(width: number, height: number): FullscreenWindowPolicy {
    return { enterLayoutFullscreen: true };
  }
}

// 宿主与 Web HAR 从同一精确版本解析 shared，实际图另核 lock/installed package。
export const windowPolicyController: WindowPolicyController = WindowPolicyController.shared;
