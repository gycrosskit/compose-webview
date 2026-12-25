import { ComponentContent } from '@ohos.arkui.node';
import { cacheWeb, CacheWebParams } from './CacheWeb';
import { deviceInfo } from '@kit.BasicServicesKit';
import { webview } from '@kit.ArkWeb';

// 低版本实例方法也清理全应用缓存，但系统要求调用方已绑定 Web 节点。
const attachedControllers = new Set<webview.WebviewController>();

export function trackCacheController(controller: webview.WebviewController, attached: boolean): void {
  if (deviceInfo.sdkApiVersion >= 18) return;
  if (attached) attachedControllers.add(controller);
  else attachedControllers.delete(controller);
}

/**
 * 清理应用共享的默认 ArkWeb 数据。
 * 宿主在 UI 线程、Web 组件加载后调用，并负责清理时机与自身账号/缓存。
 * Cookie 与 WebStorage 使用默认非隐私存储；不承诺隐私模式清理。
 * 取消等待或销毁宿主不能撤销已发起的系统删除。
 */
export class OhosWebViewDataCleaner {
  /** 非 Web 页面从当前窗口调用。旧系统没有已挂载实例时，短暂挂载一个空白节点。 */
  static async clearFromUI(ui: UIContext, scope: 'resource' | 'website'): Promise<void> {
    if (deviceInfo.sdkApiVersion >= 18 || attachedControllers.size > 0) {
      if (scope === 'website') await OhosWebViewDataCleaner.clearWebsiteData();
      else OhosWebViewDataCleaner.clearResourceCache();
      return;
    }
    const overlay = ui.getOverlayManager();
    const controller = new webview.WebviewController();
    let timer: number = -1;
    let content: ComponentContent<CacheWebParams> | undefined;
    let mounted = false;
    try {
      await new Promise<void>((resolve, reject) => {
        timer = setTimeout(() => reject(new Error('Web attach timed out')), 5000);
        content = new ComponentContent<CacheWebParams>(ui, wrapBuilder(cacheWeb), { controller, ready: () => resolve() });
        overlay.addComponentContent(content);
        mounted = true;
      });
      controller.removeCache(true);
    } finally {
      clearTimeout(timer);
      if (content) {
        try { if (mounted) overlay.removeComponentContent(content); }
        finally { content.dispose(); }
      }
    }
    // Cookie 删除可能长时间等待回执，不应继续占用临时节点。
    if (scope === 'website') await OhosWebViewDataCleaner.clearSiteStorage();
  }

  /** 删除内存与磁盘资源缓存，保留 Cookie 和网站存储；系统异常原样抛出。 */
  static clearResourceCache(): void {
    if (deviceInfo.sdkApiVersion >= 18) {
      webview.WebviewController.removeAllCache(true);
      return;
    }
    const controller = Array.from(attachedControllers)[0];
    if (!controller) throw new Error('Cache cleanup requires an attached Web component');
    controller.removeCache(true);
  }

  /**
   * 依次清理资源缓存、Cookie 与 WebStorage；任一步失败即 reject，不回报成功。
   * 等待 Cookie 删除完成；缓存与 WebStorage 无完成回调，仅确认系统 API 已返回，
   * 不证明业务退出、持久化完成或所有内核数据类型均已删除。
   */
  static async clearWebsiteData(): Promise<void> {
    OhosWebViewDataCleaner.clearResourceCache();
    await OhosWebViewDataCleaner.clearSiteStorage();
  }

  private static async clearSiteStorage(): Promise<void> {
    await webview.WebCookieManager.clearAllCookies();
    webview.WebStorage.deleteAllData();
  }
}
