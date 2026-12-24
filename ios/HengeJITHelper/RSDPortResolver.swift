// SPDX-License-Identifier: GPL-2.0-or-later
// Fork doctoralvarez/Henge — version 1.1.0
// Changelog:
//  - 1.1.0 (2026-12-24 13:58 America/Mazatlan): only this device's own _remotepairing._tcp counts (LocalOnly,
//    then by host name); another device's port (an iPhone on the same Wi-Fi) made JIT time out. Needs testing.
//  - 1.0.0: upstream.
import Foundation
import dnssd

/// Finds the port this device's RemotePairing service listens on, for when Henge could not.
///
/// Since iOS 26 the device picks that port at boot and advertises it as `_remotepairing._tcp`; the fixed
/// 49152 StikJIT falls back to is closed then, so every attempt times out at 10.7.0.1:49152. Henge's own lookup
/// (RemotePairingPortDiscovery) connects to the service to learn its port, and on some devices that never
/// becomes ready. This reads the port from the service's SRV record with DNSServiceResolve instead, which
/// needs no connection.
///
/// Only this device's own service counts (fork doctoralvarez/Henge, 2026-12-24): other devices on the same Wi-Fi
/// advertise `_remotepairing._tcp` too, and the first one to answer used to win. An iPhone nearby gave its port
/// (58971 on iPhone-Dr-Alvarez.local.), Henge tried it at 10.7.0.1 (this iPad, through LocalDevVPN) and every
/// attempt timed out. Now: services registered on this device (LocalOnly) first; then, on the network, only one
/// whose host is this device's own name; with none, no port, so the helper scans 10.7.0.1 itself.
/// Needs proper testing on a device.
enum RSDPortResolver {
    struct Result {
        var port: UInt16?
        /// What happened, for the log: the port found, or why there is none.
        var detail: String
    }

    private static let serviceType = "_remotepairing._tcp"

    /// Blocks for at most `timeout`. Call it off the main thread.
    static func resolve(timeout: TimeInterval = 4) -> Result {
        // 1. this device's own registration only
        let local = browse(interface: UInt32.max /* kDNSServiceInterfaceIndexLocalOnly */, timeout: min(2, timeout),
                           accept: { _ in true })
        if local.port != nil { return Result(port: local.port, detail: local.detail + " (this device)") }
        // 2. the network, keeping only a host with this device's own name
        let own = ownHostNames()
        let network = browse(interface: 0, timeout: max(1, timeout - 2), accept: { host in
            own.contains(normalized(host))
        })
        if network.port != nil { return Result(port: network.port, detail: network.detail + " (this device by name)") }
        return Result(port: nil, detail: "this device's own service not found (\(local.detail); \(network.detail))")
    }

    /// This device's host names as mDNS shows them ("ipad-dr-alvarez.local"), lowercased, without a final dot.
    private static func ownHostNames() -> Set<String> {
        var names = Set<String>()
        let processName = normalized(ProcessInfo.processInfo.hostName)
        if !processName.isEmpty { names.insert(processName) }
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            let name = normalized(String(cString: buffer))
            if !name.isEmpty { names.insert(name) }
        }
        for name in Array(names) where !name.hasSuffix(".local") && name != "localhost" { names.insert(name + ".local") }
        names.remove("localhost")
        names.remove("localhost.local")
        return names
    }

    private static func normalized(_ host: String) -> String {
        var value = host.lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    private static func browse(interface: UInt32, timeout: TimeInterval, accept: @escaping (String) -> Bool) -> Result {
        let state = State(accept: accept)
        let queue = DispatchQueue(label: "com.henge.app.jit-helper.rsd-port")
        let context = Unmanaged.passRetained(state)
        defer { context.release() }

        var browseRef: DNSServiceRef?
        let browseError = DNSServiceBrowse(&browseRef, 0, interface, serviceType, "local.", browseCallback,
                                           context.toOpaque())
        guard browseError == kDNSServiceErr_NoError, let browseRef else {
            return Result(port: nil, detail: "browse could not start (\(describe(browseError)))")
        }
        state.queue = queue
        DNSServiceSetDispatchQueue(browseRef, queue)

        let found = state.done.wait(timeout: .now() + timeout) == .success
        // Tear down on the queue the callbacks run on, so none runs after its ref is gone.
        return queue.sync {
            DNSServiceRefDeallocate(browseRef)
            state.resolveRefs.forEach(DNSServiceRefDeallocate)
            state.resolveRefs.removeAll()
            state.finished = true
            if found, let port = state.port {
                return Result(port: port, detail: "resolved \(serviceType) to port \(port) on \(state.host ?? "?")")
            }
            var detail = "no port within \(Int(timeout))s: \(state.seen) service(s) seen"
            if !state.skipped.isEmpty { detail += ", other devices skipped: \(state.skipped.joined(separator: ", "))" }
            if let error = state.lastError { detail += ", last error \(describe(error))" }
            return Result(port: nil, detail: detail)
        }
    }

    /// Only touched on `queue` once the browse has started.
    private final class State {
        let done = DispatchSemaphore(value: 0)
        let accept: (String) -> Bool
        var skipped: [String] = []
        init(accept: @escaping (String) -> Bool) { self.accept = accept }
        var queue: DispatchQueue?
        var resolveRefs: [DNSServiceRef] = []
        var seen = 0
        var port: UInt16?
        var host: String?
        var lastError: DNSServiceErrorType?
        var finished = false

        func finish(port: UInt16, host: String) {
            guard self.port == nil, !finished else { return }
            self.port = port
            self.host = host
            done.signal()
        }
    }

    private static let browseCallback: DNSServiceBrowseReply = { _, flags, interface, error, name, type, domain, context in
        guard let context else { return }
        let state = Unmanaged<State>.fromOpaque(context).takeUnretainedValue()
        guard !state.finished, state.port == nil else { return }
        guard error == kDNSServiceErr_NoError else {
            state.lastError = error
            return
        }
        guard (flags & kDNSServiceFlagsAdd) != 0, let name, let type, let domain else { return }
        state.seen += 1
        var resolveRef: DNSServiceRef?
        let resolveError = DNSServiceResolve(&resolveRef, 0, interface, name, type, domain, resolveCallback, context)
        guard resolveError == kDNSServiceErr_NoError, let resolveRef, let queue = state.queue else {
            state.lastError = resolveError
            return
        }
        state.resolveRefs.append(resolveRef)
        DNSServiceSetDispatchQueue(resolveRef, queue)
    }

    private static let resolveCallback: DNSServiceResolveReply = { _, _, _, error, _, host, port, _, _, context in
        guard let context else { return }
        let state = Unmanaged<State>.fromOpaque(context).takeUnretainedValue()
        guard error == kDNSServiceErr_NoError else {
            state.lastError = error
            return
        }
        // The port arrives in network byte order.
        let value = UInt16(bigEndian: port)
        guard value != 0 else { return }
        let hostName = host.map { String(cString: $0) } ?? "?"
        // another device's service (an iPhone on the same Wi-Fi): its port is not this device's
        guard state.accept(hostName) else {
            if !state.skipped.contains(hostName) { state.skipped.append(hostName) }
            return
        }
        state.finish(port: value, host: hostName)
    }

    private static func describe(_ error: DNSServiceErrorType) -> String {
        switch Int(error) {
        case Int(kDNSServiceErr_PolicyDenied): return "PolicyDenied: Local Network access is off for Henge"
        case Int(kDNSServiceErr_NoAuth): return "NoAuth"
        case Int(kDNSServiceErr_ServiceNotRunning): return "ServiceNotRunning"
        default: return "DNSServiceErrorType \(error)"
        }
    }
}
