import AppKit
import WebKit

private let homeURL = URL(string: "https://web.whatsapp.com")!
private let ephemeralSession = CommandLine.arguments.contains("--ephemeral")
private let noScripts = CommandLine.arguments.contains("--no-scripts")
private let noRetention = CommandLine.arguments.contains("--no-retention")
private let debugMode = CommandLine.arguments.contains("--debug")

private let debugScript = """
(function () {
  function dump(label) {
    try {
      var pane = document.querySelector('#pane-side');
      var main = document.querySelector('#main');
      var callBtns = [];
      var headerEls = document.querySelectorAll('#main [aria-label]');
      for (var hx = 0; hx < headerEls.length; hx++) {
        var lbl2 = headerEls[hx].getAttribute('aria-label') || '';
        if (/call/i.test(lbl2)) {
          callBtns.push(lbl2 + ':' + (getComputedStyle(headerEls[hx]).display !== 'none' ? 'shown' : 'hidden'));
        }
      }
      var menuHits = { 'Send call link': 'not-found', 'New group call': 'not-found' };
      for (var mk in menuHits) {
        var menuEls = document.querySelectorAll('[role="menuitem"], [role="menu"] li');
        for (var mi = 0; mi < menuEls.length; mi++) {
          var t = (menuEls[mi].textContent || '').replace(/\\s+/g, ' ').trim();
          if (t.indexOf(mk) !== -1) {
            menuHits[mk] = getComputedStyle(menuEls[mi]).display !== 'none' ? 'shown' : 'hidden';
            break;
          }
        }
      }
      var out = {
        label: label,
        readyState: document.readyState,
        href: location.href,
        bodyLen: document.body ? document.body.innerHTML.length : -1,
        app: !!document.querySelector('#app'),
        chatList: !!pane,
        chatListVisible: pane ? getComputedStyle(pane).display !== 'none' : false,
        mainVisible: main ? getComputedStyle(main).display !== 'none' : false,
        callBtns: callBtns,
        menuHits: menuHits
      };
      if (window.webkit && window.webkit.messageHandlers) {
        window.webkit.messageHandlers.debugLog.postMessage(JSON.stringify(out));
      }
    } catch (e) {}
  }
  window.addEventListener('error', function (ev) {
    try {
      window.webkit.messageHandlers.debugLog.postMessage('JSERROR: ' + (ev.message || '') + ' @ ' + (ev.filename || '') + ':' + ev.lineno);
    } catch (e) {}
  });
  window.addEventListener('unhandledrejection', function (ev) {
    try {
      var r = ev.reason;
      window.webkit.messageHandlers.debugLog.postMessage('REJECTION: ' + (r && r.message ? r.message : String(r)));
    } catch (e) {}
  });
  dump('start');
  window.addEventListener('load', function () { setTimeout(function () { dump('load+3s'); }, 3000); });
  setInterval(function () { dump('tick'); }, 60000);
})();
"""
private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.5 Safari/605.1.15"
private let callStateScript = """
(function () {
  function check() {
    var accept = document.querySelector('[aria-label^="Accept"]');
    var decline = document.querySelector('[aria-label^="Decline"]');
    var incoming = !!(accept && decline);
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.callState) {
      window.webkit.messageHandlers.callState.postMessage({ incoming: incoming });
    }
  }
  check();
  setInterval(check, 5000);
})();
"""

private let cleanupScript = """
(function () {
  var css = [
    '[data-testid="meta-ai-button"]',
    '[data-testid="desktopDownloadBanner"]',
    '[data-testid="call-audio"]',
    '[data-testid="call-video"]',
    '[data-testid="video-call"]',
    '#main [aria-label*="call" i]',
    '[aria-label="Meta AI"]'
  ].join(',') + '{display:none !important;visibility:hidden !important;pointer-events:none !important;}';
  var style = document.createElement('style');
  style.textContent = css;
  (document.head || document.documentElement).appendChild(style);

  var RES = [/get whatsapp for (mac|windows)/i];
  var TAGS = 'div,h1,h2,h3,h4,a,button,span,header,section,p';

  function matches(s) {
    for (var j = 0; j < RES.length; j++) if (RES[j].test(s)) return true;
    return false;
  }

  function hideTextPromo() {
    var els = document.querySelectorAll(TAGS);
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (el.style && el.style.display === 'none') continue;
      if (el.children.length > 12) continue;
      var t = el.textContent || '';
      if (!matches(t)) continue;
      var parent = el.parentElement;
      while (parent && parent !== document.body && matches(parent.textContent || '') && (parent.textContent || '').length < 200) {
        el = parent;
        parent = el.parentElement;
      }
      el.style.display = 'none';
    }
  }
  hideTextPromo();
  setTimeout(hideTextPromo, 5000);

  var MENU_ITEMS = ['Send call link', 'New group call'];

  function hideCallMenuItems() {
    var hits = 0;
    var menus = document.querySelectorAll('[role="menu"]');
    for (var m = 0; m < menus.length; m++) {
      var items = menus[m].querySelectorAll('[role="menuitem"], li');
      for (var i = 0; i < items.length; i++) {
        var li = items[i];
        if (li.style && li.style.display === 'none') continue;
        var t = (li.textContent || '').replace(/\\s+/g, ' ').trim();
        var a = (li.getAttribute && li.getAttribute('aria-label') || '').trim();
        for (var j = 0; j < MENU_ITEMS.length; j++) {
          if (t === MENU_ITEMS[j] || t.indexOf(MENU_ITEMS[j]) !== -1 || a === MENU_ITEMS[j]) {
            li.style.display = 'none';
            hits++;
            break;
          }
        }
      }
    }
  }

  function watchCallMenu() {
    hideCallMenuItems();
    var target = document.body;
    if (!target) return;
    var mo = new MutationObserver(function () { hideCallMenuItems(); });
    mo.observe(target, { childList: true, subtree: true, attributes: true, attributeFilter: ['role'] });
  }
  if (document.body) watchCallMenu();
  else document.addEventListener('DOMContentLoaded', watchCallMenu);

  function norm(s) { return (s || '').replace(/\\s+/g, ' ').trim(); }
  function isReadMoreEl(el) {
    var n = norm(el && el.textContent);
    if (!n || n.length > 6) return false;
    return /^read\\s?more$/i.test(n) || /^see\\s?more$/i.test(n);
  }
  function msgContainer(node) {
    var el = node;
    for (var g = 0; el && g < 20; g++, el = el.parentElement) {
      if (el.getAttribute && el.getAttribute('data-testid') === 'msg-container') return el;
      var c = (el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className) || '';
      if (/message-in|message-out/.test(String(c))) return el;
    }
    return node.closest ? node.closest('[data-testid="msg-container"]') : null;
  }
  function expandReadMore(container) {
    if (!container) return;
    var els = container.querySelectorAll('div,span,p,section');
    for (var i = 0; i < els.length; i++) {
      var st; try { st = getComputedStyle(els[i]); } catch (e) { continue; }
      if (st.display === '-webkit-box') { els[i].style.display = 'block'; }
      if (st.webkitLineClamp && st.webkitLineClamp !== 'none') { els[i].style.webkitLineClamp = 'unset'; }
      if (st.overflow === 'hidden' || st.overflow === 'clip') { els[i].style.overflow = 'visible'; }
      if (st.maxHeight && st.maxHeight !== 'none') { els[i].style.maxHeight = 'none'; }
    }
    var labels = container.querySelectorAll('div,span');
    for (var j = 0; j < labels.length; j++) {
      var t = norm(labels[j].textContent);
      if (t.length <= 5 && (/^read\\s?more$/i.test(t) || /^see\\s?more$/i.test(t))) {
        labels[j].style.display = 'none';
      }
    }
  }
  document.addEventListener('click', function (e) {
    var t = e.target;
    if (!t || !t.closest) return;
    for (var k = 0, p = t; k < 5 && p; k++, p = p.parentElement) {
      if (isReadMoreEl(p)) { expandReadMore(msgContainer(p)); break; }
    }
  }, true);
})();
"""

private let retentionScript = """
(function () {
  var DAY = 24 * 60 * 60 * 1000;
  var CUTOFF = 15 * DAY;
  var DBS = ['wa-db', 'user-data'];
  var BATCH = 200;
  var BATCHES = 5;
  var GAP = 1500;
  var running = false;

  function valueTime(v) {
    if (!v) return null;
    var t = v.t;
    if (typeof t === 'number') return t;
    if (t && typeof t === 'object' && typeof t.low === 'number') return t.low;
    var mt = v.messageTimestamp;
    if (typeof mt === 'number') return mt;
    if (mt && typeof mt === 'object' && typeof mt.low === 'number') return mt.low;
    return null;
  }

  function isTyping() {
    var el = document.activeElement;
    if (!el) return false;
    var tag = (el.tagName || '').toLowerCase();
    return tag === 'textarea' || el.isContentEditable;
  }

  function prune() {
    if (running || document.hidden || isTyping()) return;
    running = true;
    var cut = Date.now() - CUTOFF;
    var index = 0;
    var done = 0;
    var pruned = 0;
    var db = null;

    function nextDB() {
      if (index >= DBS.length) { running = false; return; }
      var name = DBS[index++];
      var open = indexedDB.open(name);
      open.onupgradeneeded = function () { open.transaction.abort(); };
      open.onsuccess = function () {
        db = open.result;
        db.onversionchange = function () { db.close(); };
        if (!db.objectStoreNames.contains('message')) { db.close(); nextDB(); return; }
        pruneOne();
      };
      open.onerror = function () { running = false; };
    }

    function pruneOne() {
      if (!db) { nextDB(); return; }
      if (done >= BATCHES) { db.close(); db = null; nextDB(); return; }
      var tx;
      try { tx = db.transaction('message', 'readwrite'); } catch (e) { db.close(); nextDB(); return; }
      var store = tx.objectStore('message');
      var cursor = store.openCursor();
      var count = 0;
      var batchPruned = 0;
      cursor.onsuccess = function () {
        var c = cursor.result;
        if (!c || count >= BATCH) return;
        count++;
        var ts = valueTime(c.value);
        if (ts !== null) {
          var ms = ts > 1e12 ? ts : ts * 1000;
          if (ms < cut) { c.delete(); batchPruned++; }
        }
        c.continue();
      };
      cursor.onerror = function () {};
      tx.oncomplete = function () {
        done++;
        pruned += batchPruned;
        if (pruned > 0 && window.console) {
          console.log('WhatsAppSandbox retention: pruned ' + pruned + ' old messages');
        }
        setTimeout(pruneOne, GAP);
      };
    }

    setTimeout(nextDB, 0);
  }

  setTimeout(prune, 300000);
  setInterval(prune, 30 * 60 * 1000);
})();
"""

private let heartbeatScript = """
(function () {
  function beat() {
    try { window.webkit.messageHandlers.heartbeat.postMessage('alive'); } catch (e) {}
  }
  beat();
  setInterval(beat, 15000);
})();
"""

final class CallBannerContainer: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var callBanner: NSView?
    private var callBannerLabel: NSTextField?
    private var lastHeartbeat = Date.distantPast
    private var hangRetries = 0
    private var pageDidLoad = false
    private var windowBadSince: Date?
    private var lastWindowLog: String = ""
    private let logLock = NSLock()

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeWebView()
        makeWindow()
        webView.load(URLRequest(url: homeURL))

        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.checkHeartbeat()
            self?.checkWindow()
        }
        startBackgroundWatchdog()
    }

    private func makeWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = ephemeralSession ? .nonPersistent() : .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let contentController = WKUserContentController()
        contentController.addUserScript(WKUserScript(source: heartbeatScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        contentController.add(self, name: "heartbeat")
        if !noScripts {
            contentController.addUserScript(WKUserScript(source: cleanupScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            contentController.addUserScript(WKUserScript(source: callStateScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            if !noRetention {
                contentController.addUserScript(WKUserScript(source: retentionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            }
        }
        if debugMode {
            contentController.addUserScript(WKUserScript(source: debugScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            contentController.add(self, name: "debugLog")
        }
        contentController.add(self, name: "callState")
        configuration.userContentController = contentController

        let contentRect = NSRect(x: 0, y: 0, width: 1280, height: 860)
        webView = WKWebView(frame: contentRect, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.customUserAgent = userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = true
    }

    private func makeWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "WhatsApp Sandbox"
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    @objc(webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    @objc(webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
    func webView(_ webView: WKWebView, requestNotificationPermissionFor origin: WKSecurityOrigin, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        switch scheme {
        case "https", "http":
            if navigationAction.navigationType == .linkActivated,
               let host = url.host?.lowercased(),
               !isWhatsAppHost(host) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        case "about", "blob", "data":
            decisionHandler(.allow)
        default:
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    private func isWhatsAppHost(_ host: String) -> Bool {
        host == "whatsapp.com" || host.hasSuffix(".whatsapp.com")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageDidLoad = true
        lastHeartbeat = Date()
        hangRetries = 0
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        logDebug("web content process terminated")
        hangRetries = 0
        handleDeadPage()
    }

    private func checkHeartbeat() {
        guard pageDidLoad, Date().timeIntervalSince(lastHeartbeat) > 25 else { return }
        logDebug("page unresponsive, recovering")
        handleDeadPage()
    }

    private func handleDeadPage() {
        hangRetries += 1
        if hangRetries >= 3 {
            logDebug("recovery failed after \(hangRetries - 1) attempts, relaunching app")
            relaunchApp()
            return
        }
        logDebug("recovering (attempt \(hangRetries))")
        killWebContentProcesses()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.webView.reload()
        }
    }

    private func killWebContentProcesses() {
        let selector = NSSelectorFromString("_killWebContentProcess")
        if webView.responds(to: selector) {
            webView.perform(selector)
        }
    }

    private func checkWindow() {
        guard let win = window else { return }
        let healthy = Date().timeIntervalSince(lastHeartbeat) < 40
        let state = "winVisible=\(win.isVisible) mini=\(win.isMiniaturized) onScreen=\(win.screen != nil) frame=\(String(describing: win.frame))"
        if state != lastWindowLog {
            logDebug("window: \(state)")
            lastWindowLog = state
        }
        guard healthy else { return }
        let visible = win.isVisible && win.screen != nil
        if visible {
            windowBadSince = nil
            return
        }
        if windowBadSince == nil {
            windowBadSince = Date()
            logDebug("window missing while page healthy")
            return
        }
        if Date().timeIntervalSince(windowBadSince!) > 20 {
            logDebug("restoring window")
            win.orderFront(nil)
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            var frame = win.frame
            frame.size.width += 1
            win.setFrame(frame, display: true)
        }
        if Date().timeIntervalSince(windowBadSince!) > 60 {
            logDebug("window unrepairable, recreating")
            windowBadSince = Date()
            webView.stopLoading()
            webView.removeFromSuperview()
            makeWebView()
            win.contentView = webView
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            webView.load(URLRequest(url: homeURL))
        }
    }

    private func relaunchApp() {
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/WhatsAppSandbox")
        if FileManager.default.fileExists(atPath: executable.path) {
            let process = Process()
            process.executableURL = executable
            process.arguments = ProcessInfo.processInfo.arguments.dropFirst().map { String($0) }
            try? process.run()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.terminate(nil)
        }
    }

    private func startBackgroundWatchdog() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.backgroundWatchdogLoop()
        }
    }

    private func backgroundWatchdogLoop() {
        let age = Date().timeIntervalSince(lastHeartbeat)
        if age > 60 {
            logDebug("bg watchdog: heartbeat stale \(Int(age))s, relaunching")
            let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/WhatsAppSandbox")
            if FileManager.default.fileExists(atPath: executable.path) {
                let process = Process()
                process.executableURL = executable
                process.arguments = ProcessInfo.processInfo.arguments.dropFirst().map { String($0) }
                try? process.run()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                exit(0)
            }
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.backgroundWatchdogLoop()
        }
    }

    private func logDebug(_ text: String) {
        guard debugMode else { return }
        logLock.lock()
        defer { logLock.unlock() }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let url = dir.appendingPathComponent("debug.log")
        let line = "[\(Date())] \(text)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @objc func reloadPage() {
        webView.reload()
    }

    @objc func reloadWithoutCache() {
        let store = WKWebsiteDataStore.default()
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeServiceWorkerRegistrations,
        ]
        store.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            self?.webView.reload()
        }
    }

    @objc func zoomIn() {
        webView.magnification = min(webView.magnification + 0.1, 3.0)
    }

    @objc func zoomOut() {
        webView.magnification = max(webView.magnification - 0.1, 0.3)
    }

    @objc func zoomActualSize() {
        webView.magnification = 1.0
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "heartbeat" {
            lastHeartbeat = Date()
            hangRetries = 0
            return
        }
        if message.name == "debugLog", let text = message.body as? String {
            logDebug(text)
            return
        }
        guard message.name == "callState",
              let body = message.body as? [String: Any],
              let incoming = body["incoming"] as? Bool else { return }
        if incoming {
            showCallBanner()
        } else {
            hideCallBanner()
        }
    }

    private func showCallBanner() {
        if callBanner == nil, let content = window.contentView {
            let container = CallBannerContainer(frame: NSRect(x: 0, y: content.bounds.height - 52, width: content.bounds.width, height: 52))
            container.autoresizingMask = [.width, .minYMargin]
            let label = NSTextField(labelWithString: "Incoming call — answer on another device")
            label.textColor = .white
            label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            label.sizeToFit()
            let pill = NSView(frame: NSRect(x: 0, y: 0, width: label.frame.width + 36, height: 34))
            pill.wantsLayer = true
            pill.layer?.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.549, blue: 0.494, alpha: 0.95).cgColor
            pill.layer?.cornerRadius = 17
            label.setFrameOrigin(NSPoint(x: 18, y: (34 - label.frame.height) / 2))
            pill.addSubview(label)
            container.addSubview(pill)
            pill.setFrameOrigin(NSPoint(x: (container.bounds.width - pill.frame.width) / 2, y: 9))
            content.addSubview(container)
            callBanner = container
            callBannerLabel = label
        }
        guard let banner = callBanner else { return }
        banner.alphaValue = 0
        banner.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            banner.animator().alphaValue = 1
        }
    }

    private func hideCallBanner() {
        guard let banner = callBanner, !banner.isHidden else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            banner.animator().alphaValue = 0
        } completionHandler: {
            banner.isHidden = true
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

let mainMenu = NSMenu()

let appMenuItem = NSMenuItem()
mainMenu.addItem(appMenuItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "About WhatsApp Sandbox", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
appMenu.addItem(.separator())
appMenu.addItem(withTitle: "Hide WhatsApp Sandbox", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
appMenu.addItem(withTitle: "Quit WhatsApp Sandbox", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appMenuItem.submenu = appMenu

let editMenuItem = NSMenuItem()
mainMenu.addItem(editMenuItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editMenuItem.submenu = editMenu

let viewMenuItem = NSMenuItem()
mainMenu.addItem(viewMenuItem)
let viewMenu = NSMenu(title: "View")
let reloadItem = viewMenu.addItem(withTitle: "Reload", action: #selector(AppDelegate.reloadPage), keyEquivalent: "r")
reloadItem.target = delegate
let reloadNoCacheItem = viewMenu.addItem(withTitle: "Reload Without Cache", action: #selector(AppDelegate.reloadWithoutCache), keyEquivalent: "R")
reloadNoCacheItem.target = delegate
viewMenu.addItem(.separator())
let zoomInItem = viewMenu.addItem(withTitle: "Zoom In", action: #selector(AppDelegate.zoomIn), keyEquivalent: "+")
zoomInItem.target = delegate
let zoomOutItem = viewMenu.addItem(withTitle: "Zoom Out", action: #selector(AppDelegate.zoomOut), keyEquivalent: "-")
zoomOutItem.target = delegate
let actualSizeItem = viewMenu.addItem(withTitle: "Actual Size", action: #selector(AppDelegate.zoomActualSize), keyEquivalent: "0")
actualSizeItem.target = delegate
viewMenuItem.submenu = viewMenu

let windowMenuItem = NSMenuItem()
mainMenu.addItem(windowMenuItem)
let windowMenu = NSMenu(title: "Window")
windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
windowMenuItem.submenu = windowMenu

app.mainMenu = mainMenu
app.run()
