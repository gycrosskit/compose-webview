const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const os = require('node:os');
const childProcess = require('node:child_process');
const crypto = require('node:crypto');
const devEco = process.env.WEBVIEW_DEVECO_HOME || '/Applications/DevEco-Studio.app/Contents';
const ts = require(process.env.TYPESCRIPT_PATH || path.join(devEco, 'sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const harArgument = process.argv.indexOf('--har');
const mediaIntegration = process.argv.includes('--media-integration');
if (mediaIntegration && !process.env.WEBVIEW_MEDIA_SOURCE) throw Error('--media-integration requires WEBVIEW_MEDIA_SOURCE');
const systemActionsVersion = '1.1.5';
const webviewVersion = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../webview-native/oh-package.json5'), 'utf8')).version;
for (const manifest of ['../webview-native/oh-package.json5', '../verification-consumer/consumer/oh-package.json5']) {
  assert.equal(JSON.parse(fs.readFileSync(path.resolve(__dirname, manifest), 'utf8')).dependencies['@gycrosskit/system-actions-native'],
    systemActionsVersion, `${manifest} must use the same exact WindowPolicy owner version`);
}
let root = path.resolve(__dirname, '../webview-native/src/main/ets');
if (harArgument >= 0) {
  const extracted = fs.mkdtempSync(path.join(os.tmpdir(), 'gy-webview-har-'));
  process.on('exit', () => fs.rmSync(extracted, { recursive: true, force: true }));
  childProcess.execFileSync('tar', ['-xf', path.resolve(process.argv[harArgument + 1]), '-C', extracted]);
  const manifest = JSON.parse(fs.readFileSync(path.join(extracted, 'package/oh-package.json5'), 'utf8'));
  assert.equal(manifest.dependencies['@gycrosskit/system-actions-native'],
    systemActionsVersion, 'actual HAR must retain the exact Registry dependency');
  assert.equal(manifest.version, webviewVersion, 'actual HAR must match the exact source candidate version');
  assert.equal(manifest.overrides, undefined, 'actual HAR must not retain task overrides');
  root = path.join(extracted, 'package/src/main/ets');
}
const deferred = () => { let resolve, reject; const promise = new Promise((r, j) => { resolve = r; reject = j; }); return { promise, resolve, reject }; };
let nextJavascript = null;
let permission = null;
let selectedFile = null;
let capture = null;
let fileSize = 16;
let captureHeaderValid = true;
const deletedFiles = [];
let fileOpens = 0;
let failNextLoad = false;
const dataCleaningCalls = [];
let dataCleaningFailure = null;
let cookieDeletion = null;
class Port {
  closed = false;
  close() { this.closed = true; }
  onMessageEvent(callback) { this.callback = callback; }
  message(message) { this.callback?.(message); }
}
class Controller {
  static removeAllCache(disk) {
    dataCleaningCalls.push(['cache', disk]);
    if (dataCleaningFailure === 'cache') throw new Error('cache failed');
  }
  deletedProxyNames = [];
  deleteJavaScriptRegister(name) { this.deletedProxyNames.push(name); }
  loads = []; data = []; refreshes = 0; url = 'https://trusted.test/page'; ports = []; deliveries = []; scripts = []; scriptContext = null;
  loadUrl(url, headers) { if (failNextLoad) { failNextLoad = false; throw new Error('first load rejected'); } this.loads.push({ url, headers }); this.url = url; }
  loadData(...args) { if (failNextLoad) { failNextLoad = false; throw new Error('first load rejected'); } this.data.push(args); }
  getUrl() { return this.url; }
  getLastJavascriptProxyCallingFrameUrl() { return this.callingFrameUrl || this.url; }
  getUserAgent() { return 'ArkWeb'; }
  setCustomUserAgent(value) { this.userAgent = value; }
  runJavaScript(source) { this.lastScript = source; this.scripts.push(source); const task = nextJavascript; nextJavascript = null; const execute = () => { if (this.scriptContext) { const result = vm.runInNewContext(source, this.scriptContext); if (source.includes('__GY_WEBVIEW_PAGE_MESSAGE_REPLY__')) return JSON.stringify(result); } return 'null'; }; if (task?.deferExecution) return task.promise.then(execute); let result; try { result = execute(); } catch (error) { return Promise.reject(error); } return task ? task.promise : Promise.resolve(result); }
  createWebMessagePorts() { const ports = [new Port(), new Port()]; this.ports.push(ports); return ports; }
  postMessage(name, ports, origin) { this.deliveries.push({ name, ports, origin }); }
  accessBackward() { return true; } accessForward() { return false; }
  stops = 0; inactiveCalls = 0; mediaStops = 0;
  stop() { this.stops++; } stopAllMedia() { this.mediaStops++; } closeAllMediaPresentations() {} onInactive() { this.inactiveCalls++; } onActive() {} refresh() { this.refreshes++; } backward() {} forward() {}
}
const contexts = [];
const environmentCallbacks = new Map(); let nextEnvironmentId = 0;
const applicationContext = {
  on(name, callback) { const id = ++nextEnvironmentId; environmentCallbacks.set(id, callback); return id; },
  async off(name, id) { environmentCallbacks.delete(id); },
};
let permissionStatus = 2;
let permissionStatuses = null, requestedPermissions = [], captureChoice = null;
let pngPacking = null, pngValid = true, pngReleased = 0, pngCleanupFailure = null;
let pickerCalls = [];
let permissionCalls = 0;
const permissionDialogs = [];
let dialogClosing = null;
let dialogFailure = null;
const flushNativeCallbacks = () => new Promise(resolve => setImmediate(resolve));
class BaseView {
  getUIContext() { return { getPromptAction: () => ({ showActionMenu: options => { captureChoice.options = options; return captureChoice.promise; }, openCustomDialog: content => { if (dialogFailure === 'open') throw new Error('native dialog open failed'); permissionDialogs.push(content); return Promise.resolve(); }, closeCustomDialog: content => { if (dialogFailure === 'close') throw new Error('native dialog close failed'); return (dialogClosing ? dialogClosing.promise : Promise.resolve()).then(() => { content.closed = true; }); } }), getHostContext: () => ({ cacheDir: "/cache", config: { fontSizeScale: 1, colorMode: 1, language: 'zh' }, getApplicationContext: () => applicationContext }), postFrameCallback: callback => contexts.push(callback) }; }
  setProp() { return false; } onDestroy() {} call() {}
}
const windowObject = { Orientation: { UNSPECIFIED: 0, AUTO_ROTATION_LANDSCAPE: 1 }, getLastWindow: async () => ({}) };
// 固定 API 12 枚举值，已与受控 CLT 26.0.0.851 核对；纯合同测试不读取本机 SDK 头文件。
const nativeErrorCodes = {
  ERR_TIMED_OUT: -7,
  ERR_CONNECTION_TIMED_OUT: -118,
  ERR_DNS_TIMED_OUT: -803,
  ERR_SSL_PROTOCOL_ERROR: -107,
  ERR_SSL_CLIENT_AUTH_CERT_NEEDED: -110,
  ERR_NO_SSL_VERSIONS_ENABLED: -112,
  ERR_SSL_VERSION_OR_CIPHER_MISMATCH: -113,
  ERR_SSL_RENEGOTIATION_REQUESTED: -114,
  ERR_BAD_SSL_CLIENT_AUTH_CERT: -117,
  ERR_SSL_NO_RENEGOTIATION: -123,
  ERR_SSL_DECOMPRESSION_FAILURE_ALERT: -125,
  ERR_SSL_BAD_RECORD_MAC_ALERT: -126,
  ERR_SSL_CLIENT_AUTH_PRIVATE_KEY_ACCESS_DENIED: -134,
  ERR_SSL_CLIENT_AUTH_CERT_NO_PRIVATE_KEY: -135,
  ERR_SSL_CLIENT_AUTH_SIGNATURE_FAILED: -141,
  ERR_SSL_HANDSHAKE_NOT_COMPLETED: -148,
  ERR_SSL_BAD_PEER_PUBLIC_KEY: -149,
  ERR_SSL_PINNED_KEY_NOT_IN_CERT_CHAIN: -150,
  ERR_CLIENT_AUTH_CERT_TYPE_UNSUPPORTED: -151,
  ERR_SSL_DECRYPT_ERROR_ALERT: -153,
  ERR_SSL_SERVER_CERT_CHANGED: -156,
  ERR_SSL_UNRECOGNIZED_NAME_ALERT: -159,
  ERR_SSL_CLIENT_AUTH_CERT_BAD_FORMAT: -164,
  ERR_SSL_SERVER_CERT_BAD_FORMAT: -167,
  ERR_SSL_OBSOLETE_CIPHER: -172,
  ERR_SSL_CLIENT_AUTH_NO_COMMON_ALGORITHMS: -177,
  ERR_SSL_KEY_USAGE_INCOMPATIBLE: -181,
  ERR_CERT_COMMON_NAME_INVALID: -200,
  ERR_CERT_DATE_INVALID: -201,
  ERR_CERT_AUTHORITY_INVALID: -202,
  ERR_SSL_OBSOLETE_VERSION_OR_CIPHER: -218,
  ERR_CERT_END: -219,
};
const deviceInfo = {sdkApiVersion: 22};
const mocks = {
  '@kit.BasicServicesKit': {deviceInfo},
  '@kit.PerformanceAnalysisKit': { hilog: { debug() {} } },
  '@kit.MediaKit': { media: { createAVMetadataExtractor: async () => ({ fetchMetadata: async () => ({ mimeType: 'video/mp4' }), release: async () => {} }) } },
  '@kit.CryptoArchitectureKit': { cryptoFramework: { createRandom: () => ({ generateRandomSync: size => ({ data: crypto.randomBytes(size) }) }) } },
  '@kit.ArkData': { uniformTypeDescriptor: { UniformDataType: { IMAGE: 'image', VIDEO: 'video' }, getUniformDataTypeByFilenameExtension: value => value, getUniformDataTypeByMIMEType: value => value, getTypeDescriptor: value => { const types = { '.pdf': 'application/pdf', '.jpg': 'image/jpeg', '.png': 'image/png', '.mp4': 'video/mp4', 'image/jpeg': 'image/jpeg', 'image/png': 'image/png', 'video/mp4': 'video/mp4' }; const mime = types[value] || ''; return { mimeTypes: mime ? [mime] : [], belongsTo: kind => mime.startsWith(kind + '/') }; } } },
  '@kit.MediaLibraryKit': { photoAccessHelper: { PhotoSelectOptions: class {}, PhotoViewMIMETypes: { IMAGE_TYPE: 'image/*', VIDEO_TYPE: 'video/*', IMAGE_VIDEO_TYPE: '*/*' }, PhotoViewPicker: class { select(options) { pickerCalls.push(['photo', options]); return selectedFile.promise; } } } },
  '@kit.CameraKit': { camera: { CameraPosition: { CAMERA_POSITION_BACK: 1 } }, cameraPicker: { PickerMediaType: { PHOTO: 'photo', VIDEO: 'video' }, pick: (context, types, profile) => { capture.profile = profile; capture.types = types; return capture.promise; } } },
  '@kit.ImageKit': { image: { createImageSource: () => ({ release: async () => { pngReleased++; if (pngCleanupFailure === 'source') throw Error('source release'); } }), createImagePacker: () => ({ packToFile: (_source, fd, options) => { assert.equal(options.format, 'image/png'); pngPacking.fd = fd; return pngPacking.promise; }, release: async () => { pngReleased++; if (pngCleanupFailure === 'packer') throw Error('packer release'); } }) } },
  '@kit.ArkTS': { url: { URL }, util: { generateRandomUUID: secure => secure ? crypto.randomUUID() : 'test-capture', TextEncoder: class { encodeInto(value) { return new TextEncoder().encode(value); } } } },
  '@kuikly-open/render': { KuiklyRenderBaseView: BaseView },
  '@ohos.arkui.node': { ComponentContent: class { constructor(ui, builder, options) { this.options = options; } dispose() { this.disposed = true; } } },
  './CacheWeb': { cacheWeb() {} },
  './WebPermissionDialog': { createWebPermissionDialog() {} },
  '@kit.ArkWeb': { WebNetErrorList: nativeErrorCodes, webview: { WebviewController: Controller,
    WebCookieManager: { clearAllCookies: () => { dataCleaningCalls.push(['cookies']); return cookieDeletion.promise; } },
    WebStorage: { deleteAllData: () => { dataCleaningCalls.push(['storage']); if (dataCleaningFailure === 'storage') throw new Error('storage failed'); } },
  } },
  '@kit.ArkUI': { window: windowObject, FrameCallback: class {} },
  '@kit.AbilityKit': { ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1 } }, abilityAccessCtrl: { GrantStatus: { PERMISSION_GRANTED: 0 }, PermissionStatus: { GRANTED: 0, NOT_DETERMINED: 1, DENIED: -1, RESTRICTED: 3 }, createAtManager: () => ({ checkAccessTokenSync: (token, name) => { assert.equal(token, 42); return permissionStatuses[name]; },
    getSelfPermissionStatus: name => { assert.ok(deviceInfo.sdkApiVersion >= 20); return permissionStatuses?.[name] ?? permissionStatus; }, requestPermissionsFromUser: (_context, names) => { permissionCalls++; requestedPermissions = Array.from(names); return permission.promise; } }) } },
  '@kit.CoreFileKit': { fileIo: { OpenMode: { CREATE: 1, READ_WRITE: 2, READ_ONLY: 0 }, openSync: path => { fileOpens++; return { fd: path }; }, closeSync() {}, statSync: () => ({ size: fileSize }), readSync: (fd, buffer) => { const bytes = new Uint8Array(buffer); if (String(fd).endsWith('.png')) { if (pngValid) bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]); return 8; } if (captureHeaderValid) { if (String(fd).endsWith('.mp4')) { bytes.set([0x66, 0x74, 0x79, 0x70], 4); } else bytes.set([0xff, 0xd8, 0xff]); } return 12; }, unlinkSync: path => deletedFiles.push(path) }, fileUri: { FileUri: class { constructor(uri) { this.name = uri.split('/').at(-1); } }, getUriFromPath: path => 'file://' + path }, picker: { DocumentSelectOptions: class {}, DocumentViewPicker: class { select(options) { pickerCalls.push(['document', options]); return selectedFile.promise; } } } },
  './WebViewComponent': { createGYWebView() {} },
};
// 与系统异步文件 API 契约一致，保留已有计数和数据替身。
const asyncFileIo = mocks['@kit.CoreFileKit'].fileIo;
asyncFileIo.open = async uri => asyncFileIo.openSync(uri);
const pickerCloses = [];
asyncFileIo.close = async file => { pickerCloses.push(file.fd); asyncFileIo.closeSync(file); if (pngCleanupFailure === 'close' && String(file.fd).endsWith('.png')) throw Error('close'); };
asyncFileIo.stat = async fd => asyncFileIo.statSync(fd);
asyncFileIo.read = async (fd, buffer) => asyncFileIo.readSync(fd, buffer);
asyncFileIo.WhenceType = { SEEK_SET: 0 };
const pickerSeeks = [];
asyncFileIo.lseek = (fd, offset, whence) => { pickerSeeks.push([fd, offset, whence]); return 0; };
// 使用组件真实 Window owner，替身仅隔离系统 Window/ArkWeb。
const policySource = process.env.WEBVIEW_WINDOW_POLICY_SOURCE || path.resolve(__dirname,
  '../webview-native/oh_modules/@gycrosskit/system-actions-native/src/main/ets/WindowPolicy.ets');
const policyExports = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync(policySource, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText, { exports: policyExports, require: name => mocks[name] });
mocks['@gycrosskit/system-actions-native'] = policyExports;
let attachTimeout;
const cache = {};
function load(file) {
  if (cache[file]) return cache[file];
  const source = fs.readFileSync(path.join(root, file), 'utf8');
  const compiled = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS, experimentalDecorators: true } }).outputText;
  const exports = {};
  vm.runInNewContext(compiled, { exports, require: name => name === './OhosWebViewDataCleaner' ? load('OhosWebViewDataCleaner.ets') : name === './WebViewWire' ? load('WebViewWire.ts') : mocks[name],
    SslError: { Invalid: 0, HostMismatch: 1, DateInvalid: 2, Untrusted: 3 },
    Observed: value => value, wrapBuilder: value => value, $r: name => name, ProtectedResourceType: { VIDEO_CAPTURE: 'video', AUDIO_CAPTURE: 'audio' },
    FileSelectorMode: { FileOpenMultipleMode: 1 }, console, Set, Map, Promise,
    setTimeout: file === 'OhosWebViewDataCleaner.ets' ? (fn, ms) => { assert.equal(ms, 5000); attachTimeout = fn; return 1; } : setTimeout,
    clearTimeout, WebResourceResponse: class { setResponseCode() {} setReasonMessage() {} setResponseData() {} },
  }, { filename: file });
  cache[file] = exports; return exports;
}
const wire = load('WebViewWire.ts');
for (const [code, reason] of [[-200, 'CERTIFICATE_HOST_MISMATCH'], [-201, 'CERTIFICATE_DATE_INVALID'],
  [-202, 'CERTIFICATE_UNTRUSTED'], [-107, 'TLS_HANDSHAKE_FAILED'], [-148, 'TLS_HANDSHAKE_FAILED'],
  ...[-112, -113, -172, -218].map(code => [code, 'TLS_VERSION_OR_CIPHER_MISMATCH']), [-207, undefined], [-8, undefined]]) {
  assert.equal(wire.networkSslReason(code), reason);
}
for (const [code, reason] of [[0, undefined], [1, 'CERTIFICATE_HOST_MISMATCH'], [2, 'CERTIFICATE_DATE_INVALID'], [3, 'CERTIFICATE_UNTRUSTED'], [99, undefined]])
  assert.equal(wire.certificateSslReason(code), reason);
for (const origins of [[], ['http://allowed.test:80']]) {
  const policy = {allowedHttpOrigins: origins};
  assert.equal(wire.httpRequestAllowed('http://allowed.test/a', policy), origins.length > 0);
  for (const target of ['http://other.test', 'http://allowed.test:81', 'http://user@allowed.test']) assert.equal(wire.httpRequestAllowed(target, policy), false);
  assert.equal(wire.httpRequestAllowed('https://other.test/a', policy), true);
}
assert.equal(wire.httpRequestAllowed('http://legacy.test', {}), true);
for (const code of [-7, -118, -803]) assert.equal(wire.networkErrorKind(code), 'TIMEOUT');
for (const code of [-107, -113, -148, -200, -202, -218]) assert.equal(wire.networkErrorKind(code), 'SSL');
for (const code of [-8, -100, -105, -106, -219, -1001, 12345]) assert.equal(wire.networkErrorKind(code), 'NETWORK');
{
  const source = fs.readFileSync(path.join(root, 'WebViewComponent.ets'), 'utf8');
  const failures = [];
  const view = { isRenderActive: token => token === 1, fail: (...args) => failures.push(args) };
  const callback = vm.runInNewContext(source.match(/\.onErrorReceive\((.*)\)/)[1], {view, token: 1, networkErrorKind: wire.networkErrorKind, networkSslReason: wire.networkSslReason});
  for (const [code, kind] of [[-7, 'TIMEOUT'], [-118, 'TIMEOUT'], [-107, 'SSL'], [-8, 'NETWORK']]) {
    const error = {getErrorCode: () => code, getErrorInfo: () => 'native detail'};
    callback({request: {isMainFrame: () => false}, error});
    const count = failures.length;
    callback({request: {isMainFrame: () => true}, error});
    assert.equal(failures.length, count + 1);
    assert.deepEqual(Array.from(failures.at(-1)), [kind, 'native detail', code, undefined, wire.networkSslReason(code)]);
  }
  assert.equal(failures.length, 4, 'subresource errors never fail the main document');
}

{
  const source = fs.readFileSync(path.join(root, 'WebViewComponent.ets'), 'utf8');
  for (const verify of [undefined, true, false]) for (const active of [true, false]) for (const code of [0, 1, 2, 3]) {
    const calls = [];
    const failures = [];
    const view = { isRenderActive: () => active, settings: () => ({verifyServerCertificate: verify}), fail: (...args) => { calls.push('fail'); failures.push(args); } };
    const callback = vm.runInNewContext(source.match(/\.onSslErrorEventReceive\((.*)\)/)[1], {view, token: 1, certificateSslReason: wire.certificateSslReason});
    callback({error: code, handler: {handleConfirm: () => calls.push('confirm'), handleCancel: () => calls.push('cancel')}});
    assert.deepEqual(calls, active && verify === false ? ['confirm'] : active ? ['cancel', 'fail'] : ['cancel']);
    if (failures.length) assert.deepEqual(Array.from(failures[0]), ['SSL', 'TLS certificate rejected', code, undefined, wire.certificateSslReason(code)]);
  }
}

  const httpTrust = { trustedOrigins: { urls: ['http://shop.test:8080'], trustedHostSuffixes: ['jd.com'] } };
  assert.equal(wire.trusted('http://shop.test:8080/page', httpTrust), true);
  assert.equal(wire.trusted('http://m.jd.com/', httpTrust), true);
  assert.equal(wire.trusted('http://jd.com.evil.test/', httpTrust), false);
  assert.equal(wire.trusted('http://m.jd.com/', { trustedOrigins: { urls: [], trustedHostSuffixes: ['jd.com'] } }), true);
function request(overrides = {}) {
  return { content: { type: 'url', url: 'https://trusted.test/page', additionalHeaders: {} },
    settings: { javaScriptEnabled: false }, security: { trustedOrigins: { urls: ['https://trusted.test'], trustedHostSuffixes: [] }, appBridgeEnabled: false, pageBridgeEnabled: false, fileChooserEnabled: false, mediaCaptureEnabled: false },
    scripts: [], blockedResourceRules: [], navigationPolicy: { allowedSchemes: ['https'], blockedRules: [], allowNewWindows: false }, ...overrides };
}
const encoded = value => JSON.stringify(value);
for (const value of ['false', 0, null])
  assert.throws(() => wire.decodeRequest(encoded(request({settings: {verifyServerCertificate: value}}))), /Invalid setting/);
assert.equal(wire.decodeRequest(encoded(request({settings: {verifyServerCertificate: false}}))).settings.verifyServerCertificate, false);
const requestForNavigation = (value, gesture = true, method = 'GET', redirect = false) => ({
  getRequestUrl: () => value, isMainFrame: () => true, isRequestGesture: () => gesture,
  getRequestMethod: () => method, isRedirect: () => redirect
});
(async () => {
  for (const invalid of [null, 'http://allowed.test', ['https://allowed.test'], ['http://user@allowed.test']])
    assert.throws(() => wire.decodeRequest(encoded(request({allowedHttpOrigins: invalid}))), /Invalid HTTP origins/);
  assert.equal(wire.decodeRequest(encoded(request({allowedHttpOrigins: []}))).allowedHttpOrigins.length, 0);
  const httpPolicy = request({allowedHttpOrigins: ['http://allowed.test'], navigationPolicy: {allowedSchemes: ['http', 'https'], blockedRules: [], allowNewWindows: false}});
  assert.equal(wire.navigationAllowed('http://allowed.test/a', true, httpPolicy), true);
  assert.equal(wire.navigationAllowed('http://other.test/a', true, httpPolicy), false);

  const { OhosWebViewDataCleaner } = load('OhosWebViewDataCleaner.ets');
  await OhosWebViewDataCleaner.clearFromUI({}, 'resource');
  assert.deepEqual(dataCleaningCalls.splice(0), [['cache', true]], 'resource cleanup preserves cookies and storage');
  dataCleaningFailure = 'cache';
  assert.throws(() => OhosWebViewDataCleaner.clearResourceCache(), /cache failed/);
  assert.deepEqual(dataCleaningCalls.splice(0), [['cache', true]]);
  dataCleaningFailure = null;
  cookieDeletion = deferred();
  let websiteDeletionFinished = false;
  const websiteDeletion = OhosWebViewDataCleaner.clearWebsiteData().then(() => { websiteDeletionFinished = true; });
  assert.deepEqual(dataCleaningCalls, [['cache', true], ['cookies']]);
  await Promise.resolve();
  assert.equal(websiteDeletionFinished, false, 'wait for actual cookie completion');
  cookieDeletion.resolve(); await websiteDeletion;
  assert.deepEqual(dataCleaningCalls.splice(0), [['cache', true], ['cookies'], ['storage']]);
  for (const failedStep of ['cache', 'cookies', 'storage']) {
    dataCleaningFailure = failedStep;
    cookieDeletion = deferred();
    const failedDeletion = OhosWebViewDataCleaner.clearWebsiteData();
    if (failedStep === 'cookies') cookieDeletion.reject(new Error('cookies failed'));
    else cookieDeletion.resolve();
    await assert.rejects(failedDeletion, new RegExp(`${failedStep} failed`));
    const expected = [['cache', true], ['cookies'], ['storage']].slice(0, ['cache', 'cookies', 'storage'].indexOf(failedStep) + 1);
    assert.deepEqual(dataCleaningCalls.splice(0), expected, 'stop at failed step without claiming completion');
  }
  dataCleaningFailure = null;

  const standard = request();
  assert.equal(wire.decodeRequest(encoded(request({pageMessageChannels: []}))).pageMessageChannels.length, 0);
  assert.equal(wire.decodeRequest(encoded(request({pageMessageChannels: ['earlyChannel']}))).pageMessageChannels[0], 'earlyChannel');
  for (const invalid of [true, 'earlyChannel', [1], ['earlyChannel', 'earlyChannel'], ['location'], ['GYWebViewPageMessageNative'], ['bad-name'], Array.from({length: 17}, (_, index) => 'channel' + index)]) {
    assert.throws(() => wire.decodeRequest(encoded(request({pageMessageChannels: invalid}))), /Invalid page message channels/);
  }
  {
  const ChannelView = load('GYWebView.ets').GYWebView;
  deviceInfo.sdkApiVersion = 14;
  {
    const a = new ChannelView(), b = new ChannelView();
    await assert.rejects(OhosWebViewDataCleaner.clearWebsiteData(), /attached Web/);
    assert.deepEqual(dataCleaningCalls, []);
    let node;
    const overlay = {
      addComponentContent(content) {
        node = content;
        content.options.controller.removeCache = disk => dataCleaningCalls.push(['temporary', disk]);
      },
      removeComponentContent(content) { assert.equal(content, node); content.removed = true; }
    };
    const ui = { getOverlayManager: () => overlay };
    const stalled = OhosWebViewDataCleaner.clearFromUI(ui, 'website');
    attachTimeout();
    await assert.rejects(stalled, /attach timed out/);
    assert.ok(node.removed && node.disposed);
    node.options.ready();
    await Promise.resolve();
    assert.deepEqual(dataCleaningCalls, [], 'late attachment cannot delete site data');
    const resource = OhosWebViewDataCleaner.clearFromUI(ui, 'resource');
    assert.deepEqual(dataCleaningCalls, []);
    node.options.ready();
    await resource;
    assert.ok(node.removed && node.disposed);
    assert.deepEqual(dataCleaningCalls.splice(0), [['temporary', true]]);
    cookieDeletion = deferred();
    const all = OhosWebViewDataCleaner.clearFromUI(ui, 'website');
    node.options.ready();
    await new Promise(resolve => setImmediate(resolve));
    assert.ok(node.removed && node.disposed, 'release temporary Web before cookie callback');
    assert.deepEqual(dataCleaningCalls.splice(0), [['temporary', true], ['cookies']]);
    cookieDeletion.resolve(); await all;
    assert.deepEqual(dataCleaningCalls.splice(0), [['storage']]);
    const failed = OhosWebViewDataCleaner.clearFromUI(ui, 'website');
    node.options.controller.removeCache = () => { throw Error('cache failed'); };
    node.options.ready();
    await assert.rejects(failed, /cache failed/);
    assert.ok(node.removed && node.disposed);
    assert.deepEqual(dataCleaningCalls, []);
    for (const view of [a,b]) {
      view.setProp('request', encoded(request())); view.onControllerAttached();
      view.controller.removeCache = disk => dataCleaningCalls.push([view === a ? 'a' : 'b', disk]);
    }
    await OhosWebViewDataCleaner.clearFromUI({}, 'resource');
    const oldToken = a.renderToken;
    a.setProp('request', encoded(request({settings:{javaScriptEnabled:false}})));
    OhosWebViewDataCleaner.clearResourceCache();
    assert.deepEqual(dataCleaningCalls.splice(0), [['a',true], ['b',true]]);
    b.renderExited();
    assert.throws(() => OhosWebViewDataCleaner.clearResourceCache(), /attached Web/);
    a.onControllerAttached(oldToken);
    assert.throws(() => OhosWebViewDataCleaner.clearResourceCache(), /attached Web/);
    a.onControllerAttached();
    a.controller.removeCache = disk => dataCleaningCalls.push(['replacement', disk]);
    b.onDestroy();
    OhosWebViewDataCleaner.clearResourceCache();
    assert.deepEqual(dataCleaningCalls.splice(0), [['replacement',true]]);
    a.onDestroy();
    assert.throws(() => OhosWebViewDataCleaner.clearResourceCache(), /attached Web/);
  }
  {
    const view = new ChannelView(), events = [];
    view.setProp('onEvent', event => events.push(event));
    view.setProp('request', encoded(request())); view.onControllerAttached();
    const camera = 'ohos.permission.CAMERA', mic = 'ohos.permission.MICROPHONE';
    permissionStatuses = {[camera]: -1, [mic]: -1};
    view.explainCapture = async () => true;
    const authorize = () => view.authorizeCapture({applicationInfo:{accessTokenId:42}}, [camera,mic], () => true, false);
    for (const permissions of [[mic,mic], [mic,'foreign'], [camera]]) {
      permission = {promise: Promise.resolve({permissions, authResults:[-1,0]})};
      assert.equal(await authorize(), false);
    }
    const settings = () => events.filter(event => event.type === 'permissionSettingsRequired');
    for (const shown of [undefined, false, true]) {
      permissionStatuses[mic] = -1;
      const permissions = permissionStatuses[camera] === 0 ? [mic] : [mic,camera];
      const result = {permissions, authResults: permissions.map(name => name === mic ? -1 : 0)};
      if (shown !== undefined) result.dialogShownResults = [shown];
      permission = {promise: Promise.resolve(result)};
      const count = settings().length;
      assert.equal(await authorize(), false);
      assert.equal(settings().length, count, 'no settings prompt on first denial');
      const calls = permissionCalls;
      assert.equal(await authorize(), false);
      assert.equal(permissionCalls, calls, 'retry offers settings without another system request');
      assert.deepEqual(Array.from(settings()[count].permissions), ['MICROPHONE']);
      permissionStatuses[camera] = 0; permissionStatuses[mic] = 0;
      assert.equal(await authorize(), true, 'actual grant clears the prior denial');
    }
    permissionStatuses[mic] = -1;
    permission = {promise: Promise.resolve({permissions:[mic], authResults:[0]})};
    assert.equal(await authorize(), false, 'stale permission receipt cannot authorize');
    assert.deepEqual(requestedPermissions, [mic]);
    permission = deferred();
    const pending = authorize();
    await Promise.resolve();
    permissionStatuses[mic] = 0;
    permission.resolve({permissions:[mic], authResults:[0]});
    assert.equal(await pending, true);
    assert.equal(await authorize(), true);
    permissionStatuses = null; permission = null; view.onDestroy();
  }
  deviceInfo.sdkApiVersion = 22;
  for (const enabled of [undefined, false, true]) {
    const local = new ChannelView(); local.setProp('request', encoded(request({settings: {allowFileAccess: enabled}})));
    const resource = target => ({getRequestUrl: () => target, isMainFrame: () => false});
    assert.equal(local.interceptResource(resource('file:///data/storage/el2/base/files/image.png')) === null, enabled === true);
    assert.notEqual(local.interceptResource(resource('content://private/file')), null);
    assert.notEqual(local.interceptResource(resource('resource://private/file')), null);
    assert.equal(wire.navigationAllowed('file:///data/storage/el2/base/files/page.html', true, local.request), false, 'file flag cannot grant top-level navigation');
    local.setProp('request', encoded(request({settings: {allowFileAccess: true}, blockedResourceRules: [{type:'contains',value:'image.png'}]})));
    assert.notEqual(local.interceptResource(resource('file:///data/storage/el2/base/files/image.png')), null, 'explicit resource block still wins');
    local.onDestroy();
  }

  // 执行生产 component build 方法；替身只隔离 ArkUI Web 属性，不重写 SDK API 分支。
  const componentSource = fs.readFileSync(path.join(root, 'WebViewComponent.ets'), 'utf8');
  const componentTail = componentSource.split('struct GYWebViewComponent {')[1];
  const buildMethod = componentTail.slice(componentTail.indexOf('  build()')).trim().slice(0, -1);
  const liveMethod = componentTail.match(/  private live\(\): boolean \{[^\n]+/)[0];
  const factorySource = ts.transpileModule('exports.Direct=class {constructor(view){this.renderView=view;this.renderToken=view.renderToken;this.controller=view.controller;}'+liveMethod+buildMethod+'};', {compilerOptions: {module: ts.ModuleKind.CommonJS,target: ts.ScriptTarget.ES2020}}).outputText;
  const directExports = {}; let nativeWeb;
  vm.runInNewContext(factorySource, {exports: directExports, deviceInfo, Web: () => nativeWeb});
  for (const api of [14, 15, 22]) for (const channels of [undefined, [], ['earlyChannel']]) {
    deviceInfo.sdkApiVersion = api;
    for (const bad of ["throw new Error('isolated script failure');", "const = ;"]) {
      const view = new ChannelView(); view.setProp('request', encoded(request({settings: {javaScriptEnabled: true}, pageMessageChannels: channels,
        security: {...standard.security, pageBridgeEnabled: true}, scripts: [
          {id: 'failed', source: bad, injectionTime: 'DOCUMENT_START', onlyForTrustedMainFrame: true},
          {id: 'later', source: 'window.channelAlreadyReady=!!window.earlyChannel;window.laterInitialization=true;', injectionTime: 'DOCUMENT_START', onlyForTrustedMainFrame: true}
        ]}))); view.onControllerAttached();
      const calls = []; let selectedScripts;
      const direct = new directExports.Direct(view);
      nativeWeb = {webViewAttributes() {return this;}, javaScriptProxy() {return this;}, javaScriptOnDocumentStart(scripts) {calls.push('legacy');selectedScripts = scripts;return this;}, runJavaScriptOnDocumentStart(scripts) {calls.push('ordered');selectedScripts = scripts;return this;}}; direct.build();
      assert.deepEqual(calls, [channels?.length && api >= 15 ? 'ordered' : 'legacy'], 'exactly one native injection API');
      const listeners = {}; const page = {addEventListener: (name, callback) => {listeners[name] = callback;}}; page.top = page;
      page.GYWebViewPageMessageNative = {pageMessageBootstrap: view.pageMessageBootstrap.bind(view), pageMessagePost: view.pageMessagePost.bind(view), pageMessageRevoke: view.pageMessageRevoke.bind(view)};
      const context = {window: page, URL, location: new URL('https://trusted.test/page'), document: {readyState: 'loading'}, crypto: crypto.webcrypto, Uint8Array, TextEncoder};
      const nativeScripts = calls[0] === 'ordered' ? selectedScripts : [...selectedScripts].sort((a,b) => a.script < b.script ? -1 : a.script > b.script ? 1 : 0);
      for (const item of nativeScripts) {try {vm.runInNewContext(item.script, context);} catch (_) {}}
      assert.equal(page.laterInitialization, true, 'independent ScriptItems retain later initialization after throw/syntax error');
      assert.ok(page.GYWebViewBridge, 'user parse error cannot discard Bridge');
      if (channels?.length) assert.equal(page.channelAlreadyReady, true, 'channel precedes dependent script');
      if (channels?.length) assert.ok(page.earlyChannel, 'bootstrap remains independent of user parse/error');
      view.setProp('request', encoded(request())); const staleCalls = []; nativeWeb = {webViewAttributes() {return this;}, javaScriptProxy() {return this;}, javaScriptOnDocumentStart() {staleCalls.push('legacy');return this;}, runJavaScriptOnDocumentStart() {staleCalls.push('ordered');return this;}}; direct.build();
      assert.equal(staleCalls.length, 0, 'old component cannot inject scripts belonging to a replacement owner'); view.onDestroy();
    }
  }

  const channelRequest = request({ settings: { javaScriptEnabled: true }, pageMessageChannels: ['earlyChannel'], scripts: [
    { id: 'early', source: "window.earlyChannel.postMessage('first');", injectionTime: 'DOCUMENT_START', onlyForTrustedMainFrame: true }
  ] });
  function channelPage(view, parent, address = 'https://trusted.test/page') {
    const listeners = {}; const page = { addEventListener: (name, callback) => { (listeners[name] ||= []).push(callback); },
      dispatchEvent: event => { for (const listener of listeners[event.type] || []) listener(event); } }; page.top = parent || page;
    page.GYWebViewPageMessageNative = { pageMessageBootstrap: view.pageMessageBootstrap.bind(view), pageMessagePost: view.pageMessagePost.bind(view), pageMessageRevoke: view.pageMessageRevoke.bind(view) };
    const context = { window: page, URL, location: new URL(address), document: {readyState: 'loading'}, crypto: crypto.webcrypto,
      Uint8Array, TextEncoder, addEventListener: page.addEventListener, Event: class { constructor(type) { this.type = type; } } };
    view.documentStartScripts().forEach(item => vm.runInNewContext(item.script, context)); return {page, context, listeners};
  }
  function channelOwner() {
    const view = new ChannelView(); const events = []; view.setProp('onEvent', event => events.push(event));
    view.setProp('request', encoded(channelRequest)); view.onControllerAttached(); const document = channelPage(view); view.controller.scriptContext = document.context;
    return {view, events, ...document};
  }
  const messages = events => events.filter(event => event.type === 'pageMessage');
  // 显式页面归属将后台与离页分开；真实首段脚本、nonce 与回复不依赖可见性。
  for (const initialBackground of [false, true]) {
    const view = new ChannelView(); const events = [];
    view.setProp('onEvent', event => events.push(event)); view.setProp('pageOwnerActive', true);
    view.setProp('visible', !initialBackground); view.setProp('request', encoded(channelRequest)); view.onControllerAttached();
    const document = channelPage(view); view.controller.scriptContext = document.context;
    assert.equal(messages(events).length, 1, 'owned background first script reaches native');
    const nonce = view.pageMessageNonce; const controller = view.controller;
    if (!initialBackground) view.setProp('visible', false);
    document.page.earlyChannel.postMessage('background read');
    assert.equal(messages(events).length, 2, 'owned background accepts subsequent message'); assert.equal(view.pageMessageNonce, nonce);
    const replies = []; const received = [];
    document.page.earlyChannel.onmessage = event => received.push(event.data);
    const task = deferred(); task.deferExecution = true; nextJavascript = task;
    view.call('replyPageMessage', encoded({replyId: messages(events)[0].replyId, data: 'same owner'}), value => replies.push(value.result));
    view.setProp('visible', true); task.resolve(); await flushNativeCallbacks();
    assert.deepEqual(replies, [true]); assert.deepEqual(received, ['same owner']);
    assert.equal(view.controller, controller); assert.equal(controller.refreshes, 0); assert.equal(view.pageMessageNonce, nonce);
    view.setProp('pageOwnerActive', false); document.page.earlyChannel.postMessage('left');
    assert.equal(messages(events).length, 2); assert.equal(view.pageMessageNonce, '');
    view.setProp('pageOwnerActive', true); document.page.earlyChannel.postMessage('reactivated');
    assert.equal(messages(events).length, 2, 'real leave permanently revokes initial capability'); view.onDestroy();
  }
  for (const revoke of ['leave', 'navigation', 'request', 'destroy']) {
    const owner = channelOwner(); owner.view.setProp('pageOwnerActive', true);
    const received = []; owner.page.earlyChannel.onmessage = event => received.push(event.data);
    const task = deferred(); task.deferExecution = true; nextJavascript = task;
    owner.view.call('replyPageMessage', encoded({replyId: messages(owner.events)[0].replyId, data: 'late'}), null);
    if (revoke === 'leave') { owner.view.setProp('pageOwnerActive', false); owner.view.setProp('pageOwnerActive', true); }
    else if (revoke === 'navigation') { owner.view.onPageBegin('https://trusted.test/next'); owner.context.location.href = 'https://trusted.test/next'; }
    else if (revoke === 'request') { owner.view.setProp('request', encoded(channelRequest)); owner.view.onControllerAttached(); const next = channelPage(owner.view); owner.view.controller.scriptContext = next.context; }
    else { owner.view.onDestroy(); owner.listeners.pagehide?.forEach(listener => listener()); }
    task.resolve(); await flushNativeCallbacks(); assert.deepEqual(received, [], `${revoke} rejects delayed reply delivery`); owner.view.onDestroy();
  }
  for (const declared of ['https://trusted.test', 'HTTPS://TRUSTED.TEST:443?q=a%20b#part']) {
    const view = new ChannelView(); const events = [];
    view.setProp('onEvent', event => events.push(event));
    const actual = new URL(declared).href;
    const declaredRequest = {...channelRequest, content: {type: 'url', url: declared}};
    view.setProp('request', encoded(declaredRequest)); view.onControllerAttached(); view.controller.url = actual;
    view.onPageBegin(actual); view.interceptNavigation(requestForNavigation(actual, false));
    const document = channelPage(view, null, actual); view.controller.scriptContext = document.context;
    assert.equal(messages(events).length, 1, 'normalized initial callbacks and bootstrap retain channel');
    const replies = []; const delivered = [];
    document.page.earlyChannel.onmessage = event => delivered.push(event.data);
    view.call('replyPageMessage', encoded({replyId: messages(events)[0].replyId, data: 'normalized reply'}), value => replies.push(value.result));
    await flushNativeCallbacks();
    assert.deepEqual(replies, [true]); assert.deepEqual(delivered, ['normalized reply']);
    for (const other of [actual + '/other', actual + '?extra', actual + '#next', 'https://user@trusted.test/']) {
      view.controller.url = other; document.page.earlyChannel.postMessage('different document');
      assert.equal(messages(events).length, 1, other);
    }
    view.onDestroy();
    const exact = new ChannelView(); exact.setProp('request', encoded({...declaredRequest, navigationPolicy: {...declaredRequest.navigationPolicy, allowedUrls: [declared]}}));
    exact.onControllerAttached(); exact.controller.url = actual;
    const denied = channelPage(exact, null, actual); denied.page.earlyChannel.postMessage('normalized policy bypass');
    assert.equal(exact.pageMessageNonce, '', 'raw allowedUrls does not authorize normalized actual URL'); exact.onDestroy();
  }
  const exactDocument = new ChannelView();
  const escaped = 'https://trusted.test/a%2Fb?q=a%20b&q=second#part';
  exactDocument.setProp('request', encoded({...channelRequest, content: {type: 'url', url: escaped}}));
  for (const other of [escaped.replace('%2F', '/'), escaped.replace('%2F', '%2f'), escaped.replace('%20', '+'),
    escaped.replace('q=a%20b&q=second', 'q=second&q=a%20b'), escaped.replace('/a', '/A'), escaped.replace('https://', 'https://user@')]) {
    assert.equal(exactDocument.isInitialPageMessageUrl(other), false, other);
  }
  exactDocument.setProp('request', encoded({...channelRequest, content: {type: 'url', url: 'https://trusted.test'}}));
  for (const other of ['https://trusted.test/?', 'https://trusted.test/#', 'https://trusted.test./'])
    assert.equal(exactDocument.isInitialPageMessageUrl(other), false, other);
  exactDocument.onDestroy();
  const first = channelOwner();
  assert.equal(first.page.earlyChannel.postMessage.toString().includes(first.view.pageMessageSecret), false, 'facade source does not disclose owner secret');
  assert.deepEqual(Object.keys(messages(first.events)[0]).sort(), ['channel', 'data', 'replyId', 'type'], 'wire event contains no capability');
  assert.equal(messages(first.events).length, 1, 'producer facade precedes declared first script and native page-ready');
  assert.equal(first.view.controller.deletedProxyNames.length, 0, 'initial load preserves registered proxy');
  first.view.onPageBegin('https://trusted.test/page'); first.view.interceptNavigation(requestForNavigation('https://trusted.test/page', false));
  assert.equal(first.view.controller.deletedProxyNames.length, 0, 'initial native callbacks preserve proxy');
  first.page.earlyChannel.postMessage('retained'); assert.equal(messages(first.events).length, 2, 'first native callbacks retain initial document');
  const iframe = channelPage(first.view, first.page); assert.equal(iframe.page.earlyChannel, undefined);
  first.view.pageMessagePost('forged', '0'.repeat(64), 'earlyChannel', 'own-iframe'); assert.equal(messages(first.events).length, 2);
  first.view.controller.callingFrameUrl = 'about:srcdoc'; first.page.earlyChannel.postMessage('parent-facade'); assert.equal(messages(first.events).length, 3, 'parent facade uses parent capability, as Android/WK');
  for (const params of ['null', 'invalid', '{}', encoded({replyId: 'unknown', data: 'reply'}), encoded({replyId: messages(first.events)[0].replyId, data: '界'.repeat(21846)})]) {
    const invalid = []; first.view.call('replyPageMessage', params, value => invalid.push(value.result)); assert.deepEqual(invalid, [false]);
  }
  const received = []; first.page.earlyChannel.onmessage = event => received.push(event.data); const replyId = messages(first.events)[0].replyId; const replies = [];
  first.view.call('replyPageMessage', encoded({replyId, data: 'reply'}), value => replies.push(value.result)); await flushNativeCallbacks();
  assert.deepEqual(received, ['reply']); assert.deepEqual(replies, [true]);
  first.view.call('replyPageMessage', encoded({replyId, data: 'duplicate'}), value => replies.push(value.result)); assert.deepEqual(replies, [true, false]);
  first.page.earlyChannel.postMessage('界'.repeat(21846)); assert.equal(messages(first.events).length, 3, '64KiB UTF-8 bound');
  for (let index = 0; index < 129; index++) first.page.earlyChannel.postMessage('bounded'); assert.equal(messages(first.events).length, 129, '128 pending bound');
  first.view.setProp('visible', false); assert.deepEqual(first.view.controller.deletedProxyNames, ['GYWebViewPageMessageNative']); first.view.setProp('visible', true); first.page.earlyChannel.postMessage('show'); assert.equal(messages(first.events).length, 129);
  const oldController = first.view.controller; first.view.call('reload', '{}', null); assert.notEqual(first.view.controller, oldController);
  first.view.onControllerAttached(); const renewed = channelPage(first.view); first.view.controller.scriptContext = renewed.context; assert.equal(messages(first.events).length, 130);
  first.page.earlyChannel.postMessage('old-owner'); assert.equal(messages(first.events).length, 130);
  const sameOwnerReload = channelPage(first.view); sameOwnerReload.page.earlyChannel.postMessage('h5-reload'); assert.equal(messages(first.events).length, 130, 'bootstrap only once on owner');
  first.view.onPageBegin('https://trusted.test/page'); first.view.onPageBegin('https://trusted.test/page'); renewed.page.earlyChannel.postMessage('after-navigation'); assert.equal(messages(first.events).length, 130); first.view.onDestroy();
  for (const handler of [null, () => { throw new Error('page handler failure'); }]) {
    const owner = channelOwner(); owner.page.earlyChannel.onmessage = handler; const accepted = [];
    owner.view.call('replyPageMessage', encoded({replyId: messages(owner.events)[0].replyId, data: 'queued'}), value => accepted.push(value.result));
    await flushNativeCallbacks(); assert.deepEqual(accepted, [true], 'native accepted does not depend on H5 handler/delivery'); owner.view.onDestroy();
  }
  for (const action of ['hide', 'stopLoading', 'navigation', 'destroy', 'request']) {
    const owner = channelOwner(); const oldId = messages(owner.events)[0].replyId;
    if (action === 'hide') { owner.view.setProp('visible', false); owner.view.setProp('visible', true); }
    else if (action === 'navigation') owner.view.interceptNavigation(requestForNavigation('https://trusted.test/next'));
    else if (action === 'destroy') owner.view.onDestroy(); else if (action === 'request') owner.view.setProp('request', encoded(channelRequest)); else owner.view.call(action, '{}', null);
    const result = []; owner.view.call('replyPageMessage', encoded({replyId: oldId, data: 'old'}), value => result.push(value.result));
    assert.deepEqual(result, [false], action + ' invalidates old pending capability'); owner.view.onDestroy();
  }
  const queued = channelOwner(); const task = deferred(); task.deferExecution = true; nextJavascript = task;
  const accepted = []; queued.view.call('replyPageMessage', encoded({replyId: messages(queued.events)[0].replyId, data: 'late'}), value => accepted.push(value.result));
  assert.deepEqual(accepted, [true], 'submission accepted synchronously');
  const previous = queued.view.controller; queued.view.call('reload', '{}', null); queued.view.onControllerAttached(); const next = channelPage(queued.view);
  next.page.earlyChannel.onmessage = () => assert.fail('old queued reply cannot enter new document'); previous.scriptContext = next.context;
  task.resolve(); await flushNativeCallbacks(); await Promise.resolve(); assert.deepEqual(accepted, [true]); queued.view.onDestroy();
  const failedQueue = channelOwner(); failedQueue.view.controller.runJavaScript = () => { throw new Error('native queue failed'); };
  const rejected = []; failedQueue.view.call('replyPageMessage', encoded({replyId: messages(failedQueue.events)[0].replyId, data: 'queue'}), value => rejected.push(value.result));
  assert.deepEqual(rejected, [false]); failedQueue.view.onDestroy();
  const policyOwner = channelOwner(); const policyController = policyOwner.view.controller; const policyReply = messages(policyOwner.events)[0].replyId;
  policyOwner.view.setProp('request', encoded({...channelRequest, navigationPolicy: {...channelRequest.navigationPolicy, allowedUrls: ['https://trusted.test/other']}}));
  assert.equal(policyOwner.view.controller, policyController, 'policy-only update preserves physical owner');
  policyOwner.page.earlyChannel.postMessage('policy-denied'); assert.equal(messages(policyOwner.events).length, 1);
  const policyReplies = []; policyOwner.view.call('replyPageMessage', encoded({replyId: policyReply, data: 'denied'}), value => policyReplies.push(value.result));
  assert.deepEqual(policyReplies, [false], 'current navigation policy gates replies without consuming an otherwise valid ID');
  policyOwner.view.setProp('request', encoded(channelRequest)); policyOwner.page.earlyChannel.postMessage('policy-restored'); assert.equal(messages(policyOwner.events).length, 2);
  policyOwner.view.call('replyPageMessage', encoded({replyId: policyReply, data: 'restored'}), value => policyReplies.push(value.result));
  assert.deepEqual(policyReplies, [false, true], 'restored policy uses same capability as A/i'); policyOwner.view.onDestroy();
  const cleanupDefault = new ChannelView(); cleanupDefault.setProp('request', encoded(request())); cleanupDefault.onControllerAttached(); const defaultController = cleanupDefault.controller; cleanupDefault.setProp('visible', false); cleanupDefault.onDestroy(); assert.equal(defaultController.deletedProxyNames.length, 0, 'default never cleans an unregistered page proxy');
  const cleanupDestroyed = channelOwner(); const cleanupController = cleanupDestroyed.view.controller; cleanupDestroyed.view.onDestroy(); assert.deepEqual(cleanupController.deletedProxyNames, ['GYWebViewPageMessageNative']);
  const navigationReentry = channelOwner(); const previousController = navigationReentry.view.controller;
  navigationReentry.view.setProp('onEvent', event => { if (event.type === 'navigation') navigationReentry.view.setProp('request', encoded(channelRequest)); });
  assert.equal(navigationReentry.view.interceptNavigation(requestForNavigation('https://trusted.test/next')), true);
  assert.notEqual(navigationReentry.view.controller, previousController); navigationReentry.view.onControllerAttached();
  const nextPage = channelPage(navigationReentry.view); assert.ok(nextPage.page.earlyChannel); navigationReentry.view.onDestroy();
  const reentrant = channelOwner(); const oldToken = reentrant.view.renderToken;
  reentrant.view.setProp('onEvent', event => { if (event.type === 'loadFailed') reentrant.view.setProp('request', encoded(channelRequest)); });
  reentrant.view.setProp('request', 'invalid'); assert.equal(reentrant.view.renderToken, oldToken + 2); reentrant.view.onControllerAttached();
  const recovered = channelPage(reentrant.view); assert.ok(recovered.page.earlyChannel); reentrant.view.onDestroy();
  }
  const strictMallRule = { type: 'hostSuffix', suffix: 'jd.com', scheme: 'https', includeRoot: false, rejectUserInfo: true };
  for (const value of ['https://user@shop.jd.com', 'https://@shop.jd.com', 'https://:@shop.jd.com', 'https://shop.jd.com.evil', 'https://shop.jd.com..', 'https://shop..jd.com', 'http://shop.jd.com', 'https://jd.com']) assert.equal(wire.matches(value, strictMallRule), false, value);
  assert.equal(wire.matches('https://shop.jd.com:8443/item', strictMallRule), true);
  assert.equal(wire.matches('https://user@shop.jd.com', { ...strictMallRule, rejectUserInfo: false }), true);

  for (const [raw, canonical] of [
    ['2001:0db8:0000:0:0:0:0:1', '2001:db8::1'], ['::ffff:192.0.2.1', '::ffff:c000:201'],
    ['0:0:0:0:0:0:0:0', '::'], ['1:0:0:2:0:0:3:4', '1::2:0:0:3:4'],
  ]) {
    assert.equal(wire.origin(`https://[${raw}]:8443`), `https://[${canonical}]:8443`);
    const security = { trustedOrigins: { urls: [`https://[${raw}]:8443`], trustedHostSuffixes: [] } };
    assert.equal(wire.trusted(`https://[${canonical}]:8443/path`, security), true);
  }
  for (const host of ['1::2::3', '1:2:3', '::ffff:192.00.2.1', '::ffff:256.0.0.1'])
    assert.equal(wire.origin(`https://[${host}]`), '');
  assert.equal(wire.navigationAllowed('https://trusted.test/next', true, standard), true);
  for (const value of ['javascript:alert(1)', 'file:///etc/passwd', 'data:text/html,evil', 'https://user@trusted.test/', 'https://@trusted.test/', 'https://:@trusted.test/', 'https://trusted.test../', 'https://sub..trusted.test/', 'http://trusted.test/']) {
    assert.equal(wire.navigationAllowed(value, true, standard), false, value);
  }
  assert.equal(wire.trusted('https://trusted.test.evil/', standard.security), false);
  assert.equal(wire.trusted('https://trusted.test:444/', standard.security), false);
  assert.equal(wire.trusted('https://trusted.test./', standard.security), true);
  assert.equal(wire.trusted('https://user@trusted.test/', standard.security), false);
  const suffixSecurity = { trustedOrigins: { urls: [], trustedHostSuffixes: ['trusted.test'] } };
  assert.equal(wire.trusted('https://child.trusted.test:444/', suffixSecurity), true);
  assert.equal(wire.trusted('https://trusted.test.evil/', suffixSecurity), false);
  assert.throws(() => wire.decodeRequest(encoded(request({ security: { ...standard.security, appBridgeEnabled: true } }))));
  assert.equal(wire.decodeRequest(encoded(request({ settings: { allowFileAccess: true } }))).settings.allowFileAccess, true);
  assert.throws(() => wire.decodeRequest(encoded(request({ settings: { allowContentAccess: true } }))));
  assert.throws(() => wire.decodeRequest(encoded(request({ content: { type: 'html', html: '<p>x</p>', baseUrl: 'javascript:evil' } }))));
  const filtered = request({ navigationPolicy: { allowedSchemes: ['https'], blockedRules: [{ type: 'hostSuffix', suffix: 'evil.test' }] } });
  assert.equal(wire.navigationAllowed('https://child.evil.test/', true, filtered), false);
  const mallRule = { type: 'hostSuffix', suffix: 'jd.com', scheme: 'https', includeRoot: false };
  for (const value of ['https://shop.jd.com/item', 'https://a.b.jd.com/item']) assert.equal(wire.matches(value, mallRule), true);
  for (const value of ['http://shop.jd.com/item', 'https://jd.com/item', 'https://shop.jd.com.evil/item']) assert.equal(wire.matches(value, mallRule), false);
  const mallRequest = request({ navigationPolicy: { allowedSchemes: ['http', 'https'], blockedRules: [mallRule] } });
  assert.equal(wire.decodeRequest(encoded(mallRequest)).navigationPolicy.blockedRules[0].includeRoot, false);
  assert.equal(wire.navigationAllowed('https://shop.jd.com/item', true, mallRequest), false);
  assert.equal(wire.navigationAllowed('https://jd.com/item', true, mallRequest), true);
  assert.throws(() => wire.decodeRequest(encoded(request({ blockedResourceRules: [{ ...mallRule, includeRoot: 0 }] }))));
  const readOnly = request({ navigationPolicy: { allowedSchemes: ['http', 'https'], allowedOrigins: ['HTTPS://TRUSTED.TEST:443/protocol'], blockedRules: [{ type: 'contains', value: '/mall/' }] } });
  assert.equal(wire.decodeRequest(encoded(readOnly)).settings.javaScriptEnabled, false);
  assert.equal(wire.navigationAllowed('https://trusted.test/next', true, readOnly), true);
  assert.equal(wire.navigationAllowed('https://trusted.test:443/next', true, readOnly), true);
  assert.equal(wire.navigationAllowed('HTTPS://TRUSTED.TEST/next', true, readOnly), true);
  for (const value of ['http://trusted.test/', 'https://trusted.test:444/', 'https://evil.test/', 'https://trusted.test.evil/', 'https://trusted.test/mall/item']) {
    assert.equal(wire.navigationAllowed(value, true, readOnly), false, value);
  }
  const readOnlyHttp = request({ content: { type: 'url', url: 'http://trusted.test/protocol' }, navigationPolicy: { allowedSchemes: ['http', 'https'], allowedOrigins: ['http://trusted.test:80'], blockedRules: [] } });
  assert.equal(wire.decodeRequest(encoded(readOnlyHttp)).content.url, 'http://trusted.test/protocol');
  assert.equal(wire.navigationAllowed('http://trusted.test/next', true, readOnlyHttp), true);
  assert.equal(wire.navigationAllowed('https://trusted.test/', true, readOnlyHttp), false);
  const independent = request({ settings: { javaScriptEnabled: true },
    security: { trustedOrigins: { urls: ['https://trusted.test'], trustedHostSuffixes: [] }, appBridgeEnabled: true },
    navigationPolicy: { allowedSchemes: ['http', 'https'], blockedRules: [], navigationOrigins: {
      exactOrigins: ['https://trusted.test', 'http://legacy.test:8080'], hostSuffixOrigins: ['https://shop.test:8443'] } } });
  assert.ok(wire.decodeRequest(encoded(independent)));
  for (const value of ['http://legacy.test:8080/page', 'https://shop.test:8443', 'https://a.shop.test:8443']) {
    assert.equal(wire.navigationAllowed(value, true, independent), true, value);
    assert.equal(wire.trusted(value, independent.security), false, value);
    assert.equal(wire.navigationAllowed(value, true, { ...independent, navigationPolicy: { ...independent.navigationPolicy, navigationOrigins: undefined } }), false, value);
  }
  for (const value of ['https://shop.test', 'http://shop.test:8443', 'https://badshop.test:8443', 'https://shop.test.evil:8443', 'https://user@shop.test:8443'])
    assert.equal(wire.navigationAllowed(value, true, independent), false, value);
  const openWeb = { ...independent, navigationPolicy: { ...independent.navigationPolicy, navigationOrigins:
    { exactOrigins: [], hostSuffixOrigins: [], allowAnyHttpOrigin: true } } };
  const decodedOpenWeb = wire.decodeRequest(encoded(openWeb));
  assert.equal(wire.navigationAllowed('http://outside.test:8080/path', true, decodedOpenWeb), true);
  assert.equal(wire.trusted('http://outside.test:8080/path', decodedOpenWeb.security), false);
  assert.equal(wire.navigationAllowed('custom://outside.test', true, decodedOpenWeb), false);
  assert.throws(() => wire.decodeRequest(encoded({ ...openWeb, navigationPolicy: { ...openWeb.navigationPolicy,
    navigationOrigins: { ...openWeb.navigationPolicy.navigationOrigins, allowAnyHttpOrigin: 'true' } } })));
  const anyPort = request({ content: { type: 'url', url: 'https://shop.test' }, navigationPolicy: { allowedSchemes: ['http', 'https'], blockedRules: [], navigationOrigins: {
    exactOrigins: [], hostSuffixOrigins: [], hostSuffixAnyPortOrigins: ['http://shop.test', 'https://shop.test'] } } });
  assert.ok(wire.decodeRequest(encoded(anyPort)));
  for (const value of ['http://shop.test:8080/page', 'https://a.shop.test:9443']) assert.equal(wire.navigationAllowed(value, true, anyPort), true, value);
  for (const value of ['http://shop.test.evil:8080', 'https://badshop.test:9443', 'http://user@shop.test:8080']) assert.equal(wire.navigationAllowed(value, true, anyPort), false, value);
  const httpsOnly = { ...anyPort, navigationPolicy: { ...anyPort.navigationPolicy, navigationOrigins: {
    ...anyPort.navigationPolicy.navigationOrigins, hostSuffixAnyPortOrigins: ['https://shop.test'] } } };
  assert.equal(wire.navigationAllowed('http://shop.test:8080', true, httpsOnly), false, 'any-port suffix does not broaden scheme');
  for (const value of [null, true, ['https://shop.test:8443'], ['https://[::1]']])
    assert.throws(() => wire.decodeRequest(encoded({ ...anyPort, navigationPolicy: { ...anyPort.navigationPolicy, navigationOrigins: { ...anyPort.navigationPolicy.navigationOrigins, hostSuffixAnyPortOrigins: value } } })));
  for (const navigationOrigins of [null, {}, { exactOrigins: [], hostSuffixOrigins: ['https://[::1]'] }, { exactOrigins: [1], hostSuffixOrigins: [] }])
    assert.throws(() => wire.decodeRequest(encoded({ ...independent, navigationPolicy: { ...independent.navigationPolicy, navigationOrigins } })));
  for (const allowedOrigins of [null, 'https://trusted.test', ['javascript:evil'], ['https://user@trusted.test/'], ['https://trusted.test:0/'], ['https://trusted.test:65536/'], [5]]) {
    assert.throws(() => wire.decodeRequest(encoded(request({ navigationPolicy: { allowedSchemes: ['https'], allowedOrigins, blockedRules: [] } }))));
  }
  const guarded = { id: 'contract', source: 'window.executions=(window.executions||0)+1;',
    injectionTime: 'DOCUMENT_START', onlyForTrustedMainFrame: true };
  for (const initial of ['http://legacy.test/captcha', 'http://legacy.test:8080/captcha', 'https://legacy.test:8443/captcha']) {
    const page = request({ content: { type: 'url', url: initial }, settings: { javaScriptEnabled: true },
      security: { trustedOrigins: { urls: [], trustedHostSuffixes: [] }, pageBridgeEnabled: true },
      navigationPolicy: { allowedSchemes: ['http', 'https'], allowedUrls: [initial], blockedRules: [] } });
    assert.equal(wire.decodeRequest(encoded(page)).content.url, initial);
    for (const [target, main, allowed] of [[initial, true, true], [initial, false, false],
      ['http://legacy.test:9090/captcha', true, false], ['https://evil.test/captcha', true, false]]) {
      const window = {}; window.top = main ? window : {};
      vm.runInNewContext(wire.guardedScript(guarded, page), { window, location: new URL(target) });
      assert.equal(window.executions || 0, allowed ? 1 : 0, `${target} main=${main}`);
    }
    for (const target of [initial.replace('/captcha', '/other'), initial + '?extra=1', initial + '#next']) {
      assert.equal(wire.navigationAllowed(target, true, page), false, target);
      assert.equal(wire.navigationAllowed(target, false, page), true, target);
    }
    assert.equal(wire.navigationAllowed(initial, true, { ...page, navigationPolicy: { ...page.navigationPolicy, blockedRules: [{ type: 'contains', value: '/captcha' }] } }), false);
    const mixed = { ...page, security: { ...page.security, appBridgeEnabled: true } };
    assert.throws(() => wire.decodeRequest(encoded(mixed)));
    const window = {}; window.top = window;
    vm.runInNewContext(wire.guardedScript(guarded, mixed), { window, location: new URL(initial) });
    assert.equal(window.executions || 0, 0, 'Invalid mixed Bridge flags must not grant page scope');
  }
  for (const allowedUrls of [null, 'https://trusted.test/page', [1], ['javascript:evil'], ['http://user@legacy.test/captcha'], ['http://legacy.test:0/captcha'], [' https://trusted.test/page']]) {
    assert.throws(() => wire.decodeRequest(encoded(request({ navigationPolicy: { allowedSchemes: ['http', 'https'], allowedUrls, blockedRules: [] } }))));
  }
  const httpBridge = request({ content: { type: 'url', url: 'http://legacy.test/page' }, settings: { javaScriptEnabled: true },
    security: { trustedOrigins: { urls: ['http://legacy.test'], trustedHostSuffixes: [] }, appBridgeEnabled: true },
    navigationPolicy: { allowedSchemes: ['http', 'https'], blockedRules: [] } });
  assert.equal(wire.decodeRequest(encoded(httpBridge)).security.appBridgeEnabled, true);
  const httpWindow = {}; httpWindow.top = httpWindow;
  vm.runInNewContext(wire.guardedScript(guarded, httpBridge), { window: httpWindow, location: new URL('http://legacy.test/page') });
  assert.equal(httpWindow.executions, 1);
  for (const [target, mainFrame, expected] of [
    ['https://trusted.test/page', true, 1], ['https://trusted.test:444/page', true, 0],
    ['https://trusted.test.evil/page', true, 0], ['http://trusted.test/page', true, 0],
    ['https://trusted.test/page', false, 0],
  ]) {
    const location = new URL(target); const window = {}; window.top = mainFrame ? window : {};
    vm.runInNewContext(wire.guardedScript(guarded, standard), { window, location });
    vm.runInNewContext(wire.guardedScript(guarded, standard), { window, location });
    assert.equal(window.executions || 0, expected, `${target} mainFrame=${mainFrame} executes once`);
  }
  const prototypeIdPage = {}; prototypeIdPage.top = prototypeIdPage;
  const prototypeIdContext = { window: prototypeIdPage, location: new URL('https://trusted.test/page') };
  const prototypeIdScript = wire.guardedScript({ ...guarded, id: '__proto__' }, standard);
  vm.runInNewContext(prototypeIdScript, prototypeIdContext); vm.runInNewContext(prototypeIdScript, prototypeIdContext);
  assert.equal(prototypeIdPage.executions, 1, '__proto__ script id uses own-property per-document deduplication');
  const { GYWebView } = load('GYWebView.ets');
  const mediaExports = {};
  if (mediaIntegration) {
    vm.runInNewContext(ts.transpileModule(fs.readFileSync(process.env.WEBVIEW_MEDIA_SOURCE, 'utf8'), { compilerOptions: {
      target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS,
    } }).outputText, { exports: mediaExports, require: name => mocks[name], setTimeout, Promise, Set, Map, $r: name => name });
    GYWebView.prototype.selectHostFiles = function(request, complete) {
      this.testMediaPicker ||= new mediaExports.MediaFilePicker();
      const uiContext = this.getUIContext();
      this.testMediaPicker.select({ ...request, uiContext, context: uiContext.getHostContext() }, result => complete(result.files.map(file => file.uri)));
    };
    GYWebView.prototype.revokeHostFiles = function() { this.testMediaPicker?.revoke(); };
  } else {
    GYWebView.prototype.selectHostFiles = function(request, complete) {
      this.lastHostFileRequest = request;
      this.lastHostFileComplete = complete;
      if (request.capture) {
        request.authorizeCapture(false).then(granted => { if (!granted || !request.valid()) complete([]); }).catch(() => complete([]));
        return;
      }
      selectedFile.promise.then(files => complete(request.valid() ? files : [])).catch(() => complete([]));
    };
    GYWebView.prototype.revokeHostFiles = function() { this.hostRevocations = (this.hostRevocations || 0) + 1; };
  }
  {
    const observed = new GYWebView(); const observations = [];
    observed.setProp('onEvent', event => observations.push(event));
    observed.setProp('request', encoded(standard)); observed.onControllerAttached();
    observed.onPageBegin('https://trusted.test/same?token=secret');
    assert.equal(observations.filter(event => event.type === 'diagnostic').length, 0, 'old Renderer sees only old event types');
    observed.call('subscribeDiagnostics', JSON.stringify({ enabled: true }), value => assert.equal(value.result, true));
    observed.onPageBegin('https://trusted.test/same?token=secret');
    const first = observations.at(-1);
    observed.onPageBegin('https://trusted.test/same?token=secret');
    const second = observations.at(-1);
    assert.equal(first.binding, 'EXACT'); assert.notEqual(first.documentId, second.documentId);
    observed.onPageVisible('https://trusted.test/same?token=secret');
    const commit = observations.at(-1);
    assert.equal(commit.source, 'OHOS_PAGE_VISIBLE'); assert.equal(commit.binding, 'CANDIDATE');
    assert.equal(commit.host, 'trusted.test'); assert.equal(commit.url, undefined);
    let refused = false;
    observed.rejectNewWindow({ targetUrl: 'https://trusted.test/pay?token=secret', isUserTrigger: true,
      handler: { setWebController(value) { assert.equal(value, null); refused = true; } } });
    assert.equal(refused, true);
    const popup = observations.find(event => event.action === 'POPUP_CANCELLED');
    assert.equal(popup.source, 'OHOS_WINDOW_REJECTED'); assert.equal(popup.binding, 'UNKNOWN');
    observed.fail('HTTP', 'sensitive text', undefined, 500);
    assert.equal(observations.at(-1).source, 'OHOS_LOAD_ERROR');
    assert.equal(JSON.stringify(observations.filter(event => event.type === 'diagnostic')).includes('secret'), false);
    observed.setProp('onEvent', event => observations.push(event));
    const count = observations.filter(event => event.type === 'diagnostic').length;
    observed.onPageBegin('https://trusted.test/same');
    assert.equal(observations.filter(event => event.type === 'diagnostic').length, count);
  }
  const updatedPolicyView = new GYWebView();
  updatedPolicyView.setProp('request', encoded(standard));
  updatedPolicyView.onControllerAttached(); updatedPolicyView.onPageVisible('https://trusted.test/page');
  const policyController = updatedPolicyView.controller;
  const policyLoads = policyController.loads.length;
  const currentRequest = updatedPolicyView.request;
  const policyToken = updatedPolicyView.renderToken;
  updatedPolicyView.setProp('request', encoded(request({ navigationPolicy: { ...standard.navigationPolicy, blockedRules: [{ type: 'exactHost', host: 'trusted.test' }] } })));
  assert.equal(updatedPolicyView.controller, policyController);
  assert.equal(updatedPolicyView.renderToken, policyToken);
  assert.equal(updatedPolicyView.request.navigationPolicy.blockedRules.length, 1);
  assert.equal(updatedPolicyView.request, currentRequest);
  assert.equal(policyController.loads.length, policyLoads);
  assert.equal(updatedPolicyView.interceptNavigation(requestForNavigation('https://trusted.test/next')), true);
  updatedPolicyView.onDestroy();

  // 生产 ArkTS + 系统 Controller 替身：初始化与可见业务能力使用不同门禁。
  const scriptRequest = request({ settings: { javaScriptEnabled: true }, security: { ...standard.security, appBridgeEnabled: true },
    scripts: [
      { id: 'start', source: 'window.started=(window.started||0)+1;', injectionTime: 'DOCUMENT_START', onlyForTrustedMainFrame: true },
      { id: 'ready', source: 'window.ready=(window.ready||0)+1;', injectionTime: 'DOM_READY', onlyForTrustedMainFrame: true },
      { id: 'finished', source: 'window.finished=(window.finished||0)+1;', injectionTime: 'DOCUMENT_FINISHED', onlyForTrustedMainFrame: true },
    ] });
  for (const leaveBeforeReady of [false, true]) {
    const owned = new GYWebView(); owned.setProp('pageOwnerActive', true); owned.setProp('visible', false);
    owned.setProp('request', encoded(scriptRequest)); owned.onControllerAttached(); owned.onPageBegin('https://trusted.test/page');
    const callbacks = {}; const listeners = {}; const page = {addEventListener: (name, callback) => listeners[name] = callback}; page.top = page;
    page.dispatchEvent = event => listeners[event.type]?.(event);
    const document = {readyState: 'loading', addEventListener: (name, callback) => (callbacks[name] ||= []).push(callback)};
    const context = {window: page, document, location: new URL('https://trusted.test/page'), TextEncoder, Event: class {constructor(type) {this.type = type;}}};
    owned.controller.scriptContext = context; owned.documentStartScripts().forEach(item => vm.runInNewContext(item.script, context));
    assert.equal(page.started, 1); assert.equal(owned.controller.loads.length, 1); assert.equal(owned.controller.inactiveCalls, 0);
    assert.equal(page.GYWebViewBridge.postMessage('background-init', '{}'), true, 'owned hidden first script may queue a Bridge read');
    if (leaveBeforeReady) owned.setProp('pageOwnerActive', false);
    document.readyState = 'interactive'; callbacks.DOMContentLoaded.forEach(callback => callback());
    document.readyState = 'complete'; owned.onPageEnd('https://trusted.test/page'); await flushNativeCallbacks();
    assert.equal(page.ready, leaveBeforeReady ? undefined : 1); assert.equal(page.finished, leaveBeforeReady ? undefined : 1);
    if (!leaveBeforeReady) { owned.setProp('visible', true); owned.setProp('visible', false); assert.equal(owned.controller.stops, 0); assert.equal(owned.controller.inactiveCalls, 0); }
    else { assert.equal(owned.controller.stops, 1); assert.equal(owned.documentStartScripts().length, 0); }
    owned.onDestroy();
  }
  const hidden = new GYWebView(); const hiddenEvents = [];
  hidden.setProp('onEvent', event => hiddenEvents.push(event)); hidden.setProp('visible', false);
  hidden.setProp('request', encoded(scriptRequest)); hidden.onControllerAttached(); hidden.onPageBegin('https://trusted.test/page');
  const documentListeners = {}; const pageListeners = {}; const page = { addEventListener: (name, callback) => pageListeners[name] = callback }; page.top = page;
  const document = { readyState: 'loading', addEventListener: (name, callback) => { (documentListeners[name] ||= []).push(callback); } };
  page.dispatchEvent = event => pageListeners[event.type]?.(event);
  const hiddenContext = { window: page, document, location: new URL('https://trusted.test/page'), TextEncoder, Event: class { constructor(type) { this.type = type; } } };
  hidden.controller.scriptContext = hiddenContext;
  const startScripts = hidden.documentStartScripts();
  assert.equal(startScripts.length, 3, 'DOM_READY is registered at actual document-start');
  startScripts.forEach(item => vm.runInNewContext(item.script, hiddenContext));
  assert.equal(page.started, 1); assert.equal(page.ready, undefined);
  assert.equal(page.GYWebViewBridge.postMessage('hidden-init', '{}'), false, 'hidden-start bootstrap never queues business messages');
  document.readyState = 'interactive'; documentListeners.DOMContentLoaded.forEach(callback => callback());
  assert.equal(page.ready, 1, 'real DOMContentLoaded initializes while hidden');
  document.readyState = 'complete'; hidden.onPageEnd('https://trusted.test/page'); hidden.onPageEnd('https://trusted.test/page');
  hidden.onPageVisible('https://trusted.test/page');
  assert.equal(page.ready, 1); assert.equal(page.finished, 1, 'repeated native phases execute named scripts once per document');
  assert.equal(hidden.controller.deliveries.length, 0, 'hidden initialization cannot open a business channel');
  const initializedController = hidden.controller; const beforeShowScripts = initializedController.scripts.length;
  hidden.setProp('visible', true); await flushNativeCallbacks(); await Promise.resolve();
  assert.equal(hidden.controller, initializedController); assert.equal(initializedController.refreshes, 0);
  assert.equal(initializedController.deliveries.length, 1); assert.equal(page.ready, 1); assert.equal(page.finished, 1);
  assert.equal(initializedController.scripts.length, beforeShowScripts + 2, 'show synchronizes visibility before bridge bootstrap');
  const delayedHide = deferred(); delayedHide.deferExecution = true; nextJavascript = delayedHide;
  hidden.setProp('visible', false); hidden.setProp('visible', true);
  await flushNativeCallbacks(); await Promise.resolve();
  const currentVisibilityRevision = page.__GY_WEBVIEW_VISIBILITY_REVISION__;
  assert.equal(page.__GY_WEBVIEW_VISIBLE__, true);
  delayedHide.resolve('null'); await flushNativeCallbacks(); await Promise.resolve();
  assert.equal(page.__GY_WEBVIEW_VISIBLE__, true, 'late-executing hide cannot overwrite newer show');
  assert.equal(page.__GY_WEBVIEW_VISIBILITY_REVISION__, currentVisibilityRevision);
  hidden.setProp('visible', false);
  const lateScript = deferred(); nextJavascript = lateScript;
  hidden.onPageVisible('https://trusted.test/page');
  hidden.call('stopLoading', null, () => {}); const beforeCancelledFailure = hiddenEvents.length;
  lateScript.reject(new Error('late script failure')); await flushNativeCallbacks();
  assert.equal(hiddenEvents.length, beforeCancelledFailure, 'cancelled script completion cannot emit a late failure');
  const oldToken = hidden.renderToken; const oldController = hidden.controller;
  hidden.setProp('request', encoded(scriptRequest));
  assert.equal(hidden.isRenderActive(oldToken), false, 'old render cannot enter production page callbacks');
  assert.equal(oldController.ports[0][0].closed, true);
  hidden.onControllerAttached(); hidden.onPageBegin('https://trusted.test/page');
  hidden.onDestroy(); const beforeLateEnd = hidden.controller.scripts.length;
  hidden.onPageEnd('https://trusted.test/page');
  assert.equal(hidden.controller.scripts.length, beforeLateEnd, 'destroyed document cannot initialize');
  const legacyHiddenLeave = new GYWebView(); legacyHiddenLeave.setProp('visible', false);
  legacyHiddenLeave.setProp('request', encoded(scriptRequest)); legacyHiddenLeave.onControllerAttached();
  legacyHiddenLeave.setProp('pageOwnerActive', false);
  assert.equal(legacyHiddenLeave.controller.stops, 1, 'explicit leave still stops an already hidden legacy page');
  assert.equal(legacyHiddenLeave.documentStartScripts().length, 0); legacyHiddenLeave.onDestroy();
  const failedDocument = new GYWebView();
  failedDocument.setProp('pageOwnerActive', true);
  failedDocument.setProp('request', encoded(scriptRequest)); failedDocument.onControllerAttached();
  failedDocument.fail('HTTP', 'HTTP load failed', undefined, 500);
  failedDocument.setProp('pageOwnerActive', false);
  assert.equal(failedDocument.controller.stops, 0, 'visible server error body remains with ArkWeb');
  assert.equal(failedDocument.controller.inactiveCalls, 0);
  assert.equal(failedDocument.documentStartScripts().length, 0, 'failed document has no native script capability');
  failedDocument.setProp('visible', false);
  assert.equal(failedDocument.controller.stops, 1, 'hidden failed document stops on leave');
  failedDocument.onDestroy();
  const noVisibleCallback = new GYWebView(); noVisibleCallback.setProp('visible', false);
  noVisibleCallback.setProp('request', encoded(scriptRequest)); noVisibleCallback.onControllerAttached();
  noVisibleCallback.onPageBegin('https://trusted.test/page'); noVisibleCallback.onPageEnd('https://trusted.test/page');
  assert.equal(noVisibleCallback.controller.scripts.length, 2, 'page-end supplies DOM_READY fallback when visible callback is absent');
  noVisibleCallback.onDestroy();
  const disabledScripts = new GYWebView(); disabledScripts.setProp('request', encoded(request({ scripts: scriptRequest.scripts })));
  disabledScripts.onControllerAttached(); disabledScripts.onPageEnd('https://trusted.test/page');
  assert.equal(disabledScripts.documentStartScripts().length, 0); assert.equal(disabledScripts.controller.scripts.length, 0); disabledScripts.onDestroy();
  // 系统替身执行 HAR 中的真实实现，首航失败必须重建，保留原请求且只提交一次。
  for (const content of [
    { type: 'url', url: 'https://trusted.test/retry', additionalHeaders: { Authorization: 'test-only' } },
    { type: 'html', html: '<p>retry</p>', baseUrl: 'https://trusted.test/base/', mimeType: 'text/html', encoding: 'UTF-8', historyUrl: 'https://trusted.test/history' },
  ]) {
    const retryView = new GYWebView(); const retryEvents = [];
    retryView.setProp('onEvent', event => retryEvents.push(event));
    retryView.setProp('request', encoded(request({ content })));
    const failedController = retryView.controller; const failedToken = retryView.renderToken;
    failNextLoad = true; retryView.onControllerAttached(failedToken);
    assert.equal(retryEvents.filter(event => event.type === 'loadFailed').length, 1);
    retryView.call('reload', null, () => {});
    assert.notEqual(retryView.controller, failedController, 'failed first load must rebuild Controller');
    assert.equal(failedController.refreshes, 0, 'reload must not refresh an unsubmitted document');
    assert.equal(retryView.isRenderActive(failedToken), false);
    retryView.onControllerAttached(failedToken);
    assert.equal(retryView.controller.loads.length + retryView.controller.data.length, 0, 'old attached callback cannot submit');
    retryView.onControllerAttached(retryView.renderToken);
    retryView.onControllerAttached(retryView.renderToken);
    assert.equal(retryView.controller.loads.length + retryView.controller.data.length, 1, 'current attachment submits once');
    if (content.type === 'url') {
      assert.equal(retryView.controller.loads[0].url, content.url);
      assert.deepEqual(Array.from(retryView.controller.loads[0].headers, header => ({ ...header })), [{ headerKey: 'Authorization', headerValue: 'test-only' }]);
    } else assert.deepEqual(Array.from(retryView.controller.data[0]), ['<p>retry</p>', 'text/html', 'UTF-8', 'https://trusted.test/base/', 'https://trusted.test/history']);
    const submittedController = retryView.controller;
    retryView.onPageBegin('https://trusted.test/retry'); retryView.call('reload', null, () => {});
    assert.equal(retryView.controller, submittedController, 'submitted reload preserves controller/history');
    assert.equal(submittedController.refreshes, 1);
    retryView.setProp('request', encoded(standard));
    retryView.onControllerAttached(failedToken);
    assert.equal(retryView.controller.loads.length, 0, 'new request ignores old attachment');
    retryView.onDestroy(); retryView.onControllerAttached(retryView.renderToken);
    assert.equal(retryView.controller.loads.length, 0, 'destroy ignores attachment');
  }
  const policyView = new GYWebView(); const policyEvents = [];
  policyView.setProp('onEvent', event => policyEvents.push(event)); policyView.setProp('request', encoded(readOnly)); policyView.onControllerAttached();
  assert.equal(policyView.interceptNavigation(requestForNavigation('https://trusted.test/next')), false);
  assert.equal(policyView.interceptNavigation(requestForNavigation('https://trusted.test:444/next')), true);
  assert.equal(policyEvents.at(-1).blocked, true); policyView.onDestroy();
  const view = new GYWebView(); const events = [];
  view.setProp('onEvent', event => events.push(event));
  const html = request({ navigationPolicy: readOnly.navigationPolicy, content: { type: 'html', html: '<p>hello</p>', baseUrl: 'https://trusted.test/relative/', mimeType: 'text/html', encoding: 'UTF-8', historyUrl: 'https://trusted.test/history' } });
  view.setProp('request', encoded(html));
  assert.equal(view.controller.data.length, 0, 'HTML must wait for controller attachment');
  view.onControllerAttached();
  assert.deepEqual(Array.from(view.controller.data[0]), ['<p>hello</p>', 'text/html', 'UTF-8', 'https://trusted.test/relative/', 'https://trusted.test/history']);
  assert.equal(view.interceptNavigation(requestForNavigation('data:text/html,internal', false)), false);
  assert.equal(view.interceptNavigation(requestForNavigation('data:text/html,evil')), true, 'HTML allowance is consumed exactly once');
  const htmlGesture = new GYWebView(); htmlGesture.setProp('request', encoded(html)); htmlGesture.onControllerAttached();
  assert.equal(htmlGesture.interceptNavigation(requestForNavigation('data:text/html,gesture')), true, 'user data navigation never receives the internal allowance');
  assert.equal(htmlGesture.interceptNavigation(requestForNavigation('data:text/html,late', false)), true, 'first rejected main-frame navigation consumes allowance'); htmlGesture.onDestroy();
  for (const mime of ['text/plain', 'text/html', 'application/xhtml+xml']) {
    const input = {...html, content: {...html.content, html: '中文 <script>literal</script>', mimeType:mime}};
    const alternate = new GYWebView(); alternate.setProp('request', encoded(input)); alternate.onControllerAttached();
    assert.deepEqual(Array.from(alternate.controller.data[0]), ['中文 <script>literal</script>', mime, 'UTF-8', 'https://trusted.test/relative/', 'https://trusted.test/history']);
    assert.equal(alternate.interceptNavigation(requestForNavigation(`data:${mime},internal`, false)), false, 'only declared MIME initial navigation accepted');
    assert.equal(alternate.interceptNavigation(requestForNavigation(`data:${mime},late`, false)), true, 'declared MIME allowance remains once-only'); alternate.onDestroy();
    const impostor = new GYWebView(); impostor.setProp('request', encoded(input)); impostor.onControllerAttached();
    assert.equal(impostor.interceptNavigation(requestForNavigation(`data:${mime}-other,evil`, false)), true, 'MIME prefix cannot widen internal navigation'); impostor.onDestroy();
  }
  for (const mimeType of ['', {}, 'text/html;script']) assert.throws(() => wire.decodeRequest(encoded({...html,content:{...html.content,mimeType}})), /Invalid MIME/);
  assert.throws(() => wire.decodeRequest(encoded({...html,content:{...html.content,baseUrl:null}})), /historyUrl requires baseUrl/);
  const htmlOtherMime = new GYWebView(); htmlOtherMime.setProp('request', encoded(html)); htmlOtherMime.onControllerAttached();
  assert.equal(htmlOtherMime.interceptNavigation(requestForNavigation('data:image/svg+xml,evil', false)), true, 'only internal HTML MIME gets the first-load allowance');
  assert.equal(htmlOtherMime.interceptNavigation(requestForNavigation('data:text/html,late', false)), true); htmlOtherMime.onDestroy();
  let historyResult;
  view.call('goBack', null, result => historyResult = result);
  assert.equal(typeof historyResult, 'object'); assert.equal(historyResult.result, true);
  assert.equal(events.some(event => event.type === 'historyChanged' && event.canGoBack === true), true);
  let popupController = 'unset';
  view.rejectNewWindow({ targetUrl: 'https://trusted.test/popup', isUserTrigger: true, handler: { setWebController: controller => popupController = controller } });
  assert.equal(popupController, null, 'popup must be cancelled synchronously');
  assert.equal(events.at(-1).target, 'NEW_WINDOW'); assert.equal(events.at(-1).blocked, true);
  for (const userLinkPolicy of ['DEFAULT', 'IN_CURRENT_PAGE', 'OPEN_SEPARATELY']) {
    for (const isUserTrigger of [false, true]) {
      const popup = new GYWebView(); const popupEvents = [];
      popup.setProp('request', encoded(request({
        settings: {javaScriptEnabled: true, supportMultipleWindows: true, javaScriptCanOpenWindowsAutomatically: true},
        navigationPolicy: {...standard.navigationPolicy, allowNewWindows: true, userLinkPolicy}
      })));
      popup.onControllerAttached();
      const originalUrl = popup.controller.getUrl();
      const loads = popup.controller.loads.length;
      const targetUrl = 'https://trusted.test/popup';
      let cancelled = false;
      popup.setProp('onEvent', event => {
        assert.equal(cancelled, true, 'ArkWeb must receive the cancellation before the host receives the event');
        popupEvents.push(event);
      });
      popup.rejectNewWindow({targetUrl, isUserTrigger, isAlert: false, handler: {setWebController: controller => {
        assert.equal(cancelled, false);
        assert.equal(controller, null);
        cancelled = true;
      }}});
      assert.equal(cancelled, true);
      assert.equal(popupEvents.length, 1);
      assert.equal(popupEvents[0].type, 'navigation');
      assert.equal(popupEvents[0].target, 'NEW_WINDOW');
      assert.equal(popupEvents[0].blocked, true, 'ArkWeb popup events cannot distinguish GET from POST');
      assert.equal(popup.controller.loads.length, loads, 'unknown-method popup must never be replayed as GET');
      assert.equal(popup.controller.getUrl(), originalUrl);
      popup.onDestroy();
    }
  }
  {
    const ordinary = new GYWebView(); const events = [];
    ordinary.setProp('request', encoded(request({ navigationPolicy: {...standard.navigationPolicy,
      userLinkPolicy: 'IN_CURRENT_PAGE', navigationOrigins: {exactOrigins: [], hostSuffixOrigins: [], allowAnyHttpOrigin: true} } })));
    ordinary.onControllerAttached(); ordinary.setProp('onEvent', event => events.push(event));
    const outside = 'https://external.test/guide';
    const ordinaryLoads = ordinary.controller.loads.length;
    for (const method of ['GET', 'POST']) {
      assert.equal(ordinary.interceptNavigation(requestForNavigation(outside, true, method)), false);
      const event = events.pop();
      assert.equal(event.target, 'CURRENT_WINDOW');
      assert.equal(event.blocked, false);
    }
    assert.equal(ordinary.controller.loads.length, ordinaryLoads, 'allow the original request without reloading its URL');
    ordinary.onDestroy();

    const protectedPage = new GYWebView();
    const source = 'https://trusted.test/page';
    protectedPage.setProp('request', encoded(request({ navigationPolicy: {...standard.navigationPolicy,
      allowedUrls: [source], allowedSchemes: ['https'], userLinkPolicy: 'OPEN_SEPARATELY'} })));
    protectedPage.onControllerAttached(); protectedPage.setProp('onEvent', event => events.push(event));
    assert.equal(protectedPage.interceptNavigation(requestForNavigation(outside, true, 'POST')), true);
    assert.equal(events.pop().type, 'navigation');
    assert.equal(protectedPage.interceptNavigation(requestForNavigation(outside, true, 'GET', true)), true);
    assert.equal(events.pop().type, 'navigation');
    assert.equal(protectedPage.interceptNavigation(requestForNavigation(outside)), true);
    assert.equal(events.length, 1);
    assert.equal(events.pop().type, 'externalLinkRequested');
    assert.equal(protectedPage.interceptNavigation(requestForNavigation('https://trusted.test/help')), true);
    assert.equal(events.pop().type, 'externalLinkRequested');
    protectedPage.rejectNewWindow({targetUrl: outside, isUserTrigger: true, isAlert: false,
      handler: {setWebController: controller => assert.equal(controller, null)}});
    assert.equal(events.length, 1);
    const blockedPopup = events.pop();
    assert.equal(blockedPopup.type, 'navigation', 'do not give an unverified popup URL to the host as an external link');
    assert.equal(blockedPopup.target, 'NEW_WINDOW');
    assert.equal(blockedPopup.blocked, true);
    assert.equal(protectedPage.controller.getUrl(), source);
    protectedPage.setProp('request', encoded(request({ navigationPolicy: {...standard.navigationPolicy,
      userLinkPolicy: 'OPEN_SEPARATELY', navigationOrigins: {exactOrigins: [source, outside], hostSuffixOrigins: []} } })));
    assert.equal(protectedPage.interceptNavigation(requestForNavigation(outside)), false);
    assert.equal(events.pop().type, 'navigation');
    protectedPage.onDestroy();
  }
  {
    const configured = new GYWebView();
    configured.setProp('request', encoded(request({settings: {minimumTextZoomPercent: 90, maximumTextZoomPercent: 180}})));
    configured.onControllerAttached();
    const callback = environmentCallbacks.get(configured.environmentId);
    callback.onConfigurationUpdated({fontSizeScale: 3, colorMode: 0});
    assert.equal(configured.textZoomPercent(), 180); assert.equal(configured.darkTheme, true);
    callback.onConfigurationUpdated({fontSizeScale: 0.5, colorMode: 1});
    assert.equal(configured.textZoomPercent(), 90); assert.equal(configured.darkTheme, false);
    configured.setProp('request', encoded(request({settings: {followSystemFontScale: false}})));
    assert.equal(configured.textZoomPercent(), 100);
    const observer = configured.environmentId; configured.onDestroy();
    assert.equal(environmentCallbacks.has(observer), false);
    callback.onConfigurationUpdated({fontSizeScale: 2, colorMode: 0});
    assert.equal(configured.darkTheme, false, 'late environment callback after destroy is ignored');
    for (const settings of [{minimumTextZoomPercent: 0}, {maximumTextZoomPercent: 501},
      {minimumTextZoomPercent: 201, maximumTextZoomPercent: 200}, {minimumTextZoomPercent: '100'}]) {
      assert.throws(() => wire.decodeRequest(encoded(request({settings}))), /Invalid text zoom range/);
    }
  }
  {
    const originalOn = applicationContext.on, originalOff = applicationContext.off;
    applicationContext.on = () => { throw new Error('registration denied'); };
    const unavailable = new GYWebView(); unavailable.setProp('request', encoded(request()));
    unavailable.onControllerAttached(); assert.equal(unavailable.controller.loads.length, 1);
    unavailable.onDestroy(); applicationContext.on = originalOn;
    const failure = new GYWebView(); failure.setProp('request', encoded(request())); failure.onControllerAttached();
    applicationContext.off = () => { throw new Error('unregister failed'); };
    assert.doesNotThrow(() => failure.onDestroy()); assert.equal(failure.lifetime.disposed, true);
    applicationContext.off = originalOff;
    const late = new GYWebView();
    applicationContext.on = (...args) => { const id = originalOn(...args); late.onDestroy(); return id; };
    late.setProp('request', encoded(request())); late.onControllerAttached();
    assert.equal(late.environmentContext, null); assert.equal(environmentCallbacks.has(nextEnvironmentId), false);
    applicationContext.on = originalOn;
  }
  const bridgeRequest = request({ settings: { javaScriptEnabled: true }, security: { ...standard.security, appBridgeEnabled: true } });
  for (const initialBackground of [false, true]) {
    const owned = new GYWebView(); const events = [];
    owned.setProp('onEvent', event => events.push(event)); owned.setProp('pageOwnerActive', true);
    owned.setProp('visible', !initialBackground); owned.setProp('request', encoded(bridgeRequest)); owned.onControllerAttached();
    owned.onPageBegin('https://trusted.test/page'); owned.onPageVisible('https://trusted.test/page'); await flushNativeCallbacks();
    const controller = owned.controller; const port = controller.ports[0][0];
    const generation = owned.lifetime.generation;
    const task = deferred(); nextJavascript = task; const results = [];
    owned.call('evaluateJavascript', encoded({script: '1+1'}), value => results.push(value.result));
    owned.setProp('visible', false); task.resolve('2'); await flushNativeCallbacks();
    assert.deepEqual(results, ['2'], 'owned background preserves in-flight evaluation');
    assert.equal(owned.lifetime.generation, generation); assert.equal(port.closed, false);
    port.message(encoded({handlerName: 'background read', data: '{}'}));
    assert.equal(events.filter(event => event.type === 'bridgeMessage').length, 1);
    const background = []; owned.call('evaluateJavascript', encoded({script: '2+2'}), value => background.push(value.result));
    await flushNativeCallbacks(); assert.deepEqual(background, ['null'], 'owned background can submit read reply JavaScript');
    owned.setProp('visible', true); await flushNativeCallbacks();
    assert.equal(controller.deliveries.length, 1); assert.equal(owned.controller, controller);
    const lateTask = deferred(); nextJavascript = lateTask; const late = [];
    owned.call('evaluateJavascript', encoded({script: '3+3'}), value => late.push(value.result));
    owned.setProp('pageOwnerActive', false); lateTask.resolve('6'); await flushNativeCallbacks();
    assert.equal(port.closed, true); assert.deepEqual(late, []);
    port.message(encoded({handlerName: 'left', data: '{}'})); assert.equal(events.filter(event => event.type === 'bridgeMessage').length, 1);
    const denied = []; owned.call('evaluateJavascript', encoded({script: '4+4'}), value => denied.push(value.result));
    assert.deepEqual(denied, [null]); owned.onDestroy();
  }
  // null 显式恢复旧契约：后续隐藏仍撤销，而非被误解为永久 inactive。
  const nullableOwner = new GYWebView(); nullableOwner.setProp('pageOwnerActive', false); nullableOwner.setProp('pageOwnerActive', null);
  nullableOwner.setProp('request', encoded(bridgeRequest)); nullableOwner.onControllerAttached(); nullableOwner.onPageEnd('https://trusted.test/page');
  await flushNativeCallbacks(); assert.equal(nullableOwner.controller.deliveries.length, 1);
  nullableOwner.setProp('visible', false); assert.equal(nullableOwner.controller.ports[0][0].closed, true); nullableOwner.onDestroy();
  view.setProp('request', encoded(bridgeRequest));
  assert.equal(view.controller.loads.length, 0, 'new controller must wait for attachment');
  assert.equal(view.isRenderActive(view.renderToken - 1), false, 'old same-origin document cannot authorize new request');
  view.onControllerAttached();
  view.onPageBegin('https://trusted.test/page'); view.onPageVisible('https://trusted.test/page');
  await flushNativeCallbacks();
  assert.equal(view.controller.deliveries.length, 1);
  assert.equal(view.controller.deliveries[0].origin, 'https://trusted.test');
  const oldPorts = view.controller.ports[0];
  oldPorts[0].message(encoded({ handlerName: 'echo', data: '{}' }));
  const beforeHide = events.filter(event => event.type === 'bridgeMessage').length;
  assert.equal(beforeHide, 1);
  view.setProp('visible', false);
  assert.equal(oldPorts[0].closed, true); assert.equal(oldPorts[1].closed, true);
  oldPorts[0].message(encoded({ handlerName: 'stale', data: '{}' }));
  assert.equal(events.filter(event => event.type === 'bridgeMessage').length, beforeHide);
  view.setProp('visible', true); await flushNativeCallbacks(); await Promise.resolve();
  assert.equal(view.controller.deliveries.length, 2, 'visible resumes same-document handshake');
  oldPorts[0].message(encoded({ handlerName: 'still-stale', data: '{}' }));
  assert.equal(events.filter(event => event.type === 'bridgeMessage').length, beforeHide);
  const independentView = new GYWebView(); const independentEvents = [];
  independentView.setProp('onEvent', event => independentEvents.push(event));
  independentView.setProp('visible', true); independentView.setProp('request', encoded(independent));
  independentView.onControllerAttached(); independentView.onPageBegin('https://trusted.test/page'); independentView.onPageVisible('https://trusted.test/page');
  await flushNativeCallbacks();
  const independentOld = independentView.controller.ports[0][0];
  independentView.controller.url = 'https://shop.test:8443/item';
  independentView.onPageBegin(independentView.controller.url); independentView.onPageVisible(independentView.controller.url);
  await flushNativeCallbacks();
  assert.equal(independentOld.closed, true);
  independentOld.message(encoded({ handlerName: 'stale', data: '{}' }));
  assert.equal(independentView.controller.deliveries.length, 1, 'navigation-only origin cannot receive Bridge port');
  assert.equal(independentEvents.filter(event => event.type === 'bridgeMessage').length, 0);
  independentView.controller.url = 'https://trusted.test/next';
  independentView.onPageBegin(independentView.controller.url); independentView.onPageVisible(independentView.controller.url);
  await flushNativeCallbacks();
  assert.equal(independentView.controller.deliveries.length, 2, 'new trusted document receives a fresh port');
  independentView.controller.ports[1][0].message(encoded({ handlerName: 'fresh', data: '{}' }));
  assert.equal(independentEvents.filter(event => event.type === 'bridgeMessage').length, 1);
  independentView.onDestroy();
  const visibilityRace = new GYWebView(); visibilityRace.setProp('visible', false);
  visibilityRace.setProp('request', encoded(bridgeRequest)); visibilityRace.onControllerAttached();
  visibilityRace.onPageEnd('https://trusted.test/page');
  const showSync = deferred(); nextJavascript = showSync;
  visibilityRace.setProp('visible', true); visibilityRace.onPageEnd('https://trusted.test/page');
  await flushNativeCallbacks();
  assert.equal(visibilityRace.controller.deliveries.length, 0, 'page-end cannot handshake before visibility synchronization');
  showSync.resolve('null'); await flushNativeCallbacks(); await Promise.resolve();
  assert.equal(visibilityRace.controller.deliveries.length, 1, 'current visibility synchronization opens one channel');
  visibilityRace.setProp('visible', false);
  const staleShowSync = deferred(); nextJavascript = staleShowSync;
  visibilityRace.setProp('visible', true); visibilityRace.setProp('visible', false); visibilityRace.setProp('visible', true);
  await flushNativeCallbacks(); await Promise.resolve();
  assert.equal(visibilityRace.controller.deliveries.length, 2);
  staleShowSync.resolve('null'); await flushNativeCallbacks();
  assert.equal(visibilityRace.controller.deliveries.length, 2, 'stale hide/show generation never opens another channel');
  visibilityRace.setProp('visible', false); const replacedShow = deferred(); nextJavascript = replacedShow;
  visibilityRace.setProp('visible', true); const replacedController = visibilityRace.controller;
  visibilityRace.setProp('request', encoded(bridgeRequest)); replacedShow.resolve('null');
  await flushNativeCallbacks();
  assert.equal(replacedController.deliveries.length, 2, 'replaced controller completion never flushes old messages'); visibilityRace.onDestroy();
  const navigationDuringSync = new GYWebView(); navigationDuringSync.setProp('visible', false);
  navigationDuringSync.setProp('request', encoded(bridgeRequest)); navigationDuringSync.onControllerAttached();
  const navigationSync = deferred(); nextJavascript = navigationSync;
  navigationDuringSync.setProp('visible', true); navigationDuringSync.onPageBegin('https://trusted.test/next');
  navigationSync.resolve('null'); await flushNativeCallbacks();
  navigationDuringSync.onPageEnd('https://trusted.test/next'); await flushNativeCallbacks();
  assert.equal(navigationDuringSync.controller.deliveries.length, 1, 'new document resets cancelled visibility wait and handshakes');
  navigationDuringSync.onDestroy();
  const evalTask = deferred(); nextJavascript = evalTask; let late = 0;
  view.call('evaluateJavascript', encoded({ script: '1+1' }), () => late++);
  view.setProp('request', encoded(standard)); evalTask.resolve('2'); await Promise.resolve();
  assert.equal(late, 0, 'request change revokes JS completion');
  const resultBeforeDispose = events.length;
  view.onDestroy(); view.onPageEnd('https://trusted.test/late');
  assert.equal(events.length, resultBeforeDispose, 'dispose suppresses late events');
  const lifetime = new wire.CallbackLifetime(); const generation = lifetime.generation;
  lifetime.invalidate(); assert.equal(lifetime.current(generation), false); lifetime.dispose(); assert.equal(lifetime.current(lifetime.generation), false);

  const mediaView = new GYWebView();
  const mediaPolicy = request({ settings: { javaScriptEnabled: true }, security: { ...standard.security, mediaCaptureEnabled: true, fileChooserEnabled: true },
    navigationPolicy: { ...standard.navigationPolicy, navigationOrigins: { exactOrigins: ['https://trusted.test', 'https://other.test'], hostSuffixOrigins: [] } } });
  for (const state of ['background', 'left']) {
    const inactive = new GYWebView(); inactive.setProp('pageOwnerActive', true);
    inactive.setProp('request', encoded({...mediaPolicy, navigationPolicy: {...mediaPolicy.navigationPolicy, allowNewWindows: true}}));
    inactive.onControllerAttached(); inactive.onPageVisible('https://trusted.test/page'); await flushNativeCallbacks();
    if (state === 'background') inactive.setProp('visible', false); else inactive.setProp('pageOwnerActive', false);
    let denied = 0, geo = 0, exits = 0; const files = []; const calls = permissionCalls;
    inactive.permissionRequest({getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => assert.fail('inactive capture'), deny: () => denied++});
    inactive.geolocationShow({origin: 'https://trusted.test', geolocation: {invoke: (_origin, allowed) => {assert.equal(allowed, false); geo++;}}});
    inactive.selectFile({fileSelector: {isCapture: () => false, getAcceptType: () => [], getMode: () => 0}, result: {handleFileList: value => files.push(Array.from(value))}});
    inactive.enterFullscreen({exitFullScreen: () => exits++}, 1600, 900);
    const loads = inactive.controller.loads.length;
    inactive.rejectNewWindow({handler: {setWebController: value => assert.equal(value, null)}, targetUrl: 'https://trusted.test/next', isUserTrigger: true});
    assert.equal(denied, 1); assert.equal(geo, 1); assert.equal(exits, 1); assert.deepEqual(files, [[]]);
    assert.equal(inactive.controller.loads.length, loads); assert.equal(permissionCalls, calls); inactive.onDestroy();
  }

  mediaView.setProp('request', encoded(mediaPolicy)); mediaView.onControllerAttached(); mediaView.onPageVisible('https://trusted.test/page');
  if (!mediaIntegration) {
    for (const mediaCaptureEnabled of [true, false, undefined]) {
      mediaView.setProp('request', encoded({ ...mediaPolicy, security: { ...mediaPolicy.security, mediaCaptureEnabled } }));
      mediaView.onControllerAttached(); mediaView.onPageVisible('https://trusted.test/page');
      selectedFile = deferred(); const replies = [];
      mediaView.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => ['image/*', '.pdf'], getMode: () => 1 }, result: { handleFileList: files => replies.push(Array.from(files)) } });
      assert.deepEqual(Array.from(mediaView.lastHostFileRequest.acceptTypes), ['image/*', '.pdf']);
      assert.equal(mediaView.lastHostFileRequest.multiple, true);
      assert.equal(mediaView.lastHostFileRequest.capture, false);
      assert.equal(mediaView.lastHostFileRequest.captureEnabled, mediaCaptureEnabled === true, 'capture requires explicit policy opt-in; omitted JSON flag defaults to false');
      selectedFile.resolve(['file://picked/document.pdf']); await flushNativeCallbacks();
      mediaView.lastHostFileComplete(['file://picked/late.pdf']);
      assert.deepEqual(replies, [['file://picked/document.pdf']], 'duplicate host result is ignored');
    }
    mediaView.setProp('request', encoded(mediaPolicy)); mediaView.onControllerAttached(); mediaView.onPageVisible('https://trusted.test/page');
  }
  selectedFile = deferred(); const acceptedFiles = [];
  mediaView.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 }, result: { handleFileList: files => acceptedFiles.push(Array.from(files)) } });
  mediaView.setProp('visible', true);
  assert.equal(acceptedFiles.length, 0, 'repeated visible state keeps pending file selection');
  selectedFile.resolve(['file://picked/document.pdf']); await flushNativeCallbacks();
  assert.deepEqual(acceptedFiles, [['file://picked/document.pdf']], 'trusted document retains file selection with independent navigation');
  for (const outcome of ['resume', 'leave', 'navigate', 'originChange', 'destroy']) {
    const suspended = new GYWebView(); const replies = [];
    suspended.setProp('pageOwnerActive', true);
    suspended.setProp('request', encoded(mediaPolicy)); suspended.onControllerAttached(); suspended.onPageVisible('https://trusted.test/page');
    selectedFile = deferred();
    suspended.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    suspended.setProp('visible', false);
    assert.deepEqual(replies, [], `${outcome}: system picker hides but does not cancel`);
    if (outcome === 'leave') suspended.setProp('pageOwnerActive', false);
    if (outcome === 'navigate') suspended.onPageBegin('https://trusted.test/next');
    if (outcome === 'originChange') suspended.controller.url = 'https://foreign.test/page';
    if (outcome === 'destroy') suspended.onDestroy();
    selectedFile.resolve(['file://picked/document.pdf']); await flushNativeCallbacks();
    if (outcome === 'resume') {
      assert.deepEqual(replies, [], 'successful result waits until visible');
      suspended.setProp('visible', true);
      assert.deepEqual(replies, [['file://picked/document.pdf']], 'same page receives result after resume');
    } else assert.deepEqual(replies, [[]], `${outcome}: stale result cancelled exactly once`);
    suspended.onDestroy(); assert.equal(replies.length, 1);
  }
  for (const reason of ['leave', 'navigate', 'originChange']) {
    const suspended = new GYWebView(); const replies = [];
    suspended.setProp('pageOwnerActive', true); suspended.setProp('request', encoded(mediaPolicy));
    suspended.onControllerAttached(); suspended.onPageVisible('https://trusted.test/page'); selectedFile = deferred();
    suspended.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    suspended.setProp('visible', false); selectedFile.resolve(['file://picked/document.pdf']); await flushNativeCallbacks();
    assert.deepEqual(replies, []);
    if (reason === 'leave') suspended.setProp('pageOwnerActive', false);
    if (reason === 'navigate') suspended.onPageBegin('https://trusted.test/next');
    if (reason === 'originChange') suspended.controller.url = 'https://foreign.test/page';
    suspended.setProp('visible', true);
    assert.deepEqual(replies, [[]], `${reason} rejects result queued during background`);
    suspended.onDestroy(); assert.equal(replies.length, 1);
  }
  if (mediaIntegration) {
    const suspended = new GYWebView(); const replies = [];
    suspended.setProp('pageOwnerActive', true); suspended.setProp('request', encoded(mediaPolicy));
    suspended.onControllerAttached(); suspended.onPageVisible('https://trusted.test/page');
    permission = deferred(); capture = deferred();
    suspended.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/jpeg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    suspended.setProp('visible', false); permission.resolve({ authResults: [0] }); await flushNativeCallbacks();
    assert.equal(capture.profile, undefined, 'camera opens only after foreground resumes');
    suspended.setProp('visible', true); await flushNativeCallbacks();
    suspended.setProp('visible', false);
    capture.resolve({ resultCode: 0, resultUri: capture.profile.saveUri, mediaType: 'photo' }); await flushNativeCallbacks();
    assert.deepEqual(replies, [], 'captured file waits while hidden');
    suspended.setProp('visible', true); await flushNativeCallbacks();
    assert.deepEqual(replies, [[capture.profile.saveUri]]);
    suspended.onDestroy();
  }
  // 标准定位沿用权限说明管线：同源包括 iframe，拒绝跨源，不持久保存，撤销后不交付迟到结果。
  {
    const geo = new GYWebView(), replies = [], events = [];
    const geoPolicy = { ...mediaPolicy, sensitiveDiagnostics: true, permissionPresentation: 'HOST',
      security: { ...mediaPolicy.security, geolocationEnabled: true } };
    geo.setProp('request', encoded(geoPolicy)); geo.onControllerAttached(); geo.onPageVisible('https://trusted.test/page');
    geo.setProp('onEvent', value => events.push(value));
    const prompt = source => ({ origin: source, geolocation: { invoke: (...args) => replies.push(args) } });
    permissionStatus = 0;
    geo.geolocationShow(prompt('https://trusted.test')); await flushNativeCallbacks();
    assert.deepEqual(replies, [['https://trusted.test', true, false]]);
    geo.geolocationShow(prompt('https://other.test')); await flushNativeCallbacks();
    assert.deepEqual(replies.at(-1), ['https://other.test', false, false]);
    permissionStatus = 1; permission = deferred();
    const before = permissionCalls;
    geo.geolocationShow(prompt('https://trusted.test')); await flushNativeCallbacks();
    const explanation = events.at(-1);
    assert.equal(explanation.type, 'permissionExplanationRequested');
    assert.deepEqual(Array.from(explanation.permissions), ['LOCATION']);
    geo.setProp('visible', false); await flushNativeCallbacks();
    assert.deepEqual(replies.at(-1), ['https://trusted.test', false, false]);
    let accepted;
    geo.call('completePermissionExplanation', JSON.stringify({ requestId: explanation.requestId, accepted: true }), value => accepted = value.result);
    assert.equal(accepted, false); assert.equal(permissionCalls, before);
    geo.setProp('request', encoded({ ...geoPolicy, sensitiveDiagnostics: false }));
    assert.equal(geo.request.sensitiveDiagnostics, true, 'native privacy protection cannot downgrade');
    geo.onDestroy(); permissionStatus = 2;
  }
  for (const outcome of ['hidden', 'resumed', 'leave', 'navigate', 'replace', 'destroy', 'explanation', 'newHidden']) {
    const geo = new GYWebView(), replies = [], events = [];
    const policy = { ...mediaPolicy, permissionPresentation: 'HOST',
      security: { ...mediaPolicy.security, geolocationEnabled: true } };
    geo.setProp('pageOwnerActive', true); geo.setProp('request', encoded(policy));
    geo.onControllerAttached(); geo.onPageVisible('https://trusted.test/page');
    geo.setProp('onEvent', event => events.push(event));
    permissionStatus = 1; permission = deferred(); const calls = permissionCalls;
    if (outcome === 'newHidden') geo.setProp('visible', false);
    geo.geolocationShow({ origin: 'https://trusted.test', geolocation: {
      invoke: (...args) => replies.push(args) } }); await flushNativeCallbacks();
    if (outcome !== 'explanation' && outcome !== 'newHidden') {
      const explanation = events.at(-1);
      geo.call('completePermissionExplanation', JSON.stringify({ requestId: explanation.requestId, accepted: true }), () => {});
      await flushNativeCallbacks();
      assert.equal(permissionCalls, calls + 1, `${outcome}: system permission request is in flight`);
    }
    geo.setProp('visible', false); await flushNativeCallbacks();
    if (outcome === 'hidden' || outcome === 'resumed') assert.deepEqual(replies, [], 'temporary background preserves system request');
    if (outcome === 'resumed') geo.setProp('visible', true);
    if (outcome === 'leave') geo.setProp('pageOwnerActive', false);
    if (outcome === 'navigate') geo.onPageBegin('https://trusted.test/next');
    if (outcome === 'replace') geo.setProp('request', encoded(policy));
    if (outcome === 'destroy') geo.onDestroy();
    permission.resolve({ authResults: [0] }); await flushNativeCallbacks();
    assert.deepEqual(replies, [['https://trusted.test', outcome === 'hidden' || outcome === 'resumed', false]], outcome);
    if (outcome === 'explanation' || outcome === 'newHidden') assert.equal(permissionCalls, calls, 'hidden UI cannot launch system permission');
    geo.onDestroy(); assert.equal(replies.length, 1); permissionStatus = 2;
  }
  // HOST 仅接管说明，确认不是授权；旧/重复/撤销回执不能启动系统或交付旧页面。
  {
    const host = new GYWebView(), events = [];
    const hostPolicy = { ...mediaPolicy, permissionPresentation: 'HOST' };
    host.setProp('request', encoded(hostPolicy)); host.onControllerAttached(); host.onPageVisible('https://trusted.test/page');
    host.setProp('onEvent', event => events.push(event));
    permissionStatus = 1; permission = deferred(); const calls = permissionCalls, dialogs = permissionDialogs.length;
    let denied = 0, granted = 0;
    const request = () => host.permissionRequest({ getAccessibleResource: () => ['video', 'audio'], getOrigin: () => 'https://trusted.test', grant: () => granted++, deny: () => denied++ });
    const respond = (requestId, accepted) => { let result; host.call('completePermissionExplanation', JSON.stringify({ requestId, accepted }), value => result = value.result); return result; };
    request(); await flushNativeCallbacks();
    const first = events.at(-1); assert.equal(first.type, 'permissionExplanationRequested');
    const other = new GYWebView(); let otherId;
    other.setProp('request', encoded(hostPolicy)); other.onControllerAttached(); other.onPageVisible('https://trusted.test/page');
    other.setProp('onEvent', event => { if (event.type === 'permissionExplanationRequested') otherId = event.requestId; });
    other.permissionRequest({ getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => {}, deny: () => {} });
    await flushNativeCallbacks(); assert.notEqual(otherId, first.requestId, 'different native owners must not reuse explanation ids');
    other.onDestroy();
    assert.deepEqual(Array.from(first.permissions), ['CAMERA', 'MICROPHONE']);
    assert.equal(permissionCalls, calls); assert.equal(permissionDialogs.length, dialogs);
    assert.equal(respond(first.requestId, 'true'), false); assert.equal(respond('stale', true), false);
    assert.equal(respond(first.requestId, true), true); await flushNativeCallbacks();
    assert.equal(permissionCalls, calls + 1); assert.equal(granted, 0, 'UI confirmation is not OS authorization');
    assert.equal(respond(first.requestId, true), false);
    permission.resolve({ authResults: [0, 0] }); await flushNativeCallbacks(); assert.equal(granted, 1);
    request(); await flushNativeCallbacks(); const hidden = events.at(-1);
    host.setProp('visible', false); await flushNativeCallbacks();
    assert.equal(events.at(-1).type, 'permissionExplanationCancelled'); assert.equal(events.at(-1).requestId, hidden.requestId);
    assert.equal(denied, 1); assert.equal(respond(hidden.requestId, true), false); assert.equal(permissionCalls, calls + 1);
    host.setProp('visible', true); request(); await flushNativeCallbacks(); const declined = events.at(-1);
    assert.equal(respond(declined.requestId, false), true); await flushNativeCallbacks();
    assert.equal(events.at(-1).type, 'permissionExplanationRequested', 'host decline does not echo cancellation');
    assert.equal(denied, 2);
    const replies = []; host.setProp('pageOwnerActive', true);
    host.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/jpeg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    await flushNativeCallbacks(); const fileExplanation = events.at(-1);
    host.setProp('visible', false); await flushNativeCallbacks();
    assert.equal(respond(fileExplanation.requestId, true), false);
    assert.deepEqual(replies, [[]], 'HOST explanation hidden is cancelled, not treated as external picker');
    assert.equal(permissionCalls, calls + 1); host.onDestroy(); permissionStatus = 2;
  }
  {
    const host = new GYWebView(); const hostPolicy = { ...mediaPolicy, permissionPresentation: 'HOST' };
    host.setProp('request', encoded(hostPolicy)); host.onControllerAttached(); host.onPageVisible('https://trusted.test/page');
    permissionStatus = 1; let oldDenied = 0, freshExplanation;
    host.permissionRequest({ getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => assert.fail(), deny: () => oldDenied++ });
    await flushNativeCallbacks();
    host.setProp('onEvent', event => {
      if (event.type === 'permissionExplanationCancelled') {
        host.setProp('request', encoded({ ...hostPolicy, content: { type: 'url', url: 'https://trusted.test/fresh' } }));
        host.onControllerAttached(); host.onPageVisible('https://trusted.test/fresh');
        host.permissionRequest({ getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => {}, deny: () => {} });
      } else if (event.type === 'permissionExplanationRequested') freshExplanation = event;
    });
    host.setProp('request', encoded({ ...hostPolicy, content: { type: 'url', url: 'https://trusted.test/obsolete' } }));
    await flushNativeCallbacks();
    assert.equal(host.request.content.url, 'https://trusted.test/fresh', 'old setProp cannot overwrite Cancelled reentry');
    assert.ok(freshExplanation); assert.equal(host.hostPermissionExplanation.requestId, freshExplanation.requestId);
    assert.equal(oldDenied, 1); host.setProp('onEvent', () => {}); host.onDestroy(); permissionStatus = 2;
  }
  // 真实权限说明控制路径：确认前、退出转场中及 owner 撤销后均不能申请系统权限。
  {
    const explained = new GYWebView(); const events = [];
    explained.setProp('request', encoded(mediaPolicy)); explained.onControllerAttached(); explained.onPageVisible('https://trusted.test/page');
    explained.setProp('onEvent', event => events.push(event));
    permissionStatus = 1; permission = deferred(); const calls = permissionCalls;
    let denied = 0, granted = 0;
    const request = () => explained.permissionRequest({ getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => granted++, deny: () => denied++ });
    request(); await flushNativeCallbacks();
    assert.equal(permissionCalls, calls); const cancelled = permissionDialogs.at(-1);
    cancelled.options.complete(false); await flushNativeCallbacks(); assert.equal(denied, 1); assert.equal(permissionCalls, calls);
    request(); await flushNativeCallbacks(); const accepted = permissionDialogs.at(-1); assert.notEqual(accepted, cancelled);
    dialogClosing = deferred(); accepted.options.complete(true); await flushNativeCallbacks(); assert.equal(permissionCalls, calls);
    dialogClosing.resolve(); dialogClosing = null; await flushNativeCallbacks(); assert.equal(permissionCalls, calls + 1);
    permission.resolve({ authResults: [0] }); await flushNativeCallbacks(); assert.equal(granted, 1);
    request(); await flushNativeCallbacks(); const hidden = permissionDialogs.at(-1);
    explained.setProp('visible', false); await flushNativeCallbacks(); hidden.options.complete(true); await flushNativeCallbacks();
    assert.equal(permissionCalls, calls + 1); assert.equal(denied, 2); assert.equal(hidden.closed, true); assert.equal(hidden.disposed, true);
    explained.setProp('visible', true); permissionStatus = 3; request(); await flushNativeCallbacks();
    assert.equal(permissionCalls, calls + 1); assert.equal(events.some(event => event.type === 'permissionSettingsRequired'), false);
    permissionStatus = 0; request(); await flushNativeCallbacks(); assert.equal(granted, 2); assert.equal(permissionCalls, calls + 1);
    permissionStatus = 1;
    for (const failure of ['open', 'close']) {
      const deniedBefore = denied;
      dialogFailure = failure; request(); await flushNativeCallbacks();
      if (failure === 'close') { permissionDialogs.at(-1).options.complete(true); await flushNativeCallbacks(); }
      assert.equal(denied, deniedBefore + 1, `${failure} failure settles native permission once`);
      assert.equal(explained.cancelPermissionExplanation, null, `${failure} failure releases explanation owner`);
      assert.equal(permissionCalls, calls + 1, `${failure} failure must not request system permission`);
      dialogFailure = null;
    }
    const uiContext = explained.getUIContext;
    explained.getUIContext = () => null;
    const deniedBefore = denied; request(); await flushNativeCallbacks();
    assert.equal(denied, deniedBefore + 1, 'missing UI context denies without opening a system request');
    assert.equal(permissionCalls, calls + 1);
    assert.equal(explained.cancelPermissionExplanation, null);
    explained.getUIContext = uiContext;
    explained.onDestroy(); permissionStatus = 2;
  }
  if (mediaIntegration) {
  // 文件扩展名、混合输入和系统权限都走真实 selector/owner 路径。
  for (const [accept, expected] of [['.jpg,.jpeg', 'photo'], ['.mp4', 'video'], ['image/jpeg,video/mp4', 'video']]) {
    const view = new GYWebView(), events = [], replies = [];
    view.setProp('onEvent', event => events.push(event));
    view.setProp('request', encoded({ ...mediaPolicy, permissionPresentation: 'HOST' }));
    view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    permissionStatuses = { 'ohos.permission.CAMERA': 0, 'ohos.permission.MICROPHONE': 1 };
    permission = deferred(); capture = deferred(); captureChoice = deferred();
    const calls = permissionCalls;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => [accept] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    if (accept.includes('video/mp4')) {
      assert.deepEqual(Array.from(captureChoice.options.buttons, button => button.color), ['sys.color.font_primary', 'sys.color.font_primary']);
      captureChoice.resolve({ index: 1 }); await flushNativeCallbacks();
    }
    if (expected === 'video') {
      const explanation = events.find(event => event.type === 'permissionExplanationRequested');
      assert.deepEqual(Array.from(explanation.permissions), ['MICROPHONE']);
      view.call('completePermissionExplanation', JSON.stringify({ requestId: explanation.requestId, accepted: true }), () => {});
      await flushNativeCallbacks(); assert.equal(permissionCalls, calls + 1);
      assert.deepEqual(requestedPermissions, ['ohos.permission.CAMERA', 'ohos.permission.MICROPHONE']);
      permission.resolve({ authResults: [0, 0] }); await flushNativeCallbacks();
    } else { await flushNativeCallbacks(); assert.equal(permissionCalls, calls); }
    assert.equal(capture.types[0], expected);
    capture.resolve({ resultCode: 0, resultUri: capture.profile.saveUri, mediaType: expected });
    await flushNativeCallbacks(); assert.deepEqual(replies, [[capture.profile.saveUri]]);
    view.onDestroy();
  }
  for (const scenario of ['png', 'extension', 'encodeFailure', 'badPng', 'oversize', 'revoked']) {
    const view = new GYWebView(), replies = [];
    view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    permissionStatuses = { 'ohos.permission.CAMERA': 0 }; capture = deferred(); pngPacking = deferred(); pngReleased = 0;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => [scenario === 'extension' ? '.png' : 'image/png'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    await flushNativeCallbacks(); capture.resolve({ resultCode: 0, resultUri: capture.profile.saveUri, mediaType: 'photo' });
    await flushNativeCallbacks(); assert.ok(pngPacking.fd.endsWith('.png')); assert.deepEqual(replies, []);
    if (scenario === 'revoked') view.onDestroy();
    if (scenario === 'badPng') pngValid = false;
    if (scenario === 'oversize') fileSize = 50 * 1024 * 1024 + 1;
    if (scenario === 'encodeFailure') pngPacking.reject(Error('encode failed')); else pngPacking.resolve();
    await flushNativeCallbacks(); await flushNativeCallbacks();
    assert.equal(pngReleased, 2, 'image source and packer released');
    if (scenario === 'png' || scenario === 'extension') assert.deepEqual(replies, [['file://' + pngPacking.fd]]);
    else { assert.deepEqual(replies, [[]]); assert.ok(deletedFiles.includes(pngPacking.fd), `${scenario} removes PNG`); }
    assert.ok(pickerSeeks.some(seek => seek[0] === capture.profile.saveUri.replace('file://', '') && seek[1] === 0 && seek[2] === 0));
    if (scenario !== 'encodeFailure' && scenario !== 'revoked') assert.ok(pickerSeeks.some(seek => seek[0] === pngPacking.fd && seek[1] === 0 && seek[2] === 0));
    fileSize = 16; pngValid = true; view.onDestroy();
  }
  for (const failure of ['packer', 'source', 'close']) {
    const view = new GYWebView(), replies = [];
    view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    permissionStatuses = { 'ohos.permission.CAMERA': 0 }; capture = deferred(); pngPacking = deferred(); pngReleased = 0;
    pngCleanupFailure = failure; const priorCloses = pickerCloses.length;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/png'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    await flushNativeCallbacks(); capture.resolve({ resultCode: 0, resultUri: capture.profile.saveUri, mediaType: 'photo' });
    await flushNativeCallbacks(); pngPacking.resolve(); await flushNativeCallbacks(); await flushNativeCallbacks();
    const closes = pickerCloses.slice(priorCloses);
    assert.equal(pngReleased, 2, `${failure}: both image resources are released`);
    assert.ok(closes.includes(pngPacking.fd), `${failure}: target descriptor closed`);
    assert.ok(closes.includes(capture.profile.saveUri.replace('file://', '')), `${failure}: input descriptor closed`);
    assert.deepEqual(replies, [[]]); pngCleanupFailure = null; view.onDestroy();
  }
  {
    const view = new GYWebView(), events = [], replies = [];
    view.setProp('onEvent', event => events.push(event)); view.setProp('request', encoded(mediaPolicy));
    view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    permissionStatuses = { 'ohos.permission.CAMERA': -1, 'ohos.permission.MICROPHONE': 0 };
    const calls = permissionCalls;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['.jpg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    await flushNativeCallbacks(); assert.equal(permissionCalls, calls);
    assert.deepEqual(Array.from(events.find(event => event.type === 'permissionSettingsRequired').permissions), ['CAMERA']);
    assert.deepEqual(replies, [[]]); view.onDestroy();
  }
  {
    const view = new GYWebView(), events = [], replies = [];
    view.setProp('onEvent', event => events.push(event));
    view.setProp('request', encoded({ ...mediaPolicy, permissionPresentation: 'HOST' }));
    view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    permissionStatuses = { 'ohos.permission.CAMERA': 1 }; permission = deferred();
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['.jpeg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    await flushNativeCallbacks(); const explanation = events.find(event => event.type === 'permissionExplanationRequested');
    assert.deepEqual(Array.from(explanation.permissions), ['CAMERA']);
    view.call('completePermissionExplanation', JSON.stringify({ requestId: explanation.requestId, accepted: true }), () => {});
    await flushNativeCallbacks(); permission.resolve({ authResults: [-1], dialogShownResults: [false] }); await flushNativeCallbacks();
    assert.deepEqual(replies, [[]]); assert.equal(events.some(event => event.type === 'permissionSettingsRequired'), false);
    view.onDestroy();
  }
  {
    const view = new GYWebView(), replies = [];
    view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    captureChoice = deferred(); const calls = permissionCalls;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/*,video/*'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    view.onDestroy(); captureChoice.resolve({ index: 1 }); await flushNativeCallbacks();
    assert.equal(permissionCalls, calls); assert.deepEqual(replies, [[]], 'late menu choice settles only once');
  }
  {
    const view = new GYWebView(), replies = [];
    view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    const calls = permissionCalls;
    view.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['.unknown'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    assert.deepEqual(replies, [[]]); assert.equal(permissionCalls, calls); view.onDestroy();
  }
  }
  permissionStatuses = null; permissionStatus = 2;
  permission = deferred(); let acceptedMedia = 0;
  mediaView.permissionRequest({ getAccessibleResource: () => ['video', 'audio'], getOrigin: () => 'https://trusted.test', grant: () => acceptedMedia++, deny: () => assert.fail('trusted media denied') });
  permission.resolve({ authResults: [0, 0] }); await flushNativeCallbacks();
  assert.equal(acceptedMedia, 1, 'trusted document retains camera and microphone with independent navigation');
  if (mediaIntegration) {
  const captureEvents = []; mediaView.setProp('onEvent', event => captureEvents.push(event));
  let captureCompletions = 0;
  permission = deferred(); capture = deferred();
  const captureResponses = [];
  mediaView.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/*'] }, result: { handleFileList: files => { captureCompletions++; captureResponses.push(Array.from(files)); } } });
  const captureController = mediaView.controller;
  const captureGeneration = mediaView.lifetime.generation;
  mediaView.setProp('request', encoded({ ...mediaPolicy, navigationPolicy: { ...mediaPolicy.navigationPolicy, blockedRules: [strictMallRule] } }));
  assert.equal(mediaView.controller, captureController); assert.equal(mediaView.lifetime.generation, captureGeneration);
  permission.resolve({ authResults: [0] }); await flushNativeCallbacks();
  assert.equal(capture.types[0], 'photo');
  capture.resolve({ resultCode: 0, resultUri: capture.profile.saveUri, mediaType: 'photo' });
  await flushNativeCallbacks();
  assert.equal(captureCompletions, 1); assert.deepEqual(captureResponses, [[capture.profile.saveUri]]);
  assert.equal(captureEvents.some(event => event.type === 'capabilityUnsupported'), false);
  const capturedPath = capture.profile.saveUri.replace('file://', '');
  const priorDeletes = deletedFiles.filter(path => path === capturedPath).length;
  selectedFile = deferred(); const cancelledSelection = [];
  mediaView.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => ['image/*'], getMode: () => 0 }, result: { handleFileList: files => cancelledSelection.push(Array.from(files)) } });
  selectedFile.resolve({ photoUris: [] }); await new Promise(resolve => setTimeout(resolve, 10));
  assert.deepEqual(cancelledSelection, [[]]);
  assert.equal(deletedFiles.filter(path => path === capturedPath).length, priorDeletes, 'later cancellation retains previously delivered capture');
  mediaView.setProp('visible', false);
  assert.equal(deletedFiles.filter(path => path === capturedPath).length, priorDeletes, 'temporary invisibility retains delivered capture');
  mediaView.setProp('visible', true); mediaView.onPageBegin('https://trusted.test/next');
  assert.equal(deletedFiles.filter(path => path === capturedPath).length, priorDeletes + 1, 'navigation revokes delivered capture');
  mediaView.onPageVisible('https://trusted.test/page');
  for (const revoke of ['navigate', 'request', 'hide', 'destroy']) {
    const captured = new GYWebView(); captured.setProp('request', encoded(mediaPolicy)); captured.onControllerAttached(); captured.onPageVisible('https://trusted.test/page');
    permission = deferred(); capture = deferred(); const replies = [];
    captured.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/jpeg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    permission.resolve({ authResults: [0] }); await flushNativeCallbacks();
    const savedUri = capture.profile.saveUri;
    if (revoke === 'navigate') captured.onPageBegin('https://trusted.test/next');
    else if (revoke === 'request') captured.setProp('request', encoded(mediaPolicy));
    else if (revoke === 'hide') captured.setProp('visible', false);
    else captured.onDestroy();
    capture.resolve({ resultCode: 0, resultUri: savedUri, mediaType: 'photo' }); await flushNativeCallbacks();
    assert.deepEqual(replies, [[]], `${revoke} discards late capture exactly once`);
    assert.ok(deletedFiles.includes(savedUri.replace('file://', '')), `${revoke} cleans output`); captured.onDestroy();
  }
  for (const reason of ['denied', 'cancel', 'wrongUri', 'wrongType', 'badHeader', 'empty', 'oversize']) {
    const captured = new GYWebView(); const capturedEvents = []; captured.setProp('onEvent', event => capturedEvents.push(event));
    captured.setProp('request', encoded(mediaPolicy)); captured.onControllerAttached(); captured.onPageVisible('https://trusted.test/page');
    permission = deferred(); capture = deferred(); const replies = [];
    captured.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/jpeg'] }, result: { handleFileList: files => replies.push(Array.from(files)) } });
    permission.resolve(reason === 'denied' ? { authResults: [-1], dialogShownResults: [false] } : { authResults: [0] });
    await flushNativeCallbacks();
    if (reason !== 'denied') {
      captureHeaderValid = reason !== 'badHeader'; fileSize = reason === 'empty' ? 0 : reason === 'oversize' ? 50 * 1024 * 1024 + 1 : 16;
      capture.resolve({ resultCode: reason === 'cancel' ? -1 : 0, resultUri: reason === 'wrongUri' ? 'file://foreign' : capture.profile.saveUri, mediaType: reason === 'wrongType' ? 'video' : 'photo' });
      await flushNativeCallbacks();
    }
    assert.deepEqual(replies, [[]], `${reason} capture must not report success`);
    assert.equal(capturedEvents.some(event => event.type === 'permissionSettingsRequired'), false, 'first request denial does not force settings');
    fileSize = 16; captureHeaderValid = true; captured.onDestroy();
  }
  const captureCount = captureEvents.length;
  mediaView.controller.url = 'https://trusted.test.evil/';
  mediaView.selectFile({ fileSelector: { isCapture: () => true, getAcceptType: () => ['image/*'] }, result: { handleFileList: files => { captureCompletions++; assert.equal(files.length, 0); } } });
  assert.equal(captureEvents.length, captureCount, 'untrusted page cannot trigger capability feedback');
  mediaView.controller.url = 'https://trusted.test/page';
  }
  permission = deferred(); let grants = 0; let denials = 0;
  mediaView.permissionRequest({ getAccessibleResource: () => ['video'], getOrigin: () => 'https://trusted.test', grant: () => grants++, deny: () => denials++ });
  mediaView.setProp('visible', false); permission.resolve({ authResults: [0] }); await Promise.resolve();
  assert.equal(grants, 0); assert.equal(denials, 1, 'hidden media prompt is settled exactly once');
  mediaView.setProp('visible', true); selectedFile = deferred(); const fileResponses = [];
  mediaView.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 }, result: { handleFileList: files => fileResponses.push(files) } });
  mediaView.onDestroy(); selectedFile.resolve(['file://picked/document']); await Promise.resolve();
  assert.equal(fileResponses.length, 1); assert.equal(fileResponses[0].length, 0, 'disposed picker cannot return a file');

  for (const revoke of ['navigate', 'request', 'hide']) {
    const pickerView = new GYWebView(); pickerView.setProp('request', encoded(mediaPolicy)); pickerView.onControllerAttached(); pickerView.onPageVisible('https://trusted.test/page');
    selectedFile = deferred(); const responses = [];
    pickerView.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 }, result: { handleFileList: files => responses.push(files) } });
    if (revoke === 'navigate') pickerView.onPageBegin('https://trusted.test/next');
    else if (revoke === 'request') pickerView.setProp('request', encoded(mediaPolicy));
    else pickerView.setProp('visible', false);
    const beforeLateOpens = fileOpens;
    selectedFile.resolve(['file://picked/document']); await flushNativeCallbacks();
    assert.equal(fileOpens, beforeLateOpens, `${revoke} late picker cannot read URI`);
    assert.equal(responses.length, 1, `${revoke} completes FileSelectorResult once`);
    assert.equal(responses[0].length, 0, `${revoke} discards late file URI`); pickerView.onDestroy();
  }
  if (mediaIntegration) {
  // 非 capture 使用系统媒体选择器；混有未知、文档或通配类型则保留文档选择器。
  for (const [accept, expected, mime] of [
    [['image/*'], 'photo', 'image/*'], [['.jpg', 'image/png'], 'photo', 'image/*'],
    [['video/mp4'], 'photo', 'video/*'], [['.mp4'], 'photo', 'video/*'],
    [['image/*', '.mp4'], 'photo', '*/*'], [['image/*', '.unknown'], 'document', null],
    [['image/*', '.pdf'], 'document', null], [['*/*'], 'document', null], [[], 'document', null],
  ]) {
    const view = new GYWebView(); view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    selectedFile = deferred(); pickerCalls = []; const responses = [];
    view.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => accept, getMode: () => 1 }, result: { handleFileList: files => responses.push(Array.from(files)) } });
    assert.equal(pickerCalls[0][0], expected); assert.equal(pickerCalls[0][1].maxSelectNumber, 10);
    if (mime) assert.equal(pickerCalls[0][1].MIMEType, mime);
    selectedFile.resolve(expected === 'photo' ? { photoUris: [] } : []);
    await new Promise(resolve => setTimeout(resolve, 10)); assert.deepEqual(responses, [[]]); view.onDestroy();
  }
  for (const scenario of ['valid', 'mismatch', 'overcount', 'oversize', 'late']) {
    const view = new GYWebView(); view.setProp('request', encoded(mediaPolicy)); view.onControllerAttached(); view.onPageVisible('https://trusted.test/page');
    selectedFile = deferred(); const responses = [];
    const priorPermissionCalls = permissionCalls; pickerCalls = [];
    view.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => ['image/*'], getMode: () => 0 }, result: { handleFileList: files => responses.push(Array.from(files)) } });
    assert.equal(pickerCalls[0][1].maxSelectNumber, 1); assert.equal(permissionCalls, priorPermissionCalls);
    if (scenario === 'late') view.onDestroy();
    const values = scenario === 'mismatch' ? ['file://media/a.mp4'] : scenario === 'overcount' ? ['file://media/a.jpg', 'file://media/b.jpg'] : ['file://media/a.jpg'];
    if (scenario === 'oversize') fileSize = 50 * 1024 * 1024 + 1;
    selectedFile.resolve({ photoUris: values }); await new Promise(resolve => setTimeout(resolve, 10));
    assert.deepEqual(responses, [scenario === 'valid' ? values : []], scenario); fileSize = 16; view.onDestroy();
  }
  }
  // 按当前主文档重新核验权限，不依赖 begin 回调是否已经到达。
  for (const reason of ['unsupported', 'foreignOrigin', 'originChanged', 'partialGrant', 'settingsDenied']) {
    const permissionView = new GYWebView(); const permissionEvents = [];
    permissionView.setProp('onEvent', event => permissionEvents.push(event));
    permissionView.setProp('request', encoded(mediaPolicy)); permissionView.onControllerAttached();
    permissionView.onPageVisible('https://trusted.test/page');
    permission = deferred(); let settledGrants = 0; let settledDenials = 0;
    permissionView.permissionRequest({
      getAccessibleResource: () => reason === 'unsupported' ? ['video', 'unknown'] : ['video', 'audio'],
      getOrigin: () => reason === 'foreignOrigin' ? 'https://foreign.test' : 'https://trusted.test',
      grant: () => settledGrants++, deny: () => settledDenials++,
    });
    if (reason === 'originChanged') permissionView.controller.url = 'https://foreign.test/page';
    permission.resolve(reason === 'partialGrant' ? { authResults: [0] } : reason === 'settingsDenied' ?
      { authResults: [-1, 0], dialogShownResults: [false, false] } : { authResults: [0, 0] });
    await flushNativeCallbacks();
    assert.equal(settledGrants, 0, `${reason} never grants capture`);
    assert.equal(settledDenials, 1, `${reason} settles once`);
    const settingsEvents = permissionEvents.filter(event => event.type === 'permissionSettingsRequired');
    assert.equal(settingsEvents.length, 0, 'a fresh denial does not force settings');
    permissionView.onDestroy(); assert.equal(settledDenials, 1, `${reason} is not settled again at destroy`);
  }
  // 选择器返回前 URL 已切到异源，尚未收到导航回调也不能暴露文件 URI。
  const changedPicker = new GYWebView(); const changedFiles = [];
  changedPicker.setProp('request', encoded(mediaPolicy)); changedPicker.onControllerAttached();
  changedPicker.onPageVisible('https://trusted.test/page'); selectedFile = deferred();
  changedPicker.selectFile({ fileSelector: { isCapture: () => false, getAcceptType: () => [], getMode: () => 0 },
    result: { handleFileList: files => changedFiles.push(Array.from(files)) } });
  changedPicker.controller.url = 'https://foreign.test/page';
  selectedFile.resolve(['file://picked/secret']); await flushNativeCallbacks();
  assert.deepEqual(changedFiles, [[]]); changedPicker.onDestroy(); assert.equal(changedFiles.length, 1);

  const fullscreenView = new GYWebView(); fullscreenView.setProp('request', encoded(standard)); fullscreenView.onControllerAttached();
  const orientations = []; const layouts = [];
  windowObject.getLastWindow = async () => ({ getPreferredOrientation: () => 0, getWindowProperties: () => ({ isLayoutFullScreen: false }),
    setPreferredOrientation: async value => orientations.push(value), setWindowLayoutFullScreen: async value => layouts.push(value) });
  let exits = 0;
  fullscreenView.enterFullscreen({ exitFullScreen: () => exits++ }, 1600, 900);
  await fullscreenView.windowTask;
  let consumed;
  fullscreenView.call('goBack', null, result => consumed = result.result);
  await fullscreenView.windowTask;
  assert.equal(consumed, true); assert.equal(exits, 1); assert.deepEqual(orientations, [1, 0]); assert.deepEqual(layouts, [true, false]);
  fullscreenView.call('exitFullscreen', null, result => consumed = result.result); assert.equal(consumed, false);
  fullscreenView.onDestroy();

  // ArkWeb 无参退出事件：同 render 确认退出前拒绝新进入，Window 恢复不等待事件。
  const rapid = new GYWebView(); let firstRapidExit = 0; let rejectedRapidExit = 0; let currentRapidExit = 0;
  rapid.enterFullscreen({ exitFullScreen: () => firstRapidExit++ }, 1600, 900); await rapid.windowTask;
  rapid.exitFullscreen();
  rapid.enterFullscreen({ exitFullScreen: () => rejectedRapidExit++ }, 1600, 900);
  assert.equal(firstRapidExit, 1); assert.equal(rejectedRapidExit, 1); assert.equal(rapid.fullscreenHandler, null);
  await rapid.windowTask;
  assert.equal(layouts.at(-1), false, 'Window restores without waiting for native exit confirmation');
  assert.equal(rapid.nativeExitPending, true);
  rapid.nativeFullscreenExited();
  assert.equal(rapid.nativeExitPending, false, 'late A exit acknowledges the gate without touching a later handler');
  const currentRapidHandler = { exitFullScreen: () => currentRapidExit++ };
  rapid.enterFullscreen(currentRapidHandler, 1600, 900); await rapid.windowTask;
  assert.equal(rapid.fullscreenHandler, currentRapidHandler);
  rapid.nativeFullscreenExited(); await rapid.windowTask;
  assert.equal(rapid.fullscreenHandler, null); assert.equal(currentRapidExit, 0, 'native exit must not ask already-exited handler to exit again');
  rapid.onDestroy();

  const sourceChanged = new GYWebView(); sourceChanged.setProp('request', encoded(standard));
  const oldRender = sourceChanged.renderToken;
  sourceChanged.enterFullscreen({ exitFullScreen() {} }, 1600, 900); await sourceChanged.windowTask;
  sourceChanged.exitFullscreen(); sourceChanged.setProp('request', encoded(standard));
  assert.equal(sourceChanged.nativeExitPending, false, 'new Controller/render clears only old-render gate');
  const sourceHandler = { exitFullScreen() {} };
  sourceChanged.enterFullscreen(sourceHandler, 1600, 900); await sourceChanged.windowTask;
  sourceChanged.nativeFullscreenExited(oldRender);
  assert.equal(sourceChanged.fullscreenHandler, sourceHandler, 'old render exit cannot clear new source fullscreen');
  sourceChanged.nativeFullscreenExited(sourceChanged.renderToken); await sourceChanged.windowTask; sourceChanged.onDestroy();

  const synchronouslyExited = new GYWebView();
  synchronouslyExited.enterFullscreen({ exitFullScreen: () => synchronouslyExited.nativeFullscreenExited() }, 1600, 900);
  await synchronouslyExited.windowTask; synchronouslyExited.exitFullscreen(); await synchronouslyExited.windowTask;
  assert.equal(synchronouslyExited.nativeExitPending, false, 'gate is set before synchronously emitted native exit');
  synchronouslyExited.onDestroy();

  const destroyedActive = new GYWebView(); let destroyedHandlerExit = 0;
  destroyedActive.enterFullscreen({ exitFullScreen: () => destroyedHandlerExit++ }, 1600, 900); await destroyedActive.windowTask;
  destroyedActive.onDestroy(); await destroyedActive.windowTask;
  const afterDestroyWindowCalls = layouts.length + orientations.length;
  destroyedActive.nativeFullscreenExited();
  destroyedActive.enterFullscreen({ exitFullScreen: () => destroyedHandlerExit++ }, 1600, 900);
  assert.equal(destroyedHandlerExit, 2); assert.equal(layouts.length + orientations.length, afterDestroyWindowCalls);

  const componentSource = fs.readFileSync(path.join(root, 'WebViewComponent.ets'), 'utf8');
  assert.ok(componentSource.includes('nativeFullscreenExited(token)'), 'ArkUI exit events carry render ownership into acknowledgment');

  const barCalls = []; let firstExit = 0; let secondExit = 0;
  const sharedFullscreenWindow = { getPreferredOrientation: () => 0,
    getWindowProperties: () => ({ isLayoutFullScreen: false, isFullScreen: false }),
    setPreferredOrientation: async value => orientations.push(value),
    setWindowSystemBarEnable: async value => barCalls.push(Array.from(value)),
    setWindowLayoutFullScreen: async value => layouts.push(value) };
  windowObject.getLastWindow = async () => sharedFullscreenWindow;
  class HostPolicyView extends GYWebView {
    fullscreenPolicy(width, height) {
      return { enterOrientation: width <= 0 || height <= 0 || width > height ? 1 : undefined,
        unspecifiedExitOrientation: 2, enterSystemBars: [],
        exitSystemBarsWhenFullscreen: [], exitSystemBarsWhenNotFullscreen: ['status', 'navigation'] };
    }
  }
  const firstFull = new HostPolicyView(); const secondFull = new HostPolicyView();
  firstFull.enterFullscreen({ exitFullScreen: () => firstExit++ }, 0, 0); await firstFull.windowTask;
  secondFull.enterFullscreen({ exitFullScreen: () => secondExit++ }, 0, 0); await secondFull.windowTask;
  assert.equal(firstExit, 1, 'new shared owner exits old ArkWeb handler');
  firstFull.onDestroy(); await firstFull.windowTask;
  assert.deepEqual(barCalls, [[], []], 'old destruction cannot restore new view');
  secondFull.exitFullscreen(); await secondFull.windowTask;
  assert.equal(secondExit, 1); assert.deepEqual(barCalls, [[], [], ['status', 'navigation']]);
  assert.equal(orientations.at(-1), 2, 'host UNSPECIFIED fallback is explicit policy');
  secondFull.onDestroy();

  // 覆写只选择真实 controller；全屏替换、恢复仍执行生产 WindowPolicy lease。
  const mainPolicy = new policyExports.WindowPolicyController();
  const audiencePolicy = new policyExports.WindowPolicyController();
  function scopedWindow() {
    const state = { orientation: 0, layout: false };
    return { state, getPreferredOrientation: () => state.orientation,
      getWindowProperties: () => ({ isLayoutFullScreen: state.layout, isFullScreen: false }),
      setPreferredOrientation: async value => { state.orientation = value; },
      setWindowLayoutFullScreen: async value => { state.layout = value; } };
  }
  class ScopedPolicyView extends GYWebView {
    windowPolicyController() { return this.selectedPolicy; }
    getUIContext() { return { getPromptAction: () => ({ openCustomDialog: content => { if (dialogFailure === 'open') throw new Error('native dialog open failed'); permissionDialogs.push(content); return Promise.resolve(); }, closeCustomDialog: content => { if (dialogFailure === 'close') throw new Error('native dialog close failed'); return (dialogClosing ? dialogClosing.promise : Promise.resolve()).then(() => { content.closed = true; }); } }), getHostContext: () => this.windowContext }; }
  }
  const mainWindow = scopedWindow(); const audienceWindow = scopedWindow();
  windowObject.getLastWindow = async context => context.window;
  const mainFull = new ScopedPolicyView(); mainFull.selectedPolicy = mainPolicy; mainFull.windowContext = { window: mainWindow };
  const audienceFull = new ScopedPolicyView(); audienceFull.selectedPolicy = audiencePolicy; audienceFull.windowContext = { window: audienceWindow };
  let mainExit = 0; let audienceExit = 0; let replacementExit = 0;
  mainFull.enterFullscreen({ exitFullScreen: () => mainExit++ }, 1600, 900); await mainFull.windowTask;
  audienceFull.enterFullscreen({ exitFullScreen: () => audienceExit++ }, 1600, 900); await audienceFull.windowTask;
  assert.equal(mainExit, 0, 'different controllers never replace another Ability full screen');
  assert.equal(audienceExit, 0); assert.equal(mainWindow.state.layout, true); assert.equal(audienceWindow.state.layout, true);
  const mainReplacement = new ScopedPolicyView(); mainReplacement.selectedPolicy = mainPolicy; mainReplacement.windowContext = mainFull.windowContext;
  mainReplacement.enterFullscreen({ exitFullScreen: () => replacementExit++ }, 1600, 900); await mainReplacement.windowTask;
  assert.equal(mainExit, 1, 'the selected same controller retains the existing replacement rule');
  assert.equal(audienceExit, 0); assert.equal(mainWindow.state.layout, true); assert.equal(audienceWindow.state.layout, true);
  mainFull.onDestroy(); await mainFull.windowTask;
  assert.equal(mainWindow.state.layout, true, 'old owner destruction cannot restore its replacement');
  audienceFull.exitFullscreen(); await audienceFull.windowTask;
  assert.equal(audienceExit, 1); assert.equal(audienceWindow.state.layout, false);
  assert.equal(mainWindow.state.layout, true, 'restoring another Ability cannot alter the active window');
  mainReplacement.exitFullscreen(); await mainReplacement.windowTask;
  assert.equal(replacementExit, 1); assert.equal(mainWindow.state.layout, false); assert.equal(mainWindow.state.orientation, 0);
  audienceFull.onDestroy(); mainReplacement.onDestroy();

  const lateWindow = deferred(); let lateWindowCalls = 0;
  windowObject.getLastWindow = () => lateWindow.promise;
  const destroyedFull = new GYWebView();
  destroyedFull.enterFullscreen({ exitFullScreen() {} }, 1600, 900);
  await Promise.resolve(); destroyedFull.onDestroy();
  lateWindow.resolve({ getPreferredOrientation: () => 0, getWindowProperties: () => ({}),
    setPreferredOrientation: async () => lateWindowCalls++, setWindowLayoutFullScreen: async () => lateWindowCalls++ });
  await destroyedFull.windowTask;
  assert.equal(lateWindowCalls, 0, 'destroy before Window resolution never mutates window');

  // 执行真正的 document-start closure，拒绝来自 iframe 或页面伪造的消息端口。
  const bridgeSource = fs.readFileSync(path.join(root, 'GYWebView.ets'), 'utf8').match(/const BRIDGE_BOOTSTRAP: string = `([\s\S]*?)`;/)[1];
  const listeners = {}; const top = { addEventListener: (name, callback) => listeners[name] = callback }; top.top = top;
  vm.runInNewContext(bridgeSource, { window: top, console, TextEncoder });
  assert.equal(top.GYWebViewBridge.postMessage('early', '{}'), true);
  const sent = []; const transferred = { close() {}, postMessage: message => sent.push(message) };
  listeners.message({ isTrusted: true, source: {}, data: 'GYWebViewChannel', ports: [transferred] }); assert.equal(sent.length, 0);
  listeners.message({ isTrusted: false, source: null, data: 'GYWebViewChannel', ports: [transferred] }); assert.equal(sent.length, 0);
  listeners.message({ isTrusted: true, source: null, data: 'GYWebViewChannel', ports: [transferred] }); assert.equal(sent.length, 1);
  assert.equal(top.GYWebViewBridge.postMessage('ready', '{}'), true); assert.equal(sent.length, 2);
  assert.equal(top.GYWebViewBridge.postMessage('x', 'x'.repeat(65537)), false);
  assert.equal(top.GYWebViewBridge.postMessage('x', '字'.repeat(30000)), false, 'limit counts UTF-8 bytes');
  // 执行真实 bootstrap：保留可见首航队列，隐藏初始/撤销队列不能在恢复时 flush。
  for (const initiallyVisible of [true, false]) {
    const visibilityListeners = {}; const visibilityTop = { __GY_WEBVIEW_VISIBLE__: initiallyVisible,
      addEventListener: (name, callback) => visibilityListeners[name] = callback }; visibilityTop.top = visibilityTop;
    vm.runInNewContext(bridgeSource, { window: visibilityTop, TextEncoder });
    assert.equal(visibilityTop.GYWebViewBridge.postMessage('before-hide', '{}'), initiallyVisible);
    visibilityTop.__GY_WEBVIEW_VISIBLE__ = false; visibilityListeners.GYWebViewVisibility();
    assert.equal(visibilityTop.GYWebViewBridge.postMessage('hidden-init', '{}'), false);
    visibilityTop.__GY_WEBVIEW_VISIBLE__ = true; visibilityListeners.GYWebViewVisibility();
    const delivered = []; const resumedPort = { close() {}, postMessage: message => delivered.push(message) };
    visibilityListeners.message({ isTrusted: true, source: null, data: 'GYWebViewChannel', ports: [resumedPort] });
    assert.equal(delivered.length, 0, 'no pre-hide or hidden message is flushed after show');
    assert.equal(visibilityTop.GYWebViewBridge.postMessage('visible-new', '{}'), true); assert.equal(delivered.length, 1);
  }
  console.log(`PASS (${mediaIntegration ? 'media integration' : 'standalone host hook'}; ${harArgument >= 0 ? 'actual HAR' : 'source'}): origin policy, host hook and lifecycle, Bridge, permissions, storage and fullscreen${mediaIntegration ? ', media picker and capture' : ''}`);
})().catch(error => { console.error(error); process.exitCode = 1; });
