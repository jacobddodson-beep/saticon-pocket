import Foundation
import Network
import Darwin

/// Sends live 8-byte `[0xCAFE, op, arg0, arg1]` UDP packets directly to the Sony VRD-MC3
/// Phase 4 CDC-NCM Ethernet interface at `10.77.0.1:12346` (zero PC needed!).
final class VRDHardwareController: ObservableObject {
    @Published var usbEthernetConnected: Bool = false
    @Published var usbLocalIP: String = "—"
    @Published var internetAvailable: Bool = false
    @Published var lastCommandStatus: String = "Plug VRD-MC3 into USB-C & enter Direct Print"

    private let host = "10.77.0.1"
    private let port: UInt16 = 12346
    private var sockFd: Int32 = -1
    private var monitorTimer: Timer?
    private let pathMonitor = NWPathMonitor()
    private let netQueue = DispatchQueue(label: "com.saticon.vrd.netpoll", qos: .utility)

    init() {
        sockFd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self = self, self.internetAvailable != online else { return }
                self.internetAvailable = online
            }
        }
        pathMonitor.start(queue: netQueue)

        monitorTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refreshUsbEthernetStatus()
        }
        refreshUsbEthernetStatus()
    }

    deinit {
        monitorTimer?.invalidate()
        pathMonitor.cancel()
        if sockFd >= 0 { close(sockFd) }
    }

    /// Scans iOS network interfaces (`en*`) off the main thread to detect VRD-MC3's `10.77.0.x` USB-C NCM link.
    func refreshUsbEthernetStatus() {
        netQueue.async { [weak self] in
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
            defer { freeifaddrs(ifaddr) }

            var foundIP: String? = nil
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let p = cur {
                if let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
                    let ip = String(cString: buf)
                    if ip.hasPrefix("10.77.0.") {
                        foundIP = ip
                        break
                    }
                }
                cur = p.pointee.ifa_next
            }

            let connected = (foundIP != nil)
            let ipStr = foundIP ?? "—"
            DispatchQueue.main.async {
                guard let self = self else { return }
                // Only publish when link state actually changes — zero idle SwiftUI invalidations!
                if self.usbEthernetConnected != connected {
                    self.usbEthernetConnected = connected
                }
                if self.usbLocalIP != ipStr {
                    self.usbLocalIP = ipStr
                }
            }
        }
    }

    func sendRaw(op: UInt16, arg0: UInt16, arg1: UInt16, label: String) {
        guard sockFd >= 0 else { return }
        var words: [UInt16] = [UInt16(0xCAFE).littleEndian, op.littleEndian, arg0.littleEndian, arg1.littleEndian]
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)

        words.withUnsafeBytes { rawBuf in
            withUnsafePointer(to: &addr) { aPtr in
                aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    _ = sendto(sockFd, rawBuf.baseAddress, rawBuf.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        DispatchQueue.main.async {
            self.lastCommandStatus = label
        }
    }

    func setSAA(reg: UInt8, val: UInt8) {
        sendRaw(op: 1, arg0: UInt16(reg), arg1: UInt16(val),
                label: String(format: "SAA7115H Reg 0x%02X = 0x%02X", reg, val))
    }

    func setIMX(kbps: UInt16, reg15: UInt16 = 0x1527) {
        sendRaw(op: 3, arg0: kbps, arg1: reg15, label: "CS92288 IMX -> \(kbps) kbps")
    }

    func applyGoldMasterSilicon() {
        let regs: [(UInt8, UInt8)] = [
            (0x03, 0x70), (0x04, 0x90), (0x08, 0x60), (0x09, 0x40),
            (0x0A, 0x80), (0x0B, 0x40), (0x0C, 0x40), (0x0D, 0x00),
            (0x0E, 0x82), (0x10, 0x06)
        ]
        DispatchQueue.global(qos: .userInitiated).async {
            for (r, v) in regs {
                self.setSAA(reg: r, val: v)
                usleep(10_000)
            }
            self.setIMX(kbps: 22000, reg15: 0x1527)
        }
    }
}
