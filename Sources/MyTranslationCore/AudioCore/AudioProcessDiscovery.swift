import AppKit
import CoreAudio
import Foundation

public final class AudioProcessDiscovery: Sendable {
    public init() {}

    public func discoverCallApplications() -> [RunningAudioAppInfo] {
        let runningApps = NSWorkspace.shared.runningApplications
        let audioProcesses = queryAudioProcesses()
        let selfPID = ProcessInfo.processInfo.processIdentifier

        var byBundle: [String: (name: String, pids: Set<pid_t>, objects: [AudioObjectID], audible: Bool)] = [:]

        // Pre-seed known meeting apps if running
        for app in runningApps {
            guard app.processIdentifier != selfPID,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty else {
                continue
            }
            let isKnown = RunningAudioAppInfo.knownMeetingBundleIDs.contains { $0.bundleID == bundleID }
            let isRegular = app.activationPolicy == .regular
            if isKnown || isRegular {
                let name = RunningAudioAppInfo.knownMeetingBundleIDs.first(where: { $0.bundleID == bundleID })?.label
                    ?? app.localizedName
                    ?? bundleID
                var entry = byBundle[bundleID] ?? (name, [], [], false)
                entry.pids.insert(app.processIdentifier)
                byBundle[bundleID] = entry
            }
        }

        // Enrich with Core Audio process objects (including Chromium & WebKit helper processes)
        for proc in audioProcesses {
            guard proc.pid != selfPID else { continue }
            let matchedBundle = resolveParentBundleID(
                pid: proc.pid,
                processBundleID: proc.bundleID,
                runningApps: runningApps
            )
            guard let bundleID = matchedBundle, !bundleID.isEmpty else { continue }

            let fallbackName = RunningAudioAppInfo.knownMeetingBundleIDs.first(where: { $0.bundleID == bundleID })?.label
                ?? runningApps.first(where: { $0.bundleIdentifier == bundleID })?.localizedName
                ?? bundleID

            var entry = byBundle[bundleID] ?? (fallbackName, [], [], false)
            entry.pids.insert(proc.pid)
            entry.objects.append(proc.objectID)
            entry.audible = entry.audible || proc.isRunningOutput
            byBundle[bundleID] = entry
        }

        return byBundle.map { bundleID, entry in
            RunningAudioAppInfo(
                bundleIdentifier: bundleID,
                displayName: entry.name,
                pids: Array(entry.pids).sorted(),
                processObjectIDs: entry.objects,
                isCurrentlyProducingAudio: entry.audible
            )
        }
        .sorted { lhs, rhs in
            let lhsKnown = RunningAudioAppInfo.knownMeetingBundleIDs.contains { $0.bundleID == lhs.bundleIdentifier }
            let rhsKnown = RunningAudioAppInfo.knownMeetingBundleIDs.contains { $0.bundleID == rhs.bundleIdentifier }
            if lhsKnown != rhsKnown { return lhsKnown }
            if lhs.isCurrentlyProducingAudio != rhs.isCurrentlyProducingAudio {
                return lhs.isCurrentlyProducingAudio
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    public func processObjectIDs(forBundleID bundleID: String) -> [AudioObjectID] {
        discoverCallApplications()
            .first(where: { $0.bundleIdentifier == bundleID })?
            .processObjectIDs ?? []
    }

    public func selfAudioProcessObjectIDs() -> [AudioObjectID] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfBid = Bundle.main.bundleIdentifier
        return queryAudioProcesses()
            .filter { $0.pid == selfPID || (selfBid != nil && $0.bundleID == selfBid) }
            .map(\.objectID)
    }

    public static func expandedBundleIDs(for bundleID: String) -> [String] {
        switch bundleID {
        case "com.google.Chrome":
            return ["com.google.Chrome", "com.google.Chrome.helper"]
        case "com.google.Chrome.canary":
            return ["com.google.Chrome.canary", "com.google.Chrome.canary.helper"]
        case "com.apple.Safari":
            return ["com.apple.Safari", "com.apple.WebKit.GPU", "com.apple.WebKit.WebContent"]
        case "company.thebrowser.Browser":
            return ["company.thebrowser.Browser", "company.thebrowser.Browser.helper"]
        case "com.microsoft.edgemac":
            return ["com.microsoft.edgemac", "com.microsoft.edgemac.helper"]
        case "com.brave.Browser":
            return ["com.brave.Browser", "com.brave.Browser.helper"]
        case "org.mozilla.firefox":
            return ["org.mozilla.firefox", "org.mozilla.plugincontainer"]
        case "us.zoom.xos":
            return ["us.zoom.xos", "us.zoom.ZoomAudioDevice", "us.zoom.caphost"]
        default:
            return [bundleID, "\(bundleID).helper"]
        }
    }

    private struct RawAudioProcess {
        let objectID: AudioObjectID
        let pid: pid_t
        let bundleID: String?
        let isRunningOutput: Bool
    }

    private func queryAudioProcesses() -> [RawAudioProcess] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &objectIDs
        ) == noErr else {
            return []
        }

        return objectIDs.compactMap { objID in
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSize, &pid) == noErr else {
                return nil
            }

            var bidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfBid: Unmanaged<CFString>?
            var bidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bid: String?
            if AudioObjectGetPropertyData(objID, &bidAddr, 0, nil, &bidSize, &cfBid) == noErr {
                bid = cfBid?.takeRetainedValue() as String?
            } else {
                bid = nil
            }

            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var runningOut: UInt32 = 0
            var outSize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(objID, &outAddr, 0, nil, &outSize, &runningOut)

            return RawAudioProcess(
                objectID: objID,
                pid: pid,
                bundleID: bid,
                isRunningOutput: runningOut != 0
            )
        }
    }

    private func resolveParentBundleID(
        pid: pid_t,
        processBundleID: String?,
        runningApps: [NSRunningApplication]
    ) -> String? {
        if let direct = runningApps.first(where: { $0.processIdentifier == pid })?.bundleIdentifier {
            return mapHelperBundleID(direct) ?? direct
        }
        if let processBundleID, !processBundleID.isEmpty {
            if let mapped = mapHelperBundleID(processBundleID) {
                return mapped
            }
            return processBundleID
        }
        if let app = NSRunningApplication(processIdentifier: pid), let bid = app.bundleIdentifier {
            return mapHelperBundleID(bid) ?? bid
        }
        return nil
    }

    private func mapHelperBundleID(_ bid: String) -> String? {
        if bid == "com.apple.WebKit.GPU" || bid == "com.apple.WebKit.WebContent" {
            return "com.apple.Safari"
        }
        for known in RunningAudioAppInfo.knownMeetingBundleIDs where bid.hasPrefix(known.bundleID) {
            return known.bundleID
        }
        if bid.hasSuffix(".helper") {
            return String(bid.dropLast(".helper".count))
        }
        return nil
    }
}
