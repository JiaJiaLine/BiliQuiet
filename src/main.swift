import AppKit
import WebKit
import CoreGraphics

// No WKWebView is constructed by launch, reopen, unhide, or --open.
// Only a current-session user action can create a remote page.
enum PlayerMode: Int { case web, immersive, hover }
final class PlayerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
final class DragBar: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}
final class ScriptRelay: NSObject, WKScriptMessageHandler {
    weak var owner: AppDelegate?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) { owner?.scriptReady(message) }
}
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, NSMenuItemValidation {
    var window: PlayerWindow!
    var webView: WKWebView?
    let root = NSView(), playerContainer = NSView(), chrome = DragBar(), bottom = NSView()
    let address = NSTextField(), status = NSTextField(labelWithString: "粘贴链接后点击打开；启动不会自动播放。")
    let placeholder = NSStackView()
    let modeControl = NSSegmentedControl(labels: ["网页", "沉浸", "摸鱼"], trackingMode: .selectOne, target: nil, action: nil)
    var backButton: NSButton!, refreshButton: NSButton!
    var toolbarStack: NSStackView!, openButton: NSButton!, pauseButton: NSButton!
    var activeNavigation: WKNavigation?
    var navigationRevision = 0, navigationLoading = false
    var slowNavigationDelay: TimeInterval = 20
    let refreshHint = "刷新当前页面（⌘R）；无效时可按 ⇧⌘R 重建页面（清空本次浏览历史）"
    var historyObservation: NSKeyValueObservation?, urlObservation: NSKeyValueObservation?
    var timer: Timer?, relay: ScriptRelay?
    var webTop: NSLayoutConstraint?, webBottom: NSLayoutConstraint?
    var mode: PlayerMode = .web
    var pointerInside = false, hoverArmed = false, manuallyPaused = false
    var sessionActive = false, shuttingDown = false
    var mediaSuspended = true, desiredSuspended = true, suspensionBusy = false
    var suspensionRevision = 0, pageGeneration = 0
    var frames: [WKFrameInfo] = []
    var currentURL: URL?
    var videoSize = NSSize.zero
    let toolbarHeight: CGFloat = 48
    var fittedToolbarHeight: CGFloat = -1
    var fittedRatio: CGFloat = 0
    var compact = false
    var lastPresentation = ""
    var auditURL: URL?
    #if SILENT_TESTS
    var testPointer: Bool? = false
    var testFixture: URL?
    var testEvents: [String] = []
    var testLastFrame: NSRect?
    var testResizeStarts = 0, testResizeEnds = 0
    #endif

    func audit(_ event: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) pid=\(ProcessInfo.processInfo.processIdentifier) \(event)\n"
        #if SILENT_TESTS
        testEvents.append(event); print(line, terminator: ""); fflush(stdout)
        #else
        guard let url = auditURL else { return }
        if let handle = try? FileHandle(forWritingTo: url) { defer { try? handle.close() }; _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(line.utf8)) }
        #endif
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !SILENT_TESTS
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/BiliQuiet", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        auditURL = logs.appendingPathComponent("lifecycle.log")
        if let url = auditURL {
            if ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 1_000_000 { try? FileManager.default.removeItem(at: url) }
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        }
        #endif
        setupMenu(); setupWindow()
        if let i = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > i+1 {
            address.stringValue = CommandLine.arguments[i+1]
            status.stringValue = "链接已填入，点击“打开”后才会加载。"
        }
        audit("launch idle; no webview; arguments are not playback intent")
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in self?.pollPointer() }
        window.makeKeyAndOrderFront(nil)
        #if SILENT_TESTS
        runSilentTests(self)
        #endif
    }
    func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded; b.controlSize = .small
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }
    func setupWindow() {
        window = PlayerWindow(contentRect: NSRect(x: 0,y: 0,width: 960,height: 600), styleMask: [.borderless,.resizable,.miniaturizable], backing: .buffered, defer: false)
        window.title = "B站小窗"; window.level = .normal; window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true
        window.minSize = NSSize(width: 400,height: 250); window.delegate = self
        window.contentView = root; window.center()
        root.wantsLayer = true; root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        for v in [playerContainer,placeholder,chrome,bottom] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        playerContainer.wantsLayer = true
        placeholder.orientation = .vertical; placeholder.spacing = 14
        let heading = NSTextField(labelWithString: "B站小窗"); heading.font = .systemFont(ofSize: 28, weight: .semibold)
        let hint = NSTextField(labelWithString: "普通窗口 · 可以被其他窗口盖住\n打开视频后，选择沉浸或摸鱼模式。")
        hint.alignment = .center; hint.textColor = .secondaryLabelColor
        placeholder.addArrangedSubview(heading);placeholder.addArrangedSubview(hint)
        placeholder.addArrangedSubview(button("打开 B站首页", #selector(goHome)))
        chrome.wantsLayer = true; chrome.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        bottom.wantsLayer = true; bottom.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        address.placeholderString = "B站链接或 BV号";address.target = self;address.action = #selector(openAddress)
        address.font = .systemFont(ofSize: 12)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modeControl.target = self; modeControl.action = #selector(changeMode);modeControl.selectedSegment = 0;modeControl.controlSize = .small
        let close = button("×", #selector(closeWindow));close.toolTip = "关闭并退出（⌘W）"
        let mini = button("−", #selector(minimize));mini.toolTip = "最小化并停止播放"
        backButton = button("←", #selector(goBack));backButton.toolTip = "后退（⌘[）";backButton.isEnabled = false
        backButton.setAccessibilityLabel("后退")
        refreshButton = button("刷新", #selector(refreshPage));refreshButton.toolTip = refreshHint;refreshButton.isEnabled = false
        refreshButton.setAccessibilityLabel("刷新当前页面")
        pauseButton = button("播放/暂停", #selector(togglePlay));pauseButton.toolTip = "播放 / 暂停（⌘P）"
        openButton = button("打开",#selector(openAddress))
        let smaller = button("缩小",#selector(shrinkWindow));smaller.toolTip = "缩至 480 点宽，保留当前位置（⌘−）"
        let stack = NSStackView(views:[close,mini,backButton,refreshButton,address,openButton,pauseButton,smaller,modeControl])
        toolbarStack = stack;stack.detachesHiddenViews = true
        stack.spacing = 7;stack.translatesAutoresizingMaskIntoConstraints = false;chrome.addSubview(stack)
        status.font = .systemFont(ofSize: 11);status.textColor = .secondaryLabelColor;status.lineBreakMode = .byTruncatingTail
        status.translatesAutoresizingMaskIntoConstraints = false;bottom.addSubview(status)
        NSLayoutConstraint.activate([
            playerContainer.topAnchor.constraint(equalTo:root.topAnchor),playerContainer.leadingAnchor.constraint(equalTo:root.leadingAnchor),playerContainer.trailingAnchor.constraint(equalTo:root.trailingAnchor),playerContainer.bottomAnchor.constraint(equalTo:root.bottomAnchor),
            placeholder.centerXAnchor.constraint(equalTo:root.centerXAnchor),placeholder.centerYAnchor.constraint(equalTo:root.centerYAnchor),
            chrome.topAnchor.constraint(equalTo:root.topAnchor),chrome.leadingAnchor.constraint(equalTo:root.leadingAnchor),chrome.trailingAnchor.constraint(equalTo:root.trailingAnchor),chrome.heightAnchor.constraint(equalToConstant:toolbarHeight),
            stack.leadingAnchor.constraint(equalTo:chrome.leadingAnchor,constant:10),stack.trailingAnchor.constraint(equalTo:chrome.trailingAnchor,constant:-10),stack.centerYAnchor.constraint(equalTo:chrome.centerYAnchor),
            bottom.leadingAnchor.constraint(equalTo:root.leadingAnchor),bottom.trailingAnchor.constraint(equalTo:root.trailingAnchor),bottom.bottomAnchor.constraint(equalTo:root.bottomAnchor),bottom.heightAnchor.constraint(equalToConstant:25),
            status.leadingAnchor.constraint(equalTo:bottom.leadingAnchor,constant:12),status.trailingAnchor.constraint(equalTo:bottom.trailingAnchor,constant:-12),status.centerYAnchor.constraint(equalTo:bottom.centerYAnchor)
        ])
        applyPresentation()
    }
    func item(_ title: String, _ action: Selector, _ key: String, _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title:title,action:action,keyEquivalent:key);i.target = self;i.keyEquivalentModifierMask = flags;return i
    }
    func setupMenu() {
        let main=NSMenu(), appRoot=NSMenuItem(), editRoot=NSMenuItem(), modeRoot=NSMenuItem()
        let app=NSMenu(), edit=NSMenu(title:"编辑"), playback=NSMenu(title:"播放")
        appRoot.submenu=app;editRoot.submenu=edit;modeRoot.submenu=playback
        main.addItem(appRoot);main.addItem(editRoot);main.addItem(modeRoot)
        app.addItem(item("停止并隐藏",#selector(hidePlayer),"h"));app.addItem(item("关闭并退出",#selector(closeWindow),"w"));app.addItem(item("退出 B站小窗",#selector(quit),"q"))
        for (title,selector,key) in [("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {edit.addItem(NSMenuItem(title:title,action:Selector(selector),keyEquivalent:key))}
        playback.addItem(item("后退",#selector(goBack),"["))
        playback.addItem(item("输入链接",#selector(focusAddress),"l"))
        playback.addItem(item("缩小窗口",#selector(shrinkWindow),"-"))
        playback.addItem(item("网页模式",#selector(webMode),"1"))
        playback.addItem(item("沉浸模式",#selector(immersiveMode),"2"))
        playback.addItem(item("摸鱼模式",#selector(hoverMode),"3"))
        playback.addItem(item("播放 / 暂停",#selector(togglePlay),"p"))
        playback.addItem(item("停止并释放页面",#selector(stopPlayer),".",.command))
        playback.addItem(item("刷新当前页面",#selector(refreshPage),"r"))
        playback.addItem(item("重建当前页面",#selector(rebuildPage),"r",[.command,.shift]))
        NSApp.mainMenu=main
    }
    func validatedURL(_ input: String) -> URL? {
        let t=input.trimmingCharacters(in:.whitespacesAndNewlines)
        if t.range(of:#"^BV[A-Za-z0-9]{10}$"#,options:.regularExpression) != nil {return URL(string:"https://www.bilibili.com/video/\(t)/")}
        let candidate: String
        if let r=t.range(of:#"https?://[^\s<>\"，。]+"#,options:.regularExpression){candidate=String(t[r])}else{candidate=t.contains("://") ? t : "https://"+t}
        guard var c=URLComponents(string:candidate),let h=c.host?.lowercased(),["http","https"].contains(c.scheme?.lowercased() ?? ""),c.user==nil,c.password==nil,
            h=="bilibili.com" || h.hasSuffix(".bilibili.com") || h=="b23.tv" else{return nil}
        c.scheme="https"
        if h=="live.bilibili.com",c.path.range(of:#"^/[0-9]+/?$"#,options:.regularExpression) != nil {c.path="/blanc"+c.path}
        return c.url
    }
    @objc func openAddress() {
        guard let url=validatedURL(address.stringValue) else {status.stringValue="请输入 B站链接或 BV号。";return}
        loadAuthorized(url)
    }
    @objc func goHome() {setMode(.web);loadAuthorized(URL(string:"https://www.bilibili.com")!)}
    @objc func goBack() {
        guard let view=webView, sessionActive, !shuttingDown, view.canGoBack else{return}
        setMode(.web)
        view.goBack()
        audit("user-authorized back")
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(refreshPage) || menuItem.action == #selector(rebuildPage) {return sessionActive && !shuttingDown && webView != nil}
        if menuItem.action == #selector(goBack) {return sessionActive && !shuttingDown && webView?.canGoBack == true}
        return true
    }
    func syncNavigationUI() {
        refreshButton?.isEnabled = sessionActive && !shuttingDown && webView != nil
        backButton?.isEnabled = sessionActive && !shuttingDown && webView?.canGoBack == true
        if let url=webView?.url {currentURL=url;address.stringValue=url.absoluteString}
    }
    @objc func refreshPage() {
        guard let view=webView, sessionActive, !shuttingDown else{return}
        setNavigationFeedback("正在刷新…", retry:false)
        // Reload the displayed document, not unsubmitted address-bar text.
        // Retain both history and the current playback safety state.
        audit("user-authorized refresh paused=\(shouldSuspend)")
        if view.reloadFromOrigin() == nil {setNavigationFeedback("没有可刷新的页面，请点击打开。",retry:true)}
        reconcilePlayback()
    }
    @objc func rebuildPage() {
        guard let view=webView, sessionActive, !shuttingDown, let url=view.url ?? currentURL else{return}
        audit("user-authorized rebuild paused=\(shouldSuspend)")
        destroyPlayer("explicit page recovery")
        loadAuthorized(url,preservingPause:true)
    }
    func setNavigationFeedback(_ message: String, retry: Bool) {
        status.stringValue=message
        refreshButton?.title=retry ? "重试":"刷新"
        refreshButton?.toolTip=retry ? message + "；" + refreshHint : refreshHint
    }
    func beginNavigation(_ navigation: WKNavigation?) {
        activeNavigation=navigation;navigationLoading=true;navigationRevision+=1
        let revision=navigationRevision,generation=pageGeneration
        setNavigationFeedback("正在加载…",retry:false)
        audit("navigation started revision=\(revision)")
        DispatchQueue.main.asyncAfter(deadline:.now()+slowNavigationDelay) { [weak self] in
            guard let self=self,!self.shuttingDown,self.webView != nil,self.navigationLoading,
                  self.pageGeneration==generation,self.navigationRevision==revision else{return}
            self.setNavigationFeedback("页面加载时间较长，可点击刷新；仍无响应时可重建页面。",retry:true)
            self.audit("navigation slow revision=\(revision)")
        }
    }
    func navigationFailed(_ navigation: WKNavigation?, error: Error) {
        let e=error as NSError
        audit("navigation failed domain=\(e.domain) code=\(e.code)")
        // A replaced request may report cancellation after its successor starts.
        guard e.code != NSURLErrorCancelled, activeNavigation === navigation else{return}
        navigationLoading=false;activeNavigation=nil
        let message: String
        switch (e.domain,e.code) {
        case (NSURLErrorDomain,NSURLErrorNotConnectedToInternet): message="网络暂时不可用，连接恢复后点击刷新。"
        case (NSURLErrorDomain,NSURLErrorNetworkConnectionLost): message="网络连接中断，请点击刷新。"
        case (NSURLErrorDomain,NSURLErrorTimedOut): message="页面加载超时，请点击刷新。"
        default: message="页面加载失败（\(e.code)），请点击刷新。"
        }
        setNavigationFeedback(message,retry:true)
    }
    func loadAuthorized(_ url: URL, preservingPause: Bool = false) {
        guard !shuttingDown else{return}
        let pauseAfterLoad=preservingPause && manuallyPaused
        // Keep this session's WK history for explicit address/home navigation.
        // A released session still creates a fresh, empty history below.
        if let view=webView, sessionActive {
            currentURL=url;manuallyPaused=pauseAfterLoad;hoverArmed = mode == .hover
            reconcilePlayback()
            #if SILENT_TESTS
            view.loadFileURL(url,allowingReadAccessTo:url.deletingLastPathComponent())
            #else
            view.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData))
            #endif
            audit("user-authorized navigation host=\(url.host ?? "local")")
            return
        }
        destroyPlayer("new session")
        currentURL=url;sessionActive=true;manuallyPaused=pauseAfterLoad
        hoverArmed = mode == .hover
        compact = url.host=="live.bilibili.com" || url.path.contains("/video/") || url.host=="b23.tv" || url.path.contains("/bangumi/play/")
        #if SILENT_TESTS
        compact = true
        #endif
        let config=WKWebViewConfiguration()
        #if SILENT_TESTS
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(SilentNavigationHandler(),forURLScheme:"bq-test")
        #else
        config.websiteDataStore = .default()
        #endif
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.isElementFullscreenEnabled = false
        let scriptURL=Bundle.main.url(forResource:"player",withExtension:"js")!
        let js=(try? String(contentsOf:scriptURL,encoding:.utf8)) ?? ""
        config.userContentController.addUserScript(WKUserScript(source:js.replacingOccurrences(of:"__INITIAL_ALLOWED__",with:"false"),injectionTime:.atDocumentStart,forMainFrameOnly:false))
        let relay=ScriptRelay();relay.owner=self;self.relay=relay
        config.userContentController.add(relay,name:"bqReady")
        let view=WKWebView(frame:.zero,configuration:config)
        // WKWebView's default UA has no Safari Version token. Use the Safari
        // version installed with this system WebKit, rather than claiming Chrome.
        let safari = Bundle(url: URL(fileURLWithPath: "/Applications/Safari.app"))
        let version = safari?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "16.0"
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15"
        view.underPageBackgroundColor = .black
        webView=view;view.navigationDelegate=self;view.uiDelegate=self
        historyObservation=view.observe(\.canGoBack,options:[.initial,.new]) { [weak self] _,_ in self?.syncNavigationUI() }
        urlObservation=view.observe(\.url,options:[.new]) { [weak self] _,_ in self?.syncNavigationUI() }
        view.translatesAutoresizingMaskIntoConstraints=false;playerContainer.addSubview(view)
        webTop = view.topAnchor.constraint(equalTo:playerContainer.topAnchor)
        webBottom = view.bottomAnchor.constraint(equalTo:playerContainer.bottomAnchor)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:playerContainer.leadingAnchor),view.trailingAnchor.constraint(equalTo:playerContainer.trailingAnchor),webTop!,webBottom!])
        mediaSuspended=false;desiredSuspended=shouldSuspend;suspensionBusy=false
        placeholder.isHidden=true;status.stringValue="正在加载…"
        audit("user-authorized load host=\(url.host ?? "local") generation=\(pageGeneration)")
        #if SILENT_TESTS
        let rules="""
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]
        """
        let generation=pageGeneration
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"offline-tests",encodedContentRuleList:rules) { [weak self,weak view] rule,error in
            guard let self=self,let view=view,self.webView===view,self.pageGeneration==generation else{return}
            guard let rule=rule,error==nil else {self.audit("FAIL cannot install network block");exit(4)}
            view.configuration.userContentController.add(rule)
            view.loadFileURL(url,allowingReadAccessTo:url.deletingLastPathComponent())
        }
        #else
        view.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData))
        #endif
        reconcilePlayback();applyPresentation()
    }
    var shouldSuspend: Bool { !sessionActive || shuttingDown || manuallyPaused || NSApp.isHidden || window?.isMiniaturized == true || (mode == .hover && (!hoverArmed || !pointerInside)) }
    func scriptReady(_ message: WKScriptMessage) {
        guard let view=webView,message.webView===view,!shuttingDown else{return}
        if let size = message.body as? [String: Any], size["type"] as? String == "videoSize" {
            guard message.frameInfo.isMainFrame,
                  let w = size["width"] as? Double, let h = size["height"] as? Double,
                  w.isFinite, h.isFinite, w >= 16, h >= 16, w <= 16384, h <= 16384,
                  (0.2...5.0).contains(w / h) else { return }
            videoSize = NSSize(width: w, height: h)
            fitVideoWindow()
            return
        }
        frames.append(message.frameInfo)
        if frames.count>96 {frames.removeFirst(frames.count-96)}
        sendGate(view,frame:message.frameInfo,allow:!desiredSuspended,play:false)
        updatePagePresentation()
    }
    func sendGate(_ view: WKWebView, frame: WKFrameInfo? = nil, allow: Bool, play: Bool) {
        let js="window.__bq?.setAllowed(\(allow),\(play))"
        if let frame=frame {view.evaluateJavaScript(js,in:frame,in:.page,completionHandler:{_ in})}
        else {view.evaluateJavaScript(js,completionHandler:nil)}
    }
    func allFramesGate(_ view: WKWebView, allow: Bool, play: Bool) {
        sendGate(view,allow:allow,play:play)
        for frame in frames where !frame.isMainFrame {sendGate(view,frame:frame,allow:allow,play:play)}
    }
    // Only one native suspension call may be in flight. Its completion rechecks the
    // current desired state before resuming JS, so a stale hover entry cannot play.
    func reconcilePlayback() {
        desiredSuspended=shouldSuspend
        guard let view=webView,!shuttingDown else{return}
        if desiredSuspended {allFramesGate(view,allow:false,play:false)}
        guard !suspensionBusy else{return}
        if mediaSuspended==desiredSuspended {
            if !desiredSuspended {allFramesGate(view,allow:true,play:false)}
            return
        }
        suspensionBusy=true;suspensionRevision+=1
        let revision=suspensionRevision,generation=pageGeneration,target=desiredSuspended
        audit("suspend request=\(target) revision=\(revision)")
        view.setAllMediaPlaybackSuspended(target) { [weak self,weak view] in
            guard let self=self,let view=view,self.webView===view,self.pageGeneration==generation,!self.shuttingDown else{return}
            self.suspensionBusy=false;self.mediaSuspended=target
            self.audit("suspend completed=\(target) revision=\(revision)")
            self.desiredSuspended=self.shouldSuspend
            if !target && !self.desiredSuspended {self.allFramesGate(view,allow:true,play:true)}
            self.reconcilePlayback()
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self,weak view] in
            guard let self=self,let view=view,self.webView===view,self.pageGeneration==generation,self.suspensionBusy,self.suspensionRevision==revision else{return}
            // Fail closed: never leave a hidden page playing when acknowledgement stalls.
            self.audit("suspension timeout; releasing page")
            self.stopPlayer()
        }
    }
    func destroyPlayer(_ reason: String) {
        navigationRevision+=1;navigationLoading=false;activeNavigation=nil
        refreshButton?.isEnabled=false;refreshButton?.title="刷新";refreshButton?.toolTip=refreshHint
        pageGeneration+=1;frames.removeAll();suspensionBusy=false;desiredSuspended=true;mediaSuspended=true
        videoSize = .zero
        historyObservation=nil;urlObservation=nil;backButton?.isEnabled=false
        guard let old=webView else{return}
        webView=nil;webTop=nil;webBottom=nil;relay?.owner=nil;relay=nil
        old.configuration.userContentController.removeScriptMessageHandler(forName:"bqReady")
        old.navigationDelegate=nil;old.uiDelegate=nil
        old.setAllMediaPlaybackSuspended(true,completionHandler:nil)
        old.pauseAllMediaPlayback(completionHandler:nil)
        old.stopLoading();old.loadHTMLString("",baseURL:nil);old.removeFromSuperview()
        audit("destroy page reason=\(reason)")
    }
    @objc func stopPlayer() {
        sessionActive=false;hoverArmed=false;manuallyPaused=true
        destroyPlayer("stop/hide/minimize")
        mode = .web;modeControl.selectedSegment=0;placeholder.isHidden=false
        status.stringValue="已停止并释放页面；点击打开才会重新加载。"
        applyPresentation()
    }
    @objc func togglePlay() {
        guard webView != nil else {openAddress();return}
        manuallyPaused.toggle();reconcilePlayback()
        if !manuallyPaused,!shouldSuspend,let view=webView,!suspensionBusy {allFramesGate(view,allow:true,play:true)}
        status.stringValue=manuallyPaused ? "已暂停":"播放中"
    }
    func setMode(_ newMode: PlayerMode) {
        guard !shuttingDown else{return}
        let changed = mode != newMode
        mode=newMode;modeControl.selectedSegment=newMode.rawValue
        if changed && newMode != .web, let view=webView {
            let generation=pageGeneration
            view.closeAllMediaPresentations { [weak self,weak view] in
                guard let self=self,let view=view,self.webView===view,self.pageGeneration==generation,!self.shuttingDown else{return}
                self.updatePagePresentation();self.reconcilePlayback()
            }
        }
        hoverArmed = newMode == .hover && sessionActive
        if newMode == .hover {manuallyPaused=false}
        pointerInside=pointerIsOverUs()
        audit("mode=\(newMode.rawValue) armed=\(hoverArmed)")
        reconcilePlayback();applyPresentation()
    }
    @objc func changeMode() {setMode(PlayerMode(rawValue:modeControl.selectedSegment) ?? .web)}
    @objc func webMode() {setMode(.web)}
    @objc func immersiveMode() {setMode(.immersive)}
    @objc func hoverMode() {setMode(.hover)}
    // Polling works even while the completely transparent window ignores clicks.
    // Z-order is checked without screenshots, activation or ordering the window front.
    func hitTestScreenPoint(_ p: NSPoint) -> Bool {
        guard window.isVisible,!window.isMiniaturized,!NSApp.isHidden,window.isOnActiveSpace,window.frame.contains(p) else{return false}
        let hit=NSWindow.windowNumber(at:p,belowWindowWithWindowNumber:0)
        if hit==window.windowNumber {return true}
        guard let order=NSWindow.windowNumbers(options:.allApplications),
              let ownIndex=order.firstIndex(of:NSNumber(value:window.windowNumber)) else{return false}
        // When concealed our window is deliberately click-through. A real mouse
        // target below us permits reveal; one above us means another app covers us.
        if hit==0 {return true}
        guard let hitIndex=order.firstIndex(of:NSNumber(value:hit)) else{return false}
        return ownIndex<hitIndex
    }

    func pointerIsOverUs() -> Bool {
        #if SILENT_TESTS
        if let override=testPointer {return override}
        #endif
        return hitTestScreenPoint(NSEvent.mouseLocation)
    }
    func pollPointer() {
        guard !shuttingDown else{return}
        let inside=pointerIsOverUs()
        if inside != pointerInside {pointerInside=inside;audit("pointer=\(inside)");reconcilePlayback();applyPresentation()}
    }
    var concealed: Bool {mode == .hover && hoverArmed && !pointerInside}
    // Keep the hover toolbar outside the video. Reserve its space even while
    // concealed, so entering/leaving never moves the mouse sensing region.
    var videoToolbarHeight: CGFloat { mode == .hover && sessionActive ? toolbarHeight : 0 }
    // Match the video area, excluding the hover toolbar, to decoded dimensions.
    func fitVideoWindow() {
        guard window != nil else { return }
        guard mode != .web, sessionActive, videoSize.width > 0, videoSize.height > 0 else {
            fittedRatio = 0;fittedToolbarHeight = -1
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
            window.minSize = NSSize(width: 400, height: 250)
            return
        }
        let ratio = videoSize.width / videoSize.height
        let inset = videoToolbarHeight
        guard abs(ratio - fittedRatio) > 0.001 || inset != fittedToolbarHeight else { return }
        fittedRatio = ratio;fittedToolbarHeight = inset
        let screen = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxWidth = max(200, screen.width - 24), maxHeight = max(200, screen.height - 24)
        let width = min(window.frame.width, maxWidth, (maxHeight - inset) * ratio)
        let size = NSSize(width: width, height: width / ratio + inset)
        let minWidth = min(400, maxWidth, (maxHeight - inset) * ratio)
        window.minSize = NSSize(width: minWidth, height: minWidth / ratio + inset)
        // NSWindow's aspect constraint applies to the whole window. Hover has
        // a fixed-height toolbar, so windowWillResize constrains its video area.
        // A zero aspect ratio leaves AppKit resize increments at zero and traps
        // during native edge dragging. Reset via unit increments instead.
        window.contentResizeIncrements = NSSize(width: 1, height: 1)
        if inset == 0 { window.contentAspectRatio = videoSize }
        let old = window.frame
        let origin = NSPoint(x: min(max(old.minX, screen.minX), screen.maxX - size.width),
                             y: min(max(old.maxY - size.height, screen.minY), screen.maxY - size.height))
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        updateToolbarLayout()
        audit("video viewport ratio=\(ratio) toolbar=\(inset)")
    }
    #if SILENT_TESTS
    func windowWillStartLiveResize(_ notification: Notification) { testResizeStarts += 1 }
    func windowDidEndLiveResize(_ notification: Notification) { testResizeEnds += 1 }
    #endif
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard mode == .hover, sessionActive, videoSize.width > 0, videoSize.height > 0 else {return frameSize}
        let ratio = videoSize.width / videoSize.height
        let inset = videoToolbarHeight
        let old = sender.frame.size
        let horizontal = abs(frameSize.width - old.width) >= abs(frameSize.height - old.height) * ratio
        let requestedWidth = horizontal ? frameSize.width : (frameSize.height - inset) * ratio
        let available = sender.screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let limit = min(max(200, available.width - 24), max(200, available.height - 24 - inset) * ratio)
        let width = min(max(sender.minSize.width, requestedWidth), limit)
        return NSSize(width: width, height: width / ratio + inset)
    }
    func updateToolbarLayout() {
        guard toolbarStack != nil else{return}
        let narrow = window.frame.width < 680
        address.isHidden=narrow;openButton.isHidden=narrow
        pauseButton.title=narrow ? "⏯":"播放/暂停"
        let labels = narrow ? ["网","沉","摸"] : ["网页","沉浸","摸鱼"]
        for index in 0..<3 {modeControl.setLabel(labels[index],forSegment:index)}
        modeControl.toolTip="网页 ⌘1 · 沉浸 ⌘2 · 摸鱼 ⌘3"
    }
    @objc func shrinkWindow() {
        let old=window.frame
        let width=min(old.width,480)
        let ratio = videoSize.width > 0 && videoSize.height > 0 ? videoSize.width/videoSize.height : old.width/max(1,old.height)
        let height = mode != .web && sessionActive ? width/ratio+videoToolbarHeight : max(250,old.height*width/old.width)
        window.setFrame(NSRect(x:old.minX,y:old.maxY-height,width:width,height:height),display:true)
        updateToolbarLayout();applyPresentation()
        audit("user shrink width=\(window.frame.width)")
    }
    func windowDidResize(_ notification: Notification) {updateToolbarLayout()}
    func applyPresentation() {
        guard window != nil else{return}
        updateToolbarLayout()
        fitVideoWindow()
        let clean=mode != .web && sessionActive
        let hide=concealed
        chrome.isHidden=hide || (clean && !pointerInside)
        bottom.isHidden=clean || hide
        playerContainer.isHidden=hide
        placeholder.isHidden=sessionActive || hide
        window.ignoresMouseEvents=hide
        window.hasShadow = !clean && !hide
        root.layer?.backgroundColor = hide ? NSColor.clear.cgColor : (sessionActive ? NSColor.black.cgColor:NSColor.windowBackgroundColor.cgColor)
        // The hover toolbar occupies its own strip; immersive remains edge-to-edge.
        webTop?.constant = clean ? videoToolbarHeight : toolbarHeight
        webBottom?.constant = clean ? 0 : -25
        root.layoutSubtreeIfNeeded()
        updatePagePresentation()
        window.invalidateShadow()
    }
    func updatePagePresentation() {
        guard let view=webView else{return}
        let crop=mode != .web,show=mode == .web || pointerInside
        let js="window.__bq?.presentation(\(crop),\(show),\(mode == .hover))"
        view.evaluateJavaScript(js,completionHandler:nil)
        for frame in frames where !frame.isMainFrame {
            view.evaluateJavaScript("window.__bq?.inlineOnly(\(crop))",in:frame,in:.page,completionHandler:{_ in})
        }
    }
    @objc func focusAddress() {
        setMode(.web)
        if window.frame.width < 680 {
            let old=window.frame
            window.setFrame(NSRect(x:old.minX,y:old.minY,width:680,height:old.height),display:true)
            updateToolbarLayout()
        }
        window.makeKeyAndOrderFront(nil);window.makeFirstResponder(address);address.selectText(nil)
    }
    @objc func closeWindow() {window.close()}
    @objc func minimize() {stopPlayer();window.miniaturize(nil)}
    @objc func hidePlayer() {stopPlayer();NSApp.hide(nil)}
    @objc func quit() {shutdown();NSApp.terminate(nil)}
    func shutdown() {
        guard !shuttingDown else{return}
        shuttingDown=true;sessionActive=false;hoverArmed=false;timer?.invalidate();timer=nil
        destroyPlayer("shutdown");window?.ignoresMouseEvents=false;audit("terminate")
    }
    func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows flag: Bool) -> Bool {
        guard !shuttingDown else{return false}
        // Dock is also the recovery path from an invisible hover window; no autoplay.
        if mode == .hover {manuallyPaused=true;setMode(.web)}
        window.makeKeyAndOrderFront(nil);audit("reopen UI only");return true
    }
    func applicationWillHide(_ notification: Notification) {stopPlayer()}
    func windowDidMiniaturize(_ notification: Notification) {stopPlayer()}
    func windowDidResignKey(_ notification: Notification) {pollPointer()}
    func windowDidChangeOcclusionState(_ notification: Notification) {pollPointer()}
    func windowDidMove(_ notification: Notification) {pollPointer()}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {true}
    func applicationWillTerminate(_ notification: Notification) {shutdown()}
    func windowWillClose(_ notification: Notification) {shutdown();NSApp.terminate(nil)}
    func webView(_ webView: WKWebView,didStartProvisionalNavigation navigation: WKNavigation!) {
        guard self.webView===webView else{return};frames.removeAll();videoSize = .zero;beginNavigation(navigation);syncNavigationUI()
    }
    func webView(_ webView: WKWebView,didFinish navigation: WKNavigation!) {
        guard self.webView===webView,!shuttingDown,activeNavigation === navigation else{return}
        syncNavigationUI()
        navigationLoading=false;activeNavigation=nil
        setNavigationFeedback("⌘1 网页 · ⌘2 沉浸 · ⌘3 摸鱼 · ⌘R 刷新 · ⌘W 关闭退出",retry:false)
        reconcilePlayback();updatePagePresentation();audit("navigation finished")
    }
    func webView(_ webView: WKWebView,didFailProvisionalNavigation navigation: WKNavigation!,withError error: Error) {
        guard self.webView===webView else{return}
        navigationFailed(navigation,error:error)
    }
    func webView(_ webView: WKWebView,didFail navigation: WKNavigation!,withError error: Error) {
        guard self.webView===webView else{return}
        navigationFailed(navigation,error:error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {guard self.webView===webView else{return};audit("webcontent terminated");stopPlayer()}
    func webView(_ webView: WKWebView,decidePolicyFor action: WKNavigationAction,decisionHandler: @escaping (WKNavigationActionPolicy)->Void) {
        guard self.webView===webView,sessionActive,!shuttingDown,let url=action.request.url else{decisionHandler(.cancel);return}
        #if SILENT_TESTS
        decisionHandler(["file","data","about","bq-test"].contains(url.scheme ?? "") ? .allow:.cancel)
        #else
        decisionHandler(["https","http","about","blob"].contains(url.scheme ?? "") ? .allow:.cancel)
        #endif
    }
    func webView(_ webView: WKWebView,createWebViewWith configuration: WKWebViewConfiguration,for action: WKNavigationAction,windowFeatures: WKWindowFeatures)->WKWebView? {
        guard self.webView===webView,sessionActive,let url=action.request.url,validatedURL(url.absoluteString) != nil else{return nil}
        webView.load(action.request);return nil
    }
}
let app=NSApplication.shared
let delegate=AppDelegate()
app.delegate=delegate
app.setActivationPolicy(.regular)
app.run()
