//
//  NetworkScanner.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-06-01.
//


//
//  NetworkScanner.swift
//  Jarvis
//

import Foundation
import Network

class NetworkScanner {

    // MARK: - Get local network info
    func getNetworkInfo() -> String {
        var info: [String] = []

        // Get local IP
        if let localIP = getLocalIP() {
            info.append("Local IP: \(localIP)")
        }

        // Get WiFi SSID via system profiler
        let task = Process()
        task.launchPath = "/usr/sbin/networksetup"
        task.arguments  = ["-getairportnetwork", "en0"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.launch()
        task.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? ""
        if output.contains(":") {
            let ssid = output.components(separatedBy: ": ").last?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"
            info.append("WiFi network: \(ssid)")
        }

        return info.joined(separator: ", ")
    }

    // MARK: - Scan devices on local network
    func scanDevices() async -> [String] {
        guard let localIP = getLocalIP() else { return ["Could not determine local IP"] }

        // Get subnet base e.g. 192.168.1
        let parts   = localIP.components(separatedBy: ".")
        guard parts.count == 4 else { return ["Invalid IP format"] }
        let subnet  = parts.prefix(3).joined(separator: ".")

        print("🔍 Scanning \(subnet).1-254...")

        var found: [String] = []
        await withTaskGroup(of: String?.self) { group in
            for i in 1...254 {
                let ip = "\(subnet).\(i)"
                group.addTask {
                    return await self.pingHost(ip) ? ip : nil
                }
            }
            for await result in group {
                if let ip = result { found.append(ip) }
            }
        }

        return found.sorted {
            let a = $0.components(separatedBy: ".").last.flatMap(Int.init) ?? 0
            let b = $1.components(separatedBy: ".").last.flatMap(Int.init) ?? 0
            return a < b
        }
    }

    // MARK: - Ping a host
    func pingHost(_ ip: String) async -> Bool {
        return await withCheckedContinuation { continuation in
            let task = Process()
            task.launchPath = "/sbin/ping"
            task.arguments  = ["-c", "1", "-W", "1", ip]
            task.standardOutput = Pipe()
            task.standardError  = Pipe()
            task.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus == 0)
            }
            do    { try task.run() }
            catch { continuation.resume(returning: false) }
        }
    }

    // MARK: - Scan common ports on a host
    func scanPorts(host: String, specificPort: Int = 0) async -> [Int] {
        let commonPorts = specificPort > 0 ? [specificPort] : [
            20, 21, 22, 23, 25, 53, 80, 110, 143,
            443, 445, 3306, 3389, 5432, 8080, 8443
        ]

        var openPorts: [Int] = []

        await withTaskGroup(of: Int?.self) { group in
            for port in commonPorts {
                group.addTask {
                    return await self.checkPort(host: host, port: port) ? port : nil
                }
            }
            for await result in group {
                if let port = result { openPorts.append(port) }
            }
        }

        return openPorts.sorted()
    }

    // MARK: - Check if a port is open
    func checkPort(host: String, port: Int) async -> Bool {
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: UInt16(port))!,
                using: .tcp
            )
            var resumed = false
            connection.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed, .cancelled:
                    resumed = true
                    continuation.resume(returning: false)
                default: break
                }
            }
            connection.start(queue: .global())
            // Timeout after 1s
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                guard !resumed else { return }
                resumed = true
                connection.cancel()
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Speed test (ping to Google)
    func speedTest() async -> String {
        let start = Date()
        let alive = await pingHost("8.8.8.8")
        let ms    = Date().timeIntervalSince(start) * 1000

        if alive {
            let quality = ms < 20  ? "excellent" :
                          ms < 50  ? "good" :
                          ms < 100 ? "fair" : "poor"
            return String(format: "Latency: %.0fms (%@)", ms, quality)
        }
        return "Could not reach internet"
    }

    // MARK: - Get local IP
    func getLocalIP() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr = ifaddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let addr  = current.pointee.ifa_addr.pointee
            if addr.sa_family == UInt8(AF_INET),
               flags & IFF_LOOPBACK == 0 {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(current.pointee.ifa_addr, socklen_t(addr.sa_len),
                            &hostname, socklen_t(hostname.count),
                            nil, 0, NI_NUMERICHOST)
                address = String(cString: hostname)
            }
            ptr = current.pointee.ifa_next
        }
        return address
    }
}