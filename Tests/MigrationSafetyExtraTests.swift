import Foundation
import Darwin

func extraRunBlocking(_ work: @escaping () async throws -> Void) -> Error? {
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var error: Error? }
    let box = Box()
    Task.detached {
        do { try await work() } catch { box.error = error }
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 30)
    return box.error
}

func runExtraMigrationTests() {
    print("MIGRATION_EXTRA_BEGIN")
    let startFailures = failures
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("3106-mig-extra-\(UUID().uuidString)", isDirectory: true)
    try! fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }

    // Migration normalize/canonical helpers
    expect(MigrationPathMath.normalizeRelativePath("Library//Caches/") == "Library/Caches",
           "migration normalizeRelativePath folds slashes")
    expect(MigrationPathMath.normalizeRelativePath("../x") == nil, "migration normalize rejects traversal")
    expect(MigrationPathMath.canonicalContainerPath("/var/mobile/Containers/Data/Application/X/") ==
           "/private/var/mobile/Containers/Data/Application/X", "canonical container path unifies /var alias and slash")

    // Old JSON without new optional fields decodes cleanly
    do {
        let root = base.appendingPathComponent("codable-root")
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        let plan = MigrationPlan(
            id: UUID(), sourceBundleID: "com.a", targetBundleID: "com.b",
            sourceContainerPath: root.path, targetContainerPath: root.path,
            mode: .merge, mappings: [MigrationMapping(sourceRelativePath: "Documents")],
            files: [MigrationFileRecord(relativePath: "Documents/a", isDirectory: false,
                                        byteCount: 3, inode: 10, device: 1, modifiedAt: Date(), sha256: nil)],
            totalBytes: 3, preSnapshotTarget: false, createdAt: Date())
        var receipt = MigrationReceipt(
            id: plan.id, state: .interrupted, plan: plan.summary, completedFiles: 0, completedBytes: 0,
            lastCompletedPath: nil, pendingExchange: false, exchangedMappings: [],
            resumable: true, updatedAt: Date(), failureReason: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var planObj = try! JSONSerialization.jsonObject(with: encoder.encode(plan)) as! [String: Any]
        planObj.removeValue(forKey: "immutableSourceCount"); planObj.removeValue(forKey: "preflightNotes")
        var files = planObj["files"] as! [[String: Any]]; files[0].removeValue(forKey: "mode")
        planObj["files"] = files
        var summary = planObj["summary"] as? [String: Any]
        _ = summary
        // plan.json does not embed summary, so test summary inside receipt.
        var receiptObj = try! JSONSerialization.jsonObject(with: encoder.encode(receipt)) as! [String: Any]
        receiptObj.removeValue(forKey: "appliedBytes"); receiptObj.removeValue(forKey: "pendingExchangeDetail")
        receiptObj.removeValue(forKey: "safetyWarnings")
        var sumObj = receiptObj["plan"] as! [String: Any]
        for key in ["sourceRootInode", "targetRootInode", "sourceRootDevice", "targetRootDevice"] {
            sumObj.removeValue(forKey: key)
        }
        receiptObj["plan"] = sumObj
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decodedPlan = try! decoder.decode(MigrationPlan.self,
                                              from: JSONSerialization.data(withJSONObject: planObj))
        expect(decodedPlan.files[0].mode == nil && decodedPlan.immutableSourceCount == nil,
               "legacy plan.json without optional fields decodes")
        let decodedReceipt = try! decoder.decode(MigrationReceipt.self,
                                                 from: JSONSerialization.data(withJSONObject: receiptObj))
        expect(decodedReceipt.appliedBytes == nil && decodedReceipt.pendingExchangeDetail == nil,
               "legacy receipt.json without new optional fields decodes")
        receipt.appliedBytes = 0
    }

    // EPERM keepIdentical (same content) and preserve-on-diff
    do {
        let dir = base.appendingPathComponent("eperm")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("source.bin")
        let dest = dir.appendingPathComponent("dest.bin")
        try! Data("identical-content".utf8).write(to: source)
        try! Data("identical-content".utf8).write(to: dest)
        var st = stat(); _ = lstat(dest.path, &st)
        let expected = MigrationFileRecord(
            relativePath: "dest.bin", isDirectory: false, byteCount: Int64(st.st_size),
            inode: UInt64(st.st_ino), device: UInt64(st.st_dev),
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), sha256: nil)
        let parentFD = open(dir.path, O_RDONLY | O_DIRECTORY)
        defer { close(parentFD) }
        MigrationFileCopy.overwriteRenameHookForTesting = { _, _, _, _ in errno = EPERM; return -1 }
        defer { MigrationFileCopy.overwriteRenameHookForTesting = nil }

        let temp1 = dir.appendingPathComponent("t1.partial").path
        _ = try! MigrationFileCopy.copyToTemp(source: source.path, tempPath: temp1, token: nil)
        let out1 = try? MigrationFileCopy.commitTempInDirectory(
            directoryFD: parentFD, tempName: "t1.partial", destinationName: "dest.bin",
            displayPath: dest.path, expected: expected, token: nil)
        expect(out1 == .keptIdentical, "EPERM identical hash returns keepIdentical success")
        expect(!fm.fileExists(atPath: temp1), "keepIdentical cleans unused temp file")

        try! Data("DIFFERENT-DATA".utf8).write(to: dest)
        var st2 = stat(); _ = lstat(dest.path, &st2)
        let expected2 = MigrationFileRecord(
            relativePath: "dest.bin", isDirectory: false, byteCount: Int64(st2.st_size),
            inode: UInt64(st2.st_ino), device: UInt64(st2.st_dev),
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(st2.st_mtimespec.tv_sec)), sha256: nil)
        let temp2 = dir.appendingPathComponent("t2.partial").path
        _ = try! MigrationFileCopy.copyToTemp(source: source.path, tempPath: temp2, token: nil)
        var threwDiff = false
        do {
            _ = try MigrationFileCopy.commitTempInDirectory(
                directoryFD: parentFD, tempName: "t2.partial", destinationName: "dest.bin",
                displayPath: dest.path, expected: expected2, token: nil)
        } catch { threwDiff = true }
        expect(threwDiff, "EPERM differing hash throws recoverable failure")
        expect(fm.fileExists(atPath: temp2), "EPERM differing hash preserves temp for resume")
        expect((try? String(contentsOf: dest, encoding: .utf8)) == "DIFFERENT-DATA",
               "EPERM differing hash leaves destination untouched")
        unlink(temp2)
        MigrationFileCopy.overwriteRenameHookForTesting = nil
    }

    // End-to-end target-only symlink inside replace sweep: outside zero damage
    do {
        let srcC = base.appendingPathComponent("s1"), dstC = base.appendingPathComponent("t1")
        let outside = base.appendingPathComponent("outside-sweep")
        try! fm.createDirectory(at: srcC.appendingPathComponent("Documents/Sub"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstC.appendingPathComponent("Documents/Sub"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try! Data("victim-bytes".utf8).write(to: outside.appendingPathComponent("victim.txt"))
        try! Data("from-source".utf8).write(to: srcC.appendingPathComponent("Documents/Sub/good.txt"))
        try! fm.createSymbolicLink(atPath: dstC.appendingPathComponent("Documents/Sub/escape").path,
                                  withDestinationPath: outside.path)
        let appS = InstalledApp(bundleID: "com.s1", name: "s", containerPath: srcC.path, version: "1", icon: nil)
        let appT = InstalledApp(bundleID: "com.t1", name: "t", containerPath: dstC.path, version: "1", icon: nil)
        let mappings = [MigrationMapping(sourceRelativePath: "Documents/Sub")]
        // Run via runEngine helper defined by harness
        let ok = runEngine { engine in
            let plan = try await engine.prepare(source: appS, target: appT, mappings: mappings, mode: .replace, preSnapshotTarget: false)
            _ = try await engine.run(plan: plan, token: CancellationToken(), onProgress: { _ in })
        }
        expect(ok, "replace with target-only symlink completes")
        expect((try? String(contentsOf: outside.appendingPathComponent("victim.txt"), encoding: .utf8)) == "victim-bytes",
               "sweep never followed target symlink to delete outside victim")
        expect(!fm.fileExists(atPath: dstC.appendingPathComponent("Documents/Sub/victim.txt").path),
               "sweep did not materialize outside files in container")
        var ls = stat()
        expect(lstat(dstC.appendingPathComponent("Documents/Sub/escape").path, &ls) == 0
               && (ls.st_mode & S_IFMT) == S_IFLNK, "target symlink itself preserved after sweep")
    }

    // Post-prepare ancestor symlink swap on target write path -> abort, mark interrupted, zero outside write
    do {
        let srcC = base.appendingPathComponent("s2"), dstC = base.appendingPathComponent("t2")
        let outside = base.appendingPathComponent("outside-write")
        try! fm.createDirectory(at: srcC.appendingPathComponent("Library/Data"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstC.appendingPathComponent("Library/Data"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try! Data("keep-me".utf8).write(to: outside.appendingPathComponent("sentinel.txt"))
        try! Data("payload".utf8).write(to: srcC.appendingPathComponent("Library/Data/new.bin"))
        let appS = InstalledApp(bundleID: "com.s2", name: "s", containerPath: srcC.path, version: "1", icon: nil)
        let appT = InstalledApp(bundleID: "com.t2", name: "t", containerPath: dstC.path, version: "1", icon: nil)
        let mapping = [MigrationMapping(sourceRelativePath: "Library/Data")]
        let runErr = extraRunBlocking {
            let engine = MigrationEngine()
            let plan = try await engine.prepare(source: appS, target: appT, mappings: mapping, mode: .merge, preSnapshotTarget: false)
            // Swap ancestor Library into a symlink AFTER prepare
            try fm.removeItem(atPath: dstC.appendingPathComponent("Library").path)
            try fm.createSymbolicLink(atPath: dstC.appendingPathComponent("Library").path,
                                      withDestinationPath: outside.path)
            _ = try await engine.run(plan: plan, token: CancellationToken(), onProgress: { _ in })
        }
        expect(runErr != nil, "run aborted when target ancestor turned into symlink after prepare")
        expect((try? String(contentsOf: outside.appendingPathComponent("sentinel.txt"), encoding: .utf8)) == "keep-me",
               "outside sentinel untouched after ancestor symlink swap")
        expect(!fm.fileExists(atPath: outside.appendingPathComponent("Data/new.bin").path)
               && !fm.fileExists(atPath: outside.appendingPathComponent("new.bin").path),
               "zero payload bytes written outside target container")
        let receipts = MigrationCheckpointStore.loadAll()
        let matching = receipts.filter { $0.plan.targetContainerPath == dstC.path }
        expect(matching.first?.state == .interrupted && matching.first?.resumable == true,
               "failed run persisted .interrupted resumable receipt immediately")
    }

    // Collision preflight before writes + file/descendant pure check
    do {
        let srcC = base.appendingPathComponent("s3"), dstC = base.appendingPathComponent("t3")
        try! fm.createDirectory(at: srcC.appendingPathComponent("A"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: srcC.appendingPathComponent("B"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstC.appendingPathComponent("out"), withIntermediateDirectories: true)
        try! Data("1".utf8).write(to: srcC.appendingPathComponent("A/f.txt"))
        try! Data("2".utf8).write(to: srcC.appendingPathComponent("B/g.txt"))
        try! Data("OLD".utf8).write(to: dstC.appendingPathComponent("out/a.txt"))
        let appS = InstalledApp(bundleID: "com.s3", name: "s", containerPath: srcC.path, version: "1", icon: nil)
        let appT = InstalledApp(bundleID: "com.t3", name: "t", containerPath: dstC.path, version: "1", icon: nil)
        let collide: [MigrationMapping] = [
            MigrationMapping(sourceRelativePath: "A/f.txt", targetRelativePath: "out/a.txt"),
            MigrationMapping(sourceRelativePath: "B/g.txt", targetRelativePath: "./out/a.txt")
        ]
        let err = extraRunBlocking {
            _ = try await MigrationEngine().prepare(source: appS, target: appT, mappings: collide, mode: .replace, preSnapshotTarget: false)
        }
        if let err, case EngineError.targetCollision = err { expect(true, "prepare rejects normalized target collision") }
        else { expect(false, "prepare must throw targetCollision, got \(String(describing: err))") }
        expect((try? String(contentsOf: dstC.appendingPathComponent("out/a.txt"), encoding: .utf8)) == "OLD",
               "collision preflight made zero writes to target")
        expect(MigrationPathMath.targetEntryCollisions([
            (relativePath: "file", isDirectory: false), (relativePath: "file/sub", isDirectory: false)
        ]) == ["file"], "migration file vs file/sub collision detected")
    }

    // Unstarted vs partial write container drift
    do {
        let sOld = base.appendingPathComponent("s-old"), tOld = base.appendingPathComponent("t-old")
        let sNew = base.appendingPathComponent("s-new"), tNew = base.appendingPathComponent("t-new")
        for u in [sOld, tOld, sNew, tNew] { try! fm.createDirectory(at: u, withIntermediateDirectories: true) }
        try! Data("1234".utf8).write(to: tOld.appendingPathComponent("a"))
        let plan = MigrationPlan(
            id: UUID(), sourceBundleID: "com.a", targetBundleID: "com.b",
            sourceContainerPath: sOld.path, targetContainerPath: tOld.path, mode: .merge,
            mappings: [MigrationMapping(sourceRelativePath: "a")],
            files: [MigrationFileRecord(relativePath: "a", isDirectory: false, byteCount: 4, inode: 1, device: 1, modifiedAt: Date(), sha256: nil)],
            totalBytes: 4, preSnapshotTarget: false, createdAt: Date())
        var unstarted = MigrationReceipt(
            id: plan.id, state: .interrupted, plan: plan.summary, completedFiles: 0, completedBytes: 0,
            lastCompletedPath: nil, pendingExchange: false, exchangedMappings: [],
            resumable: true, updatedAt: Date(), failureReason: nil)
        let retargeted = try! MigrationResumeService.planForResume(
            storedPlan: plan, receipt: unstarted, liveSourcePath: sNew.path, liveTargetPath: tNew.path)
        expect(MigrationPathMath.canonicalContainerPath(retargeted.targetContainerPath) == MigrationPathMath.canonicalContainerPath(tNew.path), "unstarted resume switches to fresh target path")

        var partial = unstarted
        partial.appliedBytes = 4
        partial.lastCompletedPath = "a"
        let kept = try! MigrationResumeService.planForResume(
            storedPlan: plan, receipt: partial, liveSourcePath: sNew.path, liveTargetPath: tNew.path)
        expect(kept.targetContainerPath == tOld.path, "partial resume keeps recorded target path")

        try! fm.removeItem(at: tOld)
        do {
            _ = try MigrationResumeService.planForResume(
                storedPlan: plan, receipt: partial, liveSourcePath: sNew.path, liveTargetPath: tNew.path)
            expect(false, "partial resume with deleted recorded target must refuse")
        } catch { expect(true, "partial resume refused deleted/changed recorded target") }
        try! MigrationCheckpointStore.savePlan(plan)
        let val = MigrationResumeService.validate(partial, resolvedSource: sNew.path, resolvedTarget: tNew.path, depth: .fast)
        expect(val.verdict == .containerChangedNeedsRollback(side: "target"),
               "validate surfaces containerChangedNeedsRollback for changed target container")
    }

    // Running app preflight default refusal
    do {
        let srcC = base.appendingPathComponent("rs"), dstC = base.appendingPathComponent("rt")
        try! fm.createDirectory(at: srcC, withIntermediateDirectories: true)
        try! fm.createDirectory(at: dstC, withIntermediateDirectories: true)
        let appS = InstalledApp(bundleID: "com.run.src", name: "s", containerPath: srcC.path, version: "1", icon: nil)
        let appT = InstalledApp(bundleID: "com.run.dst", name: "t", containerPath: dstC.path, version: "1", icon: nil)
        MigrationAppRunGuard.probeOverrideForTesting = { bid in bid == "com.run.dst" ? .running(4242) : .notRunning }
        defer { MigrationAppRunGuard.probeOverrideForTesting = nil }
        let err = extraRunBlocking {
            _ = try await MigrationEngine().prepare(source: appS, target: appT,
                                                    mappings: [MigrationMapping(sourceRelativePath: "Documents")],
                                                    mode: .merge, preSnapshotTarget: false)
        }
        if let err, case EngineError.runningApps(let ids) = err {
            expect(ids == ["com.run.dst"], "running target app preflight identifies running bundle")
        } else { expect(false, "running app preflight should throw runningApps") }
        MigrationAppRunGuard.probeOverrideForTesting = nil
    }

    print("MIGRATION_EXTRA_END extraFailures=\(failures - startFailures)")
}
