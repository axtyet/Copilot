//
//  lara.swift
//  lara
//
//  Created by ruter on 23.03.26.
//

import SwiftUI
import UniformTypeIdentifiers
import Darwin

enum taboptions {
    case applying, tweaks, files, logs
}

var weonadebugbuild_pjbweouttahereexclamationmark: Bool = false
var gAutorunMode: Bool = false

@main
struct lara: App {
    @StateObject private var mgr = laramgr.shared
    @StateObject private var iconthememgr = IconThemeManager.shared
    @Environment(\.scenePhase) var scenephase
    @AppStorage("selectedMethod") private var selectedMethod: method = .hybrid
    @AppStorage("keepAlive") private var keepalive: Bool = false
    @AppStorage("showFMInTabs") private var showfmintabs: Bool = true
    @AppStorage("logsdisplaymode") private var logsdisplaymode: logsdisplaymode = .toolbar
    @State private var selectedtab: taboptions = .applying
    
    init() {
        #if DEBUG
        weonadebugbuild_pjbweouttahereexclamationmark = true
        #endif
        
        // fix file picker
        let fixMethod = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.fix_init(forOpeningContentTypes:asCopy:)))!
        let origMethod = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.init(forOpeningContentTypes:asCopy:)))!
        method_exchangeImplementations(origMethod, fixMethod)
        
        if keepalive {
            toggleka()
        }
        
        if !CommandLine.arguments.contains("-lifetest") && !CommandLine.arguments.contains("-sysinit") && !CommandLine.arguments.contains("-sigtermtest") {
            globallogger.capture()
        }
    }
    
    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedtab) {
                ContentView()
                    .tabItem {
                        Image(systemName: "wrench.and.screwdriver.fill")
                    }
                    .tag(taboptions.applying)
                
                // this has gotta fucking go
                TweaksView(mgr: mgr)
                    .tabItem {
                        Image(systemName: "ant.fill")
                    }
                    .tag(taboptions.tweaks)
                
                
                // i'm gonna strangle you root (the weight of your actions will crush you)
                if showfmintabs {
                    SantanderView(startPath: "/")
                        .tabItem {
                            Image(systemName: "folder.fill")
                        }
                        .tag(taboptions.files)
                }
                
                // this too
                if logsdisplaymode == .tabs {
                    LogsView(logger: globallogger)
                        .tabItem {
                            Image(systemName: "terminal")
                        }
                        .tag(taboptions.logs)
                }
            }
            .environmentObject(mgr)
            .overlay {
                if mgr.showrespring {
                    respringview()
                        .brightness(-1.0)
                        .ignoresSafeArea()
                }
            }
            .sheet(isPresented: Binding(
                get: { logsdisplaymode == .toolbar && mgr.showLogs },
                set: { mgr.showLogs = $0 }
            )) {
                LogsView(logger: globallogger)
            }
            .sheet(isPresented: $iconthememgr.showFixupSheet) {
                IconThemeFixupView()
            }
            .onOpenURL { url in
                _ = CyanideHomeURLHandler.handle(url)
            }
            .onAppear {
                let isAutorun = CommandLine.arguments.contains("-autorun") || CommandLine.arguments.contains("-primtest") || CommandLine.arguments.contains("-rcprobe") || CommandLine.arguments.contains("-rctest") || CommandLine.arguments.contains("-rcdump2") || CommandLine.arguments.contains("-rcdump3") || CommandLine.arguments.contains("-lifetest") || CommandLine.arguments.contains("-sysinit") || CommandLine.arguments.contains("-sigtermtest") || CommandLine.arguments.contains("-doubleinit")
                gAutorunMode = isAutorun
                if isAutorun {
                    let docsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.path
                    let autorunLogPath = docsPath + "/lara_autorun.log"
                    if let fp = freopen(autorunLogPath, "w", stdout) {
                        setvbuf(fp, nil, _IONBF, 0)
                        setbuf(fp, nil)
                    }
                    if let efp = freopen(autorunLogPath, "a", stderr) {
                        setvbuf(efp, nil, _IONBF, 0)
                        setbuf(efp, nil)
                    }
                    fflush(stdout)
                    fflush(stderr)
                }
                mgr.sceneIsActive = true
                if CommandLine.arguments.contains("-slideclear") {
                    let docsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.path
                    try? FileManager.default.removeItem(atPath: docsPath + "/krw_slide_cache.txt")
                    print("[slide] cache cleared")
                    fflush(stdout)
                }
                _ = RemoteProfileUpdater.shared.ensureProfileForStartup()
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                init_offsets()
                if isAutorun && CommandLine.arguments.contains("-profileindex") {
                    _ = RemoteProfileUpdater.shared.runIndexDiagnostic()
                    if CommandLine.arguments.contains("-profileindexonly") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                        return
                    }
                }
                if isAutorun && CommandLine.arguments.contains("-profilerefresh") {
                    let sem = DispatchSemaphore(value: 0)
                    var refreshOK = false
                    RemoteProfileUpdater.shared.refreshProfile { ok, status in
                        print("[profilerefresh] result=\(ok ? 1 : 0) status=\(status)")
                        fflush(stdout)
                        refreshOK = ok
                        sem.signal()
                    }
                    _ = sem.wait(timeout: .now() + 25)
                    if CommandLine.arguments.contains("-profilerefreshonly") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(refreshOK ? 0 : 1) }
                        return
                    }
                }
                iconthememgr.startPendingFixupIfPossible()
                // beautiful name root
                // thanks
                mgr.hasOffsets = emergencyfixfunctiontobereplacedlateronquestionmark()
                if isAutorun {
                        if CommandLine.arguments.contains("-profiletest") {
                            let ok = RemoteProfileUpdater.shared.runSelfTest()
                            print("[profiletest] exit=\(ok ? 0 : 1)")
                            fflush(stdout)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(ok ? 0 : 1) }
                            return
                        }
                        if CommandLine.arguments.contains("-profilenet") {
                            let offline = CommandLine.arguments.contains("-profilenetoffline")
                            let bad = CommandLine.arguments.contains("-profilenetbad")
                            let raw = CommandLine.arguments.contains("-profilenetraw")
                            _ = RemoteProfileUpdater.shared.runProbe(offline: offline, bad: bad, raw: raw)
                            if CommandLine.arguments.contains("-profilenetonly") {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                                return
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            mgr.run { success in
                                print(String(format: "[autorun] success=%d dsready=%d kbase=0x%llx kslide=0x%llx proc=0x%llx task=0x%llx",
                                             success ? 1 : 0, ds_is_ready() ? 1 : 0,
                                             ds_get_kernel_base(), ds_get_kernel_slide(),
                                             ds_get_our_proc(), ds_get_our_task()))
                                if CommandLine.arguments.contains("-holdrc") {
                                    if !success {
                                        print("[holdrc] exploit failed")
                                        fflush(stdout)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(1) }
                                        return
                                    }
                                    mgr.rcinit(process: "SpringBoard", migbypass: false) { rcok in
                                        print("[holdrc] rcinit=\(rcok ? 1 : 0)")
                                        fflush(stdout)
                                        if rcok {
                                            let pid = mgr.rccall(name: "getpid")
                                            print("[holdrc] remote getpid=\(pid); holding for background/SIGKILL test")
                                            fflush(stdout)
                                        }
                                    }
                                    return
                                }
                                if CommandLine.arguments.contains("-holdtest") {
                                    if !success {
                                        print("[holdtest] exploit failed")
                                        fflush(stdout)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(1) }
                                        return
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                        mgr.suspendForBackground {
                                            print("[holdtest] suspended; carrier/RemoteCall closed; ready for SIGKILL test")
                                            fflush(stdout)
                                        }
                                    }
                                    return
                                }
                                if (CommandLine.arguments.contains("-rcprobe") || CommandLine.arguments.contains("-rctest") || CommandLine.arguments.contains("-rcdump2") || CommandLine.arguments.contains("-rcdump3")) && !success {
                                    print("[rcprobe] ds_run failed")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(1) }
                                    return
                                }
                                if CommandLine.arguments.contains("-lifetest") {
                                    print("[lifetest] ds_run success=\(success ? 1 : 0) dsready=\(mgr.dsready)")
                                    fflush(stdout)
                                    if success {
                                        mgr.rcinit(process: "SpringBoard", migbypass: false) { rcok in
                                            print("[lifetest] rcinit=\(rcok ? 1 : 0)")
                                            if rcok {
                                                let pid = mgr.rccall(name: "getpid")
                                                print("[lifetest] remote getpid=\(pid)")
                                            }
                                            fflush(stdout)
                                            if CommandLine.arguments.contains("-lifetestpowercuff") {
                                                DispatchQueue.global(qos: .userInitiated).async {
                                                    let ok = "heavy".withCString { cy_powercuff_apply($0) }
                                                    print("[lifetest] powercuff heavy=\(ok ? 1 : 0)")
                                                    fflush(stdout)
                                                    sleep(1)
                                                    let off = "off".withCString { cy_powercuff_apply($0) }
                                                    print("[lifetest] powercuff off=\(off ? 1 : 0)")
                                                    fflush(stdout)
                                                    DispatchQueue.main.async {
                                                        mgr.teardownForLifecycle(reason: "lifetest-powercuff-done", reinitAfter: false, waitSeconds: 10)
                                                        exit(0)
                                                    }
                                                }
                                                return
                                            }
                                            if CommandLine.arguments.contains("-lifetestbgstat"), let proc = mgr.sbProc {
                                                DispatchQueue.global(qos: .userInitiated).async {
                                                    let p = Unmanaged.passUnretained(proc).toOpaque()
                                                    let a = cy_statbar_apply(p, true, true, true, true, false)
                                                    print("[lifetest] statbar apply=\(a ? 1 : 0)")
                                                    fflush(stdout)
                                                    sleep(1)
                                                    DispatchQueue.main.async {
                                                        mgr.suspendForBackground {
                                                            print("[lifetest] bg suspend done rcready=\(mgr.rcready) sbProc=\(mgr.sbProc != nil)")
                                                            fflush(stdout)
                                                            mgr.handleSceneBecameActive()
                                                            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) {
                                                                print("[lifetest] bg resume rcready=\(mgr.rcready) sbProc=\(mgr.sbProc != nil)")
                                                                fflush(stdout)
                                                                mgr.teardownForLifecycle(reason: "lifetest-bgstat-done", reinitAfter: false, waitSeconds: 10)
                                                                exit(0)
                                                            }
                                                        }
                                                    }
                                                }
                                                return
                                            }
                                            if CommandLine.arguments.contains("-lifetestgravity"), let proc = mgr.sbProc {
                                                DispatchQueue.global(qos: .userInitiated).async {
                                                    ch_remote_set_session(proc)
                                                    let ok = ch_gravity_apply_ex(false, true, 1.0, 0.25, 0.1, 0.0, 0.0, 0.5)
                                                    print("[lifetest] gravity apply=\(ok ? 1 : 0)")
                                                    fflush(stdout)
                                                    sleep(1)
                                                    let stop = ch_gravity_stop()
                                                    print("[lifetest] gravity stop=\(stop ? 1 : 0)")
                                                    fflush(stdout)
                                                    DispatchQueue.main.async {
                                                        mgr.teardownForLifecycle(reason: "lifetest-gravity-done", reinitAfter: false, waitSeconds: 10)
                                                        exit(0)
                                                    }
                                                }
                                                return
                                            }
                                            if CommandLine.arguments.contains("-lifetestnsbar"), let proc = mgr.sbProc {
                                                DispatchQueue.global(qos: .userInitiated).async {
                                                    let p = Unmanaged.passUnretained(proc).toOpaque()
                                                    let a = cy_nsbar_apply(p, 0)
                                                    print("[lifetest] nsbar apply=\(a ? 1 : 0)")
                                                    fflush(stdout)
                                                    sleep(2)
                                                    let b = cy_nsbar_apply(p, 0)
                                                    print("[lifetest] nsbar update=\(b ? 1 : 0)")
                                                    fflush(stdout)
                                                    let c = cy_nsbar_stop(p)
                                                    print("[lifetest] nsbar stop=\(c ? 1 : 0)")
                                                    fflush(stdout)
                                                    DispatchQueue.main.async {
                                                        mgr.teardownForLifecycle(reason: "lifetest-nsbar-done", reinitAfter: false, waitSeconds: 10)
                                                        exit(0)
                                                    }
                                                }
                                                return
                                            }
                                            if CommandLine.arguments.contains("-lifetestrespring") {
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                                    print("[lifetest] triggering respring")
                                                    fflush(stdout)
                                                    mgr.respring()
                                                }
                                            } else {
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                                    print("[lifetest] teardown+exit")
                                                    fflush(stdout)
                                                    mgr.teardownForLifecycle(reason: "lifetest-done", reinitAfter: false)
                                                    exit(0)
                                                }
                                            }
                                        }
                                    }
                                    return
                                }
                                if CommandLine.arguments.contains("-doubleinit") {
                                    print("[doubleinit] ds_run success=\(success ? 1 : 0) dsready=\(mgr.dsready)")
                                    fflush(stdout)
                                    if !success {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(1) }
                                        return
                                    }
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        let vr1 = vfs_init()
                                        let sr1 = sbx_escape(ds_get_our_proc())
                                        print("[doubleinit] first vfs=\(vr1) ready=\(vfs_isready()) sbx=\(sr1)")
                                        fflush(stdout)
                                        ds_fini()
                                        usleep(500_000)
                                        let r2 = ds_run()
                                        let vr2 = vfs_init()
                                        let sr2 = sbx_escape(ds_get_our_proc())
                                        print("[doubleinit] second ds_run=\(r2) vfs=\(vr2) ready=\(vfs_isready()) sbx=\(sr2)")
                                        fflush(stdout)
                                        DispatchQueue.main.async {
                                            mgr.teardownForLifecycle(reason: "doubleinit-done", reinitAfter: false, waitSeconds: 10)
                                            exit((r2 == 0 && vr2 == 0 && sr2 == 0) ? 0 : 2)
                                        }
                                    }
                                    return
                                }
                                if CommandLine.arguments.contains("-sysinit") {
                                    print("[sysinit] ds_run success=\(success ? 1 : 0) dsready=\(mgr.dsready)")
                                    fflush(stdout)
                                    if !success {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(1) }
                                        return
                                    }
                                    let sysCb: @convention(c) (UnsafePointer<CChar>?) -> Void = { msg in
                                        if let msg = msg {
                                            print("\(String(cString: msg))")
                                            fflush(stdout)
                                        }
                                    }
                                    vfs_setlogcallback(sysCb)
                                    sbx_setlogcallback(sysCb)
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        print("[sysinit] running vfs_init sequentially")
                                        fflush(stdout)
                                        let vr = vfs_init()
                                        print("[sysinit] vfs_init rc=\(vr) vfs_isready=\(vfs_isready())")
                                        fflush(stdout)
                                        usleep(500_000)
                                        print("[sysinit] running sbx_escape sequentially")
                                        fflush(stdout)
                                        let sr = sbx_escape(ds_get_our_proc())
                                        print("[sysinit] sbx_escape rc=\(sr)")
                                        fflush(stdout)
                                        usleep(2_000_000)
                                        DispatchQueue.main.async {
                                            print("[sysinit] teardown+exit")
                                            fflush(stdout)
                                            mgr.teardownForLifecycle(reason: "sysinit-done", reinitAfter: false)
                                            exit((vr == 0 && sr == 0) ? 0 : 2)
                                        }
                                    }
                                    return
                                }
                                if CommandLine.arguments.contains("-sigtermtest") && success {
                                    print("[sigtermtest] raising SIGTERM after init")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                        raise(SIGTERM)
                                    }
                                    return
                                }
                                if CommandLine.arguments.contains("-rcdump3") && success {
                                    let r = lara_rcdump3()
                                    print("[rcdump3] result=\(r)")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(0) }
                                    return
                                }
                                if CommandLine.arguments.contains("-rcdump2") && success {
                                    let r = lara_rcdump2()
                                    print("[rcdump2] result=\(r)")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(0) }
                                    return
                                }
                                if CommandLine.arguments.contains("-rcprobe") && success {
                                    let r = lara_rcprobe()
                                    print("[rcprobe] result=\(r)")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(0) }
                                    return
                                }
                                if CommandLine.arguments.contains("-rctest") && success {
                                    var target = "aned"
                                    if let i = CommandLine.arguments.firstIndex(of: "-rctarget"), i + 1 < CommandLine.arguments.count {
                                        target = CommandLine.arguments[i + 1]
                                    }
                                    let r = target.withCString { lara_rctest($0) }
                                    print("[rctest] result=\(r)")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(0) }
                                    return
                                }
                                if CommandLine.arguments.contains("-dump") && success {
                                    ds_dump_state()
                                    print("[autorun] dump written")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        exit(0)
                                    }
                                }
                                if CommandLine.arguments.contains("-smartio") && success {
                                    ds_smartio_probe()
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                        exit(0)
                                    }
                                }
                                if CommandLine.arguments.contains("-captest") && success {
                                    let p = ds_get_our_proc()
                                    var ok = 0
                                    for _ in 0..<150 {
                                        let v = ds_kread64(p + 0x60)
                                        if (v & 0xffffffff) == UInt64(ProcessInfo.processInfo.processIdentifier) { ok += 1 }
                                    }
                                    print("[captest] ok=\(ok)/150 loads=\(ds_krw_load_count())")
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        exit(0)
                                    }
                                }
                                if CommandLine.arguments.contains("-primtest") && success {
                                    let fm = FileManager.default
                                    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!.path
                                    let target = docs + "/prim_target.bin"
                                    let source = docs + "/prim_source.bin"
                                    let apfsPath = docs + "/prim_apfs.bin"
                                    try? Data("AAAAAAAAAAAAAAAA".utf8).write(to: URL(fileURLWithPath: target))
                                    try? Data("BBBBBBBBBBBBBBBB".utf8).write(to: URL(fileURLWithPath: source))
                                    try? Data("apfs".utf8).write(to: URL(fileURLWithPath: apfsPath))
                                    try? fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: target)
                                    let r1 = apfsPath.withCString { apfs_own($0, 1234, 1234) }
                                    let a1 = (try? fm.attributesOfItem(atPath: apfsPath)) ?? [:]
                                    print("[primtest] apfs_own(1234,1234) r=\(r1) uid=\(a1[.ownerAccountID] ?? "?") gid=\(a1[.groupOwnerAccountID] ?? "?")")
                                    let r2 = apfsPath.withCString { apfs_own($0, 501, 501) }
                                    let r3 = apfsPath.withCString { apfs_mod($0, 0o100444) }
                                    let a2 = (try? fm.attributesOfItem(atPath: apfsPath)) ?? [:]
                                    print("[primtest] apfs_own(501,501) r=\(r2) apfs_mod(0100444) r=\(r3) mode=\(String((a2[.posixPermissions] as? Int) ?? -1, radix: 8))")
                                    let vr = vfs_init()
                                    let vready = vfs_isready()
                                    print("[primtest] vfs_init=\(vr) ready=\(vready)")
                                    if vready {
                                        let ow = target.withCString { t in source.withCString { s in vfs_overwritefile(t, s) } }
                                        let data = (try? Data(contentsOf: URL(fileURLWithPath: target))) ?? Data()
                                        print("[primtest] vfs_overwritefile=\(ow) content=\(String(data: data, encoding: .utf8) ?? "?")")
                                        let lc = "/".withCString { ds_test_vfs_listdir($0) }
                                        print("[primtest] vfs_listdir(root)=\(lc)")
                                        let dt = ds_test_decrypt_self()
                                        print("[primtest] decrypt_self=\(dt)")
                                        let dsyn = ds_test_decrypt_synth()
                                        print("[primtest] decrypt_synth=\(dsyn)")
                                    }
                                    let sx = sbx_escape(ds_get_our_proc())
                                    print("[primtest] sbx_escape=\(sx)")
                                    let postPid = ds_kread64(ds_get_our_proc() + 0x60)
                                    let postFile = docs + "/prim_post_sbx.bin"
                                    let postWrite = (try? Data("postsbx".utf8).write(to: URL(fileURLWithPath: postFile))) != nil
                                    print(String(format: "[primtest] post-sbx kread pid=%u postFileWrite=%d", UInt32(truncatingIfNeeded: postPid), postWrite ? 1 : 0))
                                    if vready {
                                        let o1 = ota_set_disabled(true)
                                        let o2 = ota_set_disabled(false)
                                        print("[primtest] ota toggle true=\(o1) false=\(o2)")
                                        let s1 = screentime_disable(false, false, false, false)
                                        let s2 = screentime_enable()
                                        print("[primtest] screentime roundtrip disable=\(s1) enable=\(s2)")
                                    }
                                    try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target)
                                    try? fm.removeItem(atPath: target)
                                    try? fm.removeItem(atPath: source)
                                    try? fm.removeItem(atPath: apfsPath)
                                    try? fm.removeItem(atPath: postFile)
                                    fflush(stdout)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                        exit(0)
                                    }
                                    return
                                }
                                let proc = ds_get_our_proc()
                                let pidv = ds_kread64(proc + 0x60)
                                print(String(format: "[autorun] ds_kread64(proc+0x60)=0x%llx pid=%u mypid=%d",
                                             pidv, UInt32(truncatingIfNeeded: pidv), ProcessInfo.processInfo.processIdentifier))
                                let orig = ds_kread64(proc + 0x28)
                                ds_kwrite64(proc + 0x28, 0x4141414141414141)
                                let chk = ds_kread64(proc + 0x28)
                                ds_kwrite64(proc + 0x28, orig)
                                let rest = ds_kread64(proc + 0x28)
                                print(String(format: "[autorun] ds_kwrite64 proc+0x28 orig=0x%llx chk=0x%llx rest=0x%llx %@",
                                             orig, chk, rest, (chk == 0x4141414141414141 && rest == orig) ? "PASS" : "FAIL"))
                                print("[autorun] kcall_supported=\(ds_supports_kcall())")
                                let rc = RemoteCall(process: "SpringBoard", useMigFilterBypass: false)
                                print("[autorun] RemoteCall=\(rc == nil ? "nil" : "created") err=\(RemoteCall.lastInitError() ?? "none")")
                                print("[autorun] toggleaslr=\(toggleaslr()) crashproc=\(crashproc("SpringBoard"))")
                                print("[autorun] ota_set_disabled(true)=\(ota_set_disabled(true))")
                                print("[autorun] screentime_disable=\(screentime_disable(true, true, false, false))")
                                mgr.vfsinit { ok in print("[autorun] vfsinit=\(ok)") }
                                mgr.sbxescape { ok in print("[autorun] sbxescape=\(ok)") }
                                mgr.panic()
                                fflush(stdout)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                    exit(0)
                                }
                            }
                        }
                    }
            }
            .onChange(of: scenephase, perform: handleScenePhase)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                print("[lifecycle] willTerminate")
                fflush(stdout)
                mgr.terminateForLifecycle()
            }
            .onChange(of: mgr.sbxready) { ready in
                if ready {
                    iconthememgr.startPendingFixupIfPossible()
                }
            }
        }
    }
    
    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            // App-switcher force-quit sends SIGKILL after .inactive without a
            // .background or willTerminate callback.  Suspend RemoteCall and
            // restore/close the kernel socket carrier here so process death
            // cannot leave SpringBoard/kernel state wedged (#94).  The
            // exploit context stays alive and foreground only resumes the
            // carrier + RemoteCall (never a full ds_run re-init).
            print("[lifecycle] scene inactive: suspending RemoteCall/carrier")
            fflush(stdout)
            handlebg("inactive")

        case .background:
            print("[lifecycle] scene background")
            fflush(stdout)
            handlebg("background")
            if !CommandLine.arguments.contains("-lifetest") && !CommandLine.arguments.contains("-sysinit") && !CommandLine.arguments.contains("-sigtermtest") { globallogger.stopcapture() }

        case .active:
            print("[lifecycle] scene active")
            fflush(stdout)
            if !CommandLine.arguments.contains("-lifetest") && !CommandLine.arguments.contains("-sysinit") && !CommandLine.arguments.contains("-sigtermtest") { globallogger.capture() }
            iconthememgr.startPendingFixupIfPossible()
            mgr.handleSceneBecameActive()

        @unknown default:
            break
        }
    }
    
    private func handlebg(_ reason: String) {
        print("[lifecycle] handlebg start reason=\(reason) dsrunning=\(mgr.dsrunning) dsready=\(mgr.dsready) rcready=\(mgr.rcready) inFlight=\(mgr.lifecycleTeardownInFlight)")
        fflush(stdout)
        // Keep the kernel exploit/KRW/socket carrier alive across background,
        // but stop the SpringBoard RemoteCall session + status overlays before
        // iOS suspends us.  This avoids a dead synthetic worker/exception port
        // if the app is killed from the app switcher (#94).
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(
            withName: "lara-lifecycle-suspend", expirationHandler: {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            })
        mgr.suspendForBackground {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        print("[lifecycle] handlebg returned")
        fflush(stdout)
    }

    private func endbgtask(_ task: inout UIBackgroundTaskIdentifier) {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

// file picker fixes
extension UIDocumentPickerViewController {
    @objc func fix_init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> UIDocumentPickerViewController {
        return fix_init(forOpeningContentTypes: contentTypes, asCopy: true)
    }
}

// make strings compatiable with errors
extension String: @retroactive Error {}
