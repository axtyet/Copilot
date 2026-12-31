import Foundation
import Testing
@testable import AppPorts

struct MenuBarCompanionTests {
    private let drive = RegisteredExternalDrive(id: "test", path: "/Volumes/Fixture", displayName: "Fixture", volumeUUID: "ABC")

    @Test @MainActor func refusingExtensionCancelsInsteadOfForceQuitting() async throws {
        do {
            try await OverviewDashboardModel.terminateApplicationsGracefully(
                targetPIDs: [123], timeout: 0.03, extensionForceGracePeriod: nil, pollIntervalNanoseconds: 5_000_000,
                runningSnapshot: { [.init(pid: 123, name: "Fixture", bundlePath: "/tmp/Fixture.appex", activationPolicy: .prohibited)] },
                sendTerminate: { _ in Issue.record("Unexpected termination request") }, sendSigterm: { _ in },
                sendForceTerminate: { _ in Issue.record("Never force quit from the menu bar") }, isKernelAlive: { _ in true })
            Issue.record("Expected the extension to block ejection")
        } catch ManualSparseCompactService.CompactError.appsStillRunning(let names) {
            #expect(names == ["Fixture"])
        }
    }

    @Test func reusedPathIsNotTheSelectedDrive() {
        #expect(!CompanionDrive.matches(drive, mountedUUID: "DEF"))
        #expect(!CompanionDrive.matches(drive, mountedUUID: nil))
        #expect(CompanionDrive.matches(drive, mountedUUID: "abc"))
    }

    @Test func suppressedDrivesSkipAllProbesAndOnlyMountedPausesRetry() throws {
        let id = UUID()
        for state in [PhysicalDiskState.online, .offline, .unknown, .unmounted] {
            let row = try CompanionDrive.read(drive, suppressed: .paused(state, id), mounts: [],
                isMounted: { _ in Issue.record("unexpected mount probe"); return true },
                capacity: { _ in Issue.record("unexpected capacity probe"); return nil })
            #expect(row.state.canEject == (state == .online))
            #expect(row.state.retryID == (state == .online ? id : nil))
            #expect(row.space == nil)
        }
        #expect(!CompanionDrive.State.ejecting.canEject)
        #expect(!CompanionDrive.State.imagePaused.canEject)
    }

    @Test func onlyOnlineDrivesOfferUnlockForTheirOwnEncryptedVolumes() throws {
        let mount = ContainerMountRecord(appName: "Example", bundleIdentifier: nil, dataDirType: "test",
            mountPointPath: "/tmp/fixture", volumeUUID: "DATA", volumeName: "data", externalRootPath: drive.path, isEncrypted: true)
        var other = mount
        other.imagePath = "/Volumes/Fixture-2/data.sparsebundle"
        other.backingEngine = .sparseBundle
        let row = try CompanionDrive.read(drive, suppressed: nil, mounts: [mount, other], isMounted: { _ in true },
            capacity: { _ in StorageSpaceSnapshot(total: 1000, available: 460) }, needsPassword: { _ in true })
        #expect(row.space?.available == 460)
        #expect(row.locked == [mount])
        #expect(row.needsAttention)
        #expect(row.state.canEject)
        let offline = try CompanionDrive.read(drive, suppressed: nil, mounts: [mount], isMounted: { _ in false },
            capacity: { _ in Issue.record("unexpected capacity probe"); return nil },
            needsPassword: { _ in Issue.record("unexpected password probe"); return false })
        #expect(offline.locked.isEmpty)
        #expect(!offline.state.canEject)
        #expect(!offline.needsAttention)
    }
}
