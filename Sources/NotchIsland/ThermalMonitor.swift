import AppKit
import Combine
import Darwin
import Foundation
import IOKit

// MARK: - Thermal Domain Models

enum ThermalLevel: String, Sendable, Equatable {
    case cool = "清凉"
    case warm = "温热"
    case hot = "偏高"
    case critical = "过热"

    static func from(celsius: Double?, systemState: ProcessInfo.ThermalState) -> ThermalLevel {
        if systemState == .critical {
            return .critical
        }
        if let c = celsius {
            if c >= 88 { return .critical }
            if c >= 72 { return .hot }
            if c >= 55 { return .warm }
            return .cool
        }
        switch systemState {
        case .nominal: return .cool
        case .fair: return .warm
        case .serious: return .hot
        case .critical: return .critical
        @unknown default: return .cool
        }
    }
}

enum ThermalZoneKind: String, CaseIterable, Identifiable, Sendable, Equatable {
    case cpu
    case gpu
    case soc
    case ssd
    case battery
    case chassis

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU 核心"
        case .gpu: return "GPU 核心"
        case .soc: return "SoC / NPU"
        case .ssd: return "SSD 硬盘"
        case .battery: return "电池"
        case .chassis: return "机身 / 掌托"
        }
    }

    var shortTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .soc: return "SoC"
        case .ssd: return "SSD"
        case .battery: return "电池"
        case .chassis: return "机身"
        }
    }

    var iconName: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "square.3.layers.3d"
        case .soc: return "memorychip"
        case .ssd: return "internaldrive"
        case .battery: return "battery.75"
        case .chassis: return "laptopcomputer"
        }
    }

    /// Reference upper bound (°C) used to normalize each zone's visual heat bar
    var scaleCeilingCelsius: Double {
        switch self {
        case .cpu, .gpu, .soc: return 100.0
        case .ssd: return 75.0
        case .battery: return 50.0
        case .chassis: return 50.0
        }
    }

    /// Reference lower bound (°C) for each zone's visual heat bar
    var scaleFloorCelsius: Double {
        switch self {
        case .cpu, .gpu, .soc: return 25.0
        case .ssd: return 20.0
        case .battery: return 15.0
        case .chassis: return 15.0
        }
    }

    func heatLevel(for celsius: Double) -> ThermalLevel {
        switch self {
        case .cpu, .gpu, .soc:
            if celsius >= 88 { return .critical }
            if celsius >= 72 { return .hot }
            if celsius >= 55 { return .warm }
            return .cool
        case .ssd:
            if celsius >= 65 { return .critical }
            if celsius >= 55 { return .hot }
            if celsius >= 45 { return .warm }
            return .cool
        case .battery:
            if celsius >= 43 { return .critical }
            if celsius >= 38 { return .hot }
            if celsius >= 33 { return .warm }
            return .cool
        case .chassis:
            if celsius >= 42 { return .critical }
            if celsius >= 37 { return .hot }
            if celsius >= 32 { return .warm }
            return .cool
        }
    }
}

struct ThermalZoneReading: Identifiable, Sendable, Equatable {
    let kind: ThermalZoneKind
    let averageCelsius: Double
    let peakCelsius: Double
    let sensorCount: Int

    var id: ThermalZoneKind { kind }

    var normalizedRatio: Double {
        let span = max(1.0, kind.scaleCeilingCelsius - kind.scaleFloorCelsius)
        return min(max((averageCelsius - kind.scaleFloorCelsius) / span, 0.05), 1.0)
    }

    var level: ThermalLevel {
        kind.heatLevel(for: averageCelsius)
    }
}

struct FanReading: Identifiable, Sendable, Equatable {
    let index: Int
    let currentRPM: Int
    let minRPM: Int
    let maxRPM: Int

    var id: Int { index }

    var name: String {
        index == 0 ? "风扇 1" : "风扇 \(index + 1)"
    }

    var speedRatio: Double {
        guard maxRPM > 0 else { return 0 }
        if currentRPM <= 0 { return 0 }
        return min(max(Double(currentRPM) / Double(maxRPM), 0.02), 1.0)
    }

    var speedPercent: Int {
        Int((speedRatio * 100.0).rounded())
    }
}

struct ThermalSensorDetail: Identifiable, Sendable, Equatable {
    let id: String
    let label: String
    let zone: ThermalZoneKind
    let celsius: Double
}

struct ThermalSnapshot: Sendable, Equatable {
    let primaryCelsius: Double?
    let peakCelsius: Double?
    let zones: [ThermalZoneReading]
    let fans: [FanReading]
    let detailedSensors: [ThermalSensorDetail]
    let systemThermalState: ProcessInfo.ThermalState
    let sourceLabel: String
    let timestamp: Date

    var level: ThermalLevel {
        ThermalLevel.from(celsius: primaryCelsius, systemState: systemThermalState)
    }

    var systemStateLabel: String {
        switch systemThermalState {
        case .nominal: return "正常"
        case .fair: return "轻度温升"
        case .serious: return "热节流警告"
        case .critical: return "严重过热"
        @unknown default: return "正常"
        }
    }

    var hasHardwareReadings: Bool {
        primaryCelsius != nil || !zones.isEmpty
    }

    var gaugeRatio: Double {
        guard let c = primaryCelsius else { return 0 }
        return min(max((c - 20.0) / 80.0, 0.04), 1.0)
    }

    static let empty = ThermalSnapshot(
        primaryCelsius: nil,
        peakCelsius: nil,
        zones: [],
        fans: [],
        detailedSensors: [],
        systemThermalState: ProcessInfo.processInfo.thermalState,
        sourceLabel: "检测中",
        timestamp: Date()
    )
}

// MARK: - Low-Level Hardware Sensor Engine (AppleSMC + IOHID Fallback, Zero Root)

private struct SMCVers {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimit {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCVers()
    var pLimitData = SMCPLimit()
    var keyInfo = SMCKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )
}

private struct CachedSMCTempKey {
    let keyCode: UInt32
    let keyName: String
    let dataSize: UInt32
    let dataType: UInt32
    let zone: ThermalZoneKind
    let label: String
}

private struct CachedSMCFanKeys {
    let index: Int
    let actual: (key: UInt32, size: UInt32, type: UInt32)
    let min: (key: UInt32, size: UInt32, type: UInt32)?
    let max: (key: UInt32, size: UInt32, type: UInt32)?
}

/// Thread-safe hardware thermal reader using AppleSMC as primary (cached key table for <1ms polls)
/// and IOHIDEventSystemClient as secondary/fallback for Apple Silicon HID sensors.
private final class ThermalHardwareReader: @unchecked Sendable {
    private let lock = NSLock()
    private var smcConn: io_connect_t = 0
    private var smcInitialized = false
    private var smcTempKeys: [CachedSMCTempKey] = []
    private var smcFans: [CachedSMCFanKeys] = []

    // Dynamic IOHID symbols (resolved once)
    private typealias HIDCreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias HIDSetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias HIDCopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias HIDCopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias HIDCopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias HIDGetFloatFn = @convention(c) (CFTypeRef, UInt32) -> Double

    private var hidLoaded = false
    private var hidHandle: UnsafeMutableRawPointer?
    private var hidCreate: HIDCreateFn?
    private var hidSetMatching: HIDSetMatchingFn?
    private var hidCopyServices: HIDCopyServicesFn?
    private var hidCopyProperty: HIDCopyPropertyFn?
    private var hidCopyEvent: HIDCopyEventFn?
    private var hidGetFloat: HIDGetFloatFn?

    private static let typeFlt = fourCC("flt ")
    private static let typeSp78 = fourCC("sp78")
    private static let typeFpe2 = fourCC("fpe2")
    private static let typeUi8 = fourCC("ui8 ")
    private static let typeUi16 = fourCC("ui16")

    deinit {
        if smcConn != 0 {
            IOServiceClose(smcConn)
            smcConn = 0
        }
        if let handle = hidHandle {
            dlclose(handle)
            hidHandle = nil
        }
    }

    func readSnapshot() -> ThermalSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let systemState = ProcessInfo.processInfo.thermalState
        var readingsByZone: [ThermalZoneKind: [Double]] = [:]
        var detailList: [ThermalSensorDetail] = []
        var fanList: [FanReading] = []
        var usedSMC = false
        var usedHID = false

        // 1. Primary: AppleSMC (works on Apple Silicon M1-M5 and Intel Macs)
        ensureSMCInitializedLocked()
        if smcConn != 0, !smcTempKeys.isEmpty {
            for item in smcTempKeys {
                if let temp = readSMCTemperatureLocked(
                    key: item.keyCode,
                    dataSize: item.dataSize,
                    dataType: item.dataType
                ), temp >= 5.0 && temp <= 125.0 {
                    readingsByZone[item.zone, default: []].append(temp)
                    detailList.append(
                        ThermalSensorDetail(
                            id: "smc:\(item.keyName)",
                            label: item.label,
                            zone: item.zone,
                            celsius: temp
                        )
                    )
                    usedSMC = true
                }
            }
            for fan in smcFans {
                if let actual = readSMCFanRPMLocked(key: fan.actual.key, dataSize: fan.actual.size, dataType: fan.actual.type) {
                    let minRPM = fan.min.flatMap { readSMCFanRPMLocked(key: $0.key, dataSize: $0.size, dataType: $0.type) } ?? 0
                    let maxRPM = fan.max.flatMap { readSMCFanRPMLocked(key: $0.key, dataSize: $0.size, dataType: $0.type) } ?? max(actual, 6000)
                    fanList.append(
                        FanReading(
                            index: fan.index,
                            currentRPM: max(0, actual),
                            minRPM: max(0, minRPM),
                            maxRPM: max(maxRPM, actual)
                        )
                    )
                }
            }
        }

        // 2. Fallback / Supplement: IOHIDEventSystemClient (fills missing zones such as NAND/Battery/PMU die)
        let missingCriticalZones = readingsByZone[.cpu] == nil || readingsByZone[.ssd] == nil || readingsByZone[.battery] == nil
        if !usedSMC || missingCriticalZones {
            let hidSensors = readIOHIDSensorsLocked()
            for (name, zone, temp) in hidSensors {
                // If SMC already provided this zone, don't mix scales; only supplement missing zones
                if usedSMC && readingsByZone[zone] != nil {
                    continue
                }
                readingsByZone[zone, default: []].append(temp)
                detailList.append(
                    ThermalSensorDetail(
                        id: "hid:\(name)-\(detailList.count)",
                        label: name,
                        zone: zone,
                        celsius: temp
                    )
                )
                usedHID = true
            }
        }

        // Build ordered zone summaries
        var zones: [ThermalZoneReading] = []
        for kind in ThermalZoneKind.allCases {
            guard let values = readingsByZone[kind], !values.isEmpty else { continue }
            let avg = values.reduce(0, +) / Double(values.count)
            let peak = values.max() ?? avg
            zones.append(
                ThermalZoneReading(
                    kind: kind,
                    averageCelsius: avg,
                    peakCelsius: peak,
                    sensorCount: values.count
                )
            )
        }

        // Primary temperature: prefer CPU die average, else SoC, else GPU, else hottest zone
        let primaryZone = zones.first(where: { $0.kind == .cpu })
            ?? zones.first(where: { $0.kind == .soc })
            ?? zones.first(where: { $0.kind == .gpu })
            ?? zones.first

        let primaryCelsius = primaryZone?.averageCelsius
        let peakCelsius = primaryZone?.peakCelsius ?? zones.map(\.peakCelsius).max()

        // Deduplicate & curate top detailed sensors (hottest per zone, capped cleanly)
        let sortedDetails = curateDetailedSensors(detailList)

        let sourceLabel: String
        if usedSMC && usedHID {
            sourceLabel = "SMC + HID"
        } else if usedSMC {
            sourceLabel = "AppleSMC"
        } else if usedHID {
            sourceLabel = "IOHID"
        } else {
            sourceLabel = "系统热状态"
        }

        return ThermalSnapshot(
            primaryCelsius: primaryCelsius,
            peakCelsius: peakCelsius,
            zones: zones,
            fans: fanList,
            detailedSensors: sortedDetails,
            systemThermalState: systemState,
            sourceLabel: sourceLabel,
            timestamp: Date()
        )
    }

    private func curateDetailedSensors(_ raw: [ThermalSensorDetail]) -> [ThermalSensorDetail] {
        // Keep up to 4 hottest sensors per zone so the detail list stays informative and readable
        var result: [ThermalSensorDetail] = []
        for zone in ThermalZoneKind.allCases {
            let zoneItems = raw
                .filter { $0.zone == zone }
                .sorted { $0.celsius > $1.celsius }
            let limit = (zone == .cpu || zone == .gpu) ? 4 : 2
            result.append(contentsOf: zoneItems.prefix(limit))
        }
        return result
    }

    // MARK: - AppleSMC Discovery & Reading

    private func ensureSMCInitializedLocked() {
        guard !smcInitialized else { return }
        smcInitialized = true

        guard MemoryLayout<SMCParamStruct>.stride == 80 else { return }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return }
        smcConn = conn

        discoverSMCKeysLocked()
    }

    private func smcCallLocked(_ input: inout SMCParamStruct) -> SMCParamStruct? {
        guard smcConn != 0 else { return nil }
        var output = SMCParamStruct()
        var outSize = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(
            smcConn,
            2,
            &input,
            MemoryLayout<SMCParamStruct>.stride,
            &output,
            &outSize
        )
        guard kr == KERN_SUCCESS, output.result == 0 else { return nil }
        return output
    }

    private func getSMCKeyInfoLocked(key: UInt32) -> (size: UInt32, type: UInt32)? {
        var inp = SMCParamStruct()
        inp.key = key
        inp.data8 = 9 // kSMCGetKeyInfo
        guard let out = smcCallLocked(&inp), out.keyInfo.dataSize > 0 else { return nil }
        return (out.keyInfo.dataSize, out.keyInfo.dataType)
    }

    private func readSMCBytesLocked(key: UInt32, dataSize: UInt32) -> [UInt8]? {
        var inp = SMCParamStruct()
        inp.key = key
        inp.keyInfo.dataSize = dataSize
        inp.data8 = 5 // kSMCReadKey
        guard let out = smcCallLocked(&inp) else { return nil }
        let count = min(Int(dataSize), 32)
        var bytes = [UInt8](repeating: 0, count: count)
        withUnsafeBytes(of: out.bytes) { raw in
            for i in 0..<count {
                bytes[i] = raw[i]
            }
        }
        return bytes
    }

    private func discoverSMCKeysLocked() {
        // 1. Read total SMC key count via "#KEY"
        let keyCountCode = Self.fourCC("#KEY")
        guard let countInfo = getSMCKeyInfoLocked(key: keyCountCode),
              let countBytes = readSMCBytesLocked(key: keyCountCode, dataSize: countInfo.size),
              countBytes.count >= 4 else {
            discoverFallbackStaticSMCKeysLocked()
            return
        }

        let totalKeys = (UInt32(countBytes[0]) << 24)
            | (UInt32(countBytes[1]) << 16)
            | (UInt32(countBytes[2]) << 8)
            | UInt32(countBytes[3])

        let scanLimit = min(totalKeys, 4096)
        var discoveredTemps: [CachedSMCTempKey] = []

        for idx in 0..<scanLimit {
            var kIn = SMCParamStruct()
            kIn.data8 = 8 // kSMCGetKeyFromIndex
            kIn.data32 = idx
            guard let kOut = smcCallLocked(&kIn) else { continue }
            let keyName = Self.stringFromFourCC(kOut.key)
            guard keyName.hasPrefix("T"),
                  let classified = Self.classifySMCTemperatureKey(keyName) else {
                continue
            }
            guard let info = getSMCKeyInfoLocked(key: kOut.key),
                  info.type == Self.typeFlt || info.type == Self.typeSp78 else {
                continue
            }
            // Validate once during discovery so dead/unpopulated keys aren't polled repeatedly
            if let initial = readSMCTemperatureLocked(key: kOut.key, dataSize: info.size, dataType: info.type),
               initial >= 5.0 && initial <= 125.0 {
                discoveredTemps.append(
                    CachedSMCTempKey(
                        keyCode: kOut.key,
                        keyName: keyName,
                        dataSize: info.size,
                        dataType: info.type,
                        zone: classified.zone,
                        label: classified.label
                    )
                )
            }
        }

        smcTempKeys = discoveredTemps

        // 2. Discover fans via FNum + F{i}Ac / F{i}Mn / F{i}Mx
        discoverFansLocked()
    }

    private func discoverFallbackStaticSMCKeysLocked() {
        let candidates = [
            "TC0P", "TC0D", "TC0E", "TC0F", "TC0H", "TC0C", "TC1C",
            "Tp00", "Tp01", "Tp04", "Tp05", "Tp09", "Tp0C", "Tp0D", "Tp0G", "Tp0O", "Tp0R",
            "Te04", "Te05", "Te08", "Te0C",
            "Tg04", "Tg05", "Tg0C", "Tg0D", "Tg0G", "TG0P", "TG0D", "TGDD",
            "TH0A", "TH0B", "TH0x", "TB0T", "TB1T", "TB2T", "Ts0P", "Ts1P", "TA0P", "TAOL"
        ]
        for keyName in candidates {
            guard let classified = Self.classifySMCTemperatureKey(keyName) else { continue }
            let code = Self.fourCC(keyName)
            guard let info = getSMCKeyInfoLocked(key: code),
                  info.type == Self.typeFlt || info.type == Self.typeSp78 else {
                continue
            }
            if let initial = readSMCTemperatureLocked(key: code, dataSize: info.size, dataType: info.type),
               initial >= 5.0 && initial <= 125.0 {
                smcTempKeys.append(
                    CachedSMCTempKey(
                        keyCode: code,
                        keyName: keyName,
                        dataSize: info.size,
                        dataType: info.type,
                        zone: classified.zone,
                        label: classified.label
                    )
                )
            }
        }
        discoverFansLocked()
    }

    private func discoverFansLocked() {
        let fNumCode = Self.fourCC("FNum")
        guard let info = getSMCKeyInfoLocked(key: fNumCode),
              let bytes = readSMCBytesLocked(key: fNumCode, dataSize: info.size),
              let firstByte = bytes.first else {
            return
        }
        let fanCount = min(Int(firstByte), 4)
        guard fanCount > 0 else { return }

        var fans: [CachedSMCFanKeys] = []
        for i in 0..<fanCount {
            let acCode = Self.fourCC("F\(i)Ac")
            guard let acInfo = getSMCKeyInfoLocked(key: acCode) else { continue }
            let mnCode = Self.fourCC("F\(i)Mn")
            let mxCode = Self.fourCC("F\(i)Mx")
            let mnInfo = getSMCKeyInfoLocked(key: mnCode)
            let mxInfo = getSMCKeyInfoLocked(key: mxCode)
            fans.append(
                CachedSMCFanKeys(
                    index: i,
                    actual: (acCode, acInfo.size, acInfo.type),
                    min: mnInfo.map { (mnCode, $0.size, $0.type) },
                    max: mxInfo.map { (mxCode, $0.size, $0.type) }
                )
            )
        }
        smcFans = fans
    }

    private func readSMCTemperatureLocked(key: UInt32, dataSize: UInt32, dataType: UInt32) -> Double? {
        guard let b = readSMCBytesLocked(key: key, dataSize: dataSize) else { return nil }
        if dataType == Self.typeFlt, b.count >= 4 {
            let leBits = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            let leVal = Double(Float(bitPattern: leBits))
            if leVal.isFinite && leVal >= -20 && leVal <= 150 {
                return leVal
            }
            let beBits = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            let beVal = Double(Float(bitPattern: beBits))
            return beVal.isFinite ? beVal : nil
        } else if dataType == Self.typeSp78, b.count >= 2 {
            let raw = Int16(bitPattern: (UInt16(b[0]) << 8) | UInt16(b[1]))
            return Double(raw) / 256.0
        }
        return nil
    }

    private func readSMCFanRPMLocked(key: UInt32, dataSize: UInt32, dataType: UInt32) -> Int? {
        guard let b = readSMCBytesLocked(key: key, dataSize: dataSize) else { return nil }
        if dataType == Self.typeFlt, b.count >= 4 {
            let leBits = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            let leVal = Double(Float(bitPattern: leBits))
            if leVal.isFinite && leVal >= 0 && leVal <= 20_000 {
                return Int(leVal.rounded())
            }
            let beBits = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            let beVal = Double(Float(bitPattern: beBits))
            if beVal.isFinite && beVal >= 0 && beVal <= 20_000 {
                return Int(beVal.rounded())
            }
            return nil
        } else if dataType == Self.typeFpe2, b.count >= 2 {
            let raw = (UInt16(b[0]) << 8) | UInt16(b[1])
            return Int(Double(raw) / 4.0)
        } else if dataType == Self.typeUi16, b.count >= 2 {
            return Int((UInt16(b[0]) << 8) | UInt16(b[1]))
        }
        return nil
    }

    private static func classifySMCTemperatureKey(_ key: String) -> (zone: ThermalZoneKind, label: String)? {
        guard key.count == 4 else { return nil }
        let chars = Array(key)
        let c1 = chars[1]
        let c2 = chars[2]
        let c3 = chars[3]

        // 1. CPU Cores (Apple Silicon Tp**/Te**/Tc** & Intel TC**)
        if c1 == "p" && (c2.isNumber) {
            return (.cpu, "CPU 性能核 (\(key))")
        }
        if c1 == "e" && (c2.isNumber) {
            return (.cpu, "CPU 能效核 (\(key))")
        }
        if c1 == "c" && c2 == "0" {
            return (.cpu, "CPU 核心 (\(key))")
        }
        if c1 == "C" && (c2 == "0" || c2 == "1" || c2 == "2" || c2 == "3" || c2 == "X" || c2 == "S") {
            let desc: String
            switch key {
            case "TC0P": desc = "CPU 封装"
            case "TC0D": desc = "CPU 芯片"
            case "TC0E", "TC0F": desc = "CPU 晶粒"
            case "TC0H": desc = "CPU 散热片"
            default: desc = "CPU (\(key))"
            }
            return (.cpu, desc)
        }

        // 2. GPU Cores (Apple Silicon Tg** & Intel TG**)
        if c1 == "g" && (c2.isNumber) {
            return (.gpu, "GPU 核心 (\(key))")
        }
        if c1 == "G" && (c2 == "0" || c2 == "1" || c2 == "D") {
            return (.gpu, "GPU (\(key))")
        }

        // 3. SoC / ANE (Apple Silicon Ts0* excluding Ts0P/Ts0S, and Ta0* ANE)
        if c1 == "s" && c2 == "0" && c3 != "P" && c3 != "S" {
            return (.soc, "SoC 芯片 (\(key))")
        }
        if c1 == "a" && c2 == "0" {
            return (.soc, "神经网络引擎 (\(key))")
        }

        // 4. SSD / NAND Storage (TH0A, TH0B, TH0x, TH0a, TH0b, TH0c, TH1A...)
        if c1 == "H" && (c2 == "0" || c2 == "1") {
            return (.ssd, "SSD 存储 (\(key))")
        }

        // 5. Battery (TB0T, TB1T, TB2T)
        if c1 == "B" && c3 == "T" {
            let idx = c2.isNumber ? " #\(c2)" : ""
            return (.battery, "电池电芯\(idx)")
        }

        // 6. Chassis / Palm Rest / Airflow
        if key == "Ts0P" || key == "Ts1P" || key == "TsOP" {
            return (.chassis, "掌托表面 (\(key))")
        }
        if key == "TA0P" || key == "TAOL" {
            return (.chassis, "进风口环境")
        }
        if key == "TaLC" || key == "TaRC" || key == "TaLR" || key == "TaLW" {
            return (.chassis, "机身气流 (\(key))")
        }

        return nil
    }

    // MARK: - IOHIDEventSystemClient Fallback (Apple Silicon HID Thermal Sensors)

    private func loadHIDSymbolsIfNeededLocked() {
        guard !hidLoaded else { return }
        hidLoaded = true
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            return
        }
        hidHandle = handle
        if let sym = dlsym(handle, "IOHIDEventSystemClientCreate") {
            hidCreate = unsafeBitCast(sym, to: HIDCreateFn.self)
        }
        if let sym = dlsym(handle, "IOHIDEventSystemClientSetMatching") {
            hidSetMatching = unsafeBitCast(sym, to: HIDSetMatchingFn.self)
        }
        if let sym = dlsym(handle, "IOHIDEventSystemClientCopyServices") {
            hidCopyServices = unsafeBitCast(sym, to: HIDCopyServicesFn.self)
        }
        if let sym = dlsym(handle, "IOHIDServiceClientCopyProperty") {
            hidCopyProperty = unsafeBitCast(sym, to: HIDCopyPropertyFn.self)
        }
        if let sym = dlsym(handle, "IOHIDServiceClientCopyEvent") {
            hidCopyEvent = unsafeBitCast(sym, to: HIDCopyEventFn.self)
        }
        if let sym = dlsym(handle, "IOHIDEventGetFloatValue") {
            hidGetFloat = unsafeBitCast(sym, to: HIDGetFloatFn.self)
        }
    }

    private func readIOHIDSensorsLocked() -> [(name: String, zone: ThermalZoneKind, celsius: Double)] {
        loadHIDSymbolsIfNeededLocked()
        guard let create = hidCreate,
              let setMatching = hidSetMatching,
              let copyServices = hidCopyServices,
              let copyProperty = hidCopyProperty,
              let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloat,
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else {
            return []
        }

        let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
        setMatching(client, matching as CFDictionary)

        guard let cfArray = copyServices(client)?.takeRetainedValue() else {
            return []
        }
        let count = CFArrayGetCount(cfArray)
        guard count > 0 else { return [] }

        var output: [(String, ThermalZoneKind, Double)] = []
        for idx in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(cfArray, idx) else { continue }
            let service = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()
            let name = (copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            guard !name.isEmpty,
                  let event = copyEvent(service, 15, 0, 0)?.takeRetainedValue() else {
                continue
            }
            let celsius = getFloat(event, 15 << 16)
            guard celsius.isFinite && celsius >= 5.0 && celsius <= 125.0 else { continue }
            if let zone = Self.classifyHIDSensorName(name) {
                output.append((name, zone, celsius))
            }
        }
        return output
    }

    private static func classifyHIDSensorName(_ rawName: String) -> ThermalZoneKind? {
        let lower = rawName.lowercased()
        if lower.contains("nand") || lower.contains("ssd") {
            return .ssd
        }
        if lower.contains("battery") || lower.contains("gas gauge") {
            return .battery
        }
        if lower.contains("pmu2 tdie") || lower.contains("gpu") {
            return .gpu
        }
        if lower.contains("pmu tdie") || lower.contains("soc") || lower.contains("eacc") || lower.contains("pacc") {
            return .cpu
        }
        if lower.contains("tdev") || lower.contains("palm") || lower.contains("enclosure") {
            return .chassis
        }
        return nil
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func stringFromFourCC(_ v: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}

// MARK: - Observable Thermal Monitor (Active-Only Polling for Zero Idle Drain)

@MainActor
final class ThermalMonitor: ObservableObject {
    @Published private(set) var snapshot: ThermalSnapshot = .empty
    @Published private(set) var history: [Double] = []
    @Published private(set) var isRefreshing: Bool = false
    @Published var useFahrenheit: Bool {
        didSet {
            UserDefaults.standard.set(useFahrenheit, forKey: unitPrefKey)
        }
    }

    private let unitPrefKey = "com.dwh.NotchIsland.thermalUseFahrenheit"
    private let reader = ThermalHardwareReader()
    private let maxHistoryPoints = 24
    private var timer: Timer?
    private var isFastPolling = false
    private var isSampling = false

    init() {
        self.useFahrenheit = UserDefaults.standard.bool(forKey: unitPrefKey)
        refresh()
    }

    func setActive(_ active: Bool) {
        guard active != isFastPolling || timer == nil else { return }
        isFastPolling = active
        timer?.invalidate()
        timer = nil

        if active {
            refresh()
            let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
            t.tolerance = 0.25
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func stop() {
        isFastPolling = false
        timer?.invalidate()
        timer = nil
    }

    func toggleUnit() {
        useFahrenheit.toggle()
    }

    func refresh() {
        guard !isSampling else { return }
        isSampling = true
        isRefreshing = true
        let readerRef = reader

        Task.detached(priority: .utility) {
            let nextSnapshot = readerRef.readSnapshot()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.snapshot = nextSnapshot
                if let primary = nextSnapshot.primaryCelsius {
                    self.history.append(primary)
                    if self.history.count > self.maxHistoryPoints {
                        self.history.removeFirst(self.history.count - self.maxHistoryPoints)
                    }
                }
                self.isSampling = false
                self.isRefreshing = false
            }
        }
    }

    // MARK: - Formatting Helpers

    var unitSymbol: String {
        useFahrenheit ? "°F" : "°C"
    }

    func displayValue(forCelsius celsius: Double) -> Double {
        useFahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius
    }

    func formatTemp(_ celsius: Double?, decimals: Int = 0) -> String {
        guard let celsius else { return "--" }
        let val = displayValue(forCelsius: celsius)
        if decimals > 0 {
            return String(format: "%.\(decimals)f%@", val, unitSymbol)
        }
        return "\(Int(val.rounded()))\(unitSymbol)"
    }

    func formatCompactTemp(_ celsius: Double?) -> String {
        guard let celsius else { return "--" }
        let val = displayValue(forCelsius: celsius)
        return "\(Int(val.rounded()))°"
    }

    static func formatRPM(_ rpm: Int) -> String {
        if rpm <= 0 { return "0 RPM" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let num = formatter.string(from: NSNumber(value: rpm)) ?? "\(rpm)"
        return "\(num) RPM"
    }
}
