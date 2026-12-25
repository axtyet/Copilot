#!/usr/bin/env python3
"""Exercise the production silent-engine route gates without audio hardware."""
import pathlib
import re
import subprocess
import tempfile

source = pathlib.Path(__file__).resolve().parents[1] / "HongGuo/Player/HGEpisodePlayer.swift"
keepalive = source.read_text().split("@MainActor enum HGAudioKeepAlive", 1)[1]
assert "AVAudioSession.interruptionNotification" in keepalive.split("private static var wanted", 1)[0], "retry observation must exist even if engine startup fails"
startup = keepalive.split("    static func start() {", 1)[1].split("        if let engine", 1)[0]
helpers = "".join(re.findall(r"    private static (?:var canRun|func reconcileRoute).*?\n    \}\n", keepalive, re.S))
if "func reconcileRoute" not in helpers:
    helpers += "    static func reconcileRoute() {}\n"
program = r'''
import Foundation

enum UIApplication {
    enum State { case active, background }
    final class App { var applicationState = State.active }
    static let shared = App()
}
final class AVAudioSession {
    enum Port { case builtInSpeaker, builtInReceiver, headphones, airPlay, bluetoothA2DP, bluetoothLE, bluetoothHFP }
    struct Output { let portType: Port }
    struct Route { var outputs: [Output] = [] }
    var currentRoute = Route()
    static let session = AVAudioSession()
    static func sharedInstance() -> AVAudioSession { session }
}
@MainActor enum HGAudioKeepAlive {
    static var wanted = false
    static var engine: Bool?
    static var starts = 0
    static var failStart = false
    static let lifecycle = 0
    static func stop() { engine = nil }
    static func changeRoute() { reconcileRoute() }
''' + helpers + "    static func start() {" + startup + r'''
        if engine == nil && !failStart { starts += 1; engine = true }
    }
}
@main struct Test {
    @MainActor static func main() {
        var failures = 0
        func check(_ ok: Bool, _ label: String) {
            print("\(ok ? "PASS" : "FAIL") \(label)")
            if !ok { failures += 1 }
        }
        func setRoute(_ ports: [AVAudioSession.Port]) {
            AVAudioSession.session.currentRoute.outputs = ports.map { .init(portType: $0) }
        }
        for (ports, shouldStart): ([AVAudioSession.Port], Bool) in [
            ([.builtInSpeaker], false), ([.builtInReceiver], false), ([.headphones], false),
            ([.airPlay], false), ([], false), ([.bluetoothA2DP], true),
            ([.bluetoothLE], true), ([.bluetoothHFP], true)
        ] {
            setRoute(ports)
            HGAudioKeepAlive.stop()
            HGAudioKeepAlive.start()
            check((HGAudioKeepAlive.engine != nil) == shouldStart, "startup on \(ports) matches Bluetooth policy")
        }
        setRoute([.builtInSpeaker])
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.engine == nil, "switching to speaker stops the engine")
        setRoute([.bluetoothA2DP])
        let startsBeforeReconnect = HGAudioKeepAlive.starts
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.starts == startsBeforeReconnect + 1, "switching back to Bluetooth restores requested keepalive")
        HGAudioKeepAlive.stop()
        HGAudioKeepAlive.failStart = true
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.engine == nil, "interrupted startup leaves no engine")
        HGAudioKeepAlive.failStart = false
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.engine != nil, "reconciliation retries the requested startup after interruption")
        HGAudioKeepAlive.stop()
        UIApplication.shared.applicationState = .background
        HGAudioKeepAlive.start()
        check(HGAudioKeepAlive.engine == nil, "Bluetooth does not start silent engine in background")
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.engine == nil, "queued reconciliation does not start in background")
        UIApplication.shared.applicationState = .active
        HGAudioKeepAlive.wanted = false
        HGAudioKeepAlive.changeRoute()
        check(HGAudioKeepAlive.engine == nil, "route change does not re-enable released keepalive")
        exit(failures == 0 ? 0 : 1)
    }
}
'''
with tempfile.TemporaryDirectory(prefix="hg-audio-keepalive-") as tmp:
    src = pathlib.Path(tmp) / "main.swift"
    binary = pathlib.Path(tmp) / "test"
    src.write_text(program)
    subprocess.run(["swiftc", "-parse-as-library", str(src), "-o", str(binary)], check=True)
    raise SystemExit(subprocess.run([str(binary)]).returncode)
