import { webview } from '@kit.ArkWeb';

export interface CacheWebParams {
  controller: webview.WebviewController;
  ready: () => void;
}

@Builder
export function cacheWeb(params: CacheWebParams) {
  Web({ src: '', controller: params.controller })
    .width(1).height(1).opacity(0).focusable(false)
    .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
    .javaScriptAccess(false)
    .onControllerAttached(() => params.ready())
}
