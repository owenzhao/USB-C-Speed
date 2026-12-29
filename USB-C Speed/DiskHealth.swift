//
//  DiskHealth.swift
//  USB-C Speed
//
//  通过 IORegistry 找到挂在 USB / 雷雳设备上的物理整盘，
//  再调用 App 内置的 smartctl（JSON 输出）读取健康状态和 SSD 磨损。
//

import Foundation
import IOKit

// MARK: - 模型

enum DriveHealthStatus: Equatable, Sendable {
  case passed
  case failed
  case unavailable
}

/// 一块物理磁盘的健康信息。只保存 smartctl 实际报告或系统能确定的字段；
/// 读不到的字段保持 nil，界面上不会用 0 冒充。
struct DriveInfo: Identifiable, Equatable, Sendable {
  let bsdName: String
  let model: String?
  let capacityBytes: Int64?
  let isSolidState: Bool
  let health: DriveHealthStatus
  let wearUsedPercent: Int?
  let availableSparePercent: Int?
  let spareThresholdPercent: Int?
  let temperatureCelsius: Int?
  let powerOnHours: Int64?
  let powerCycles: Int?
  let unsafeShutdowns: Int?
  let mediaErrors: Int?
  let dataWrittenBytes: UInt64?
  let reallocatedSectors: String?
  let pendingSectors: String?
  let uncorrectableSectors: String?
  let protocolName: String?
  let usbLocationID: UInt64?
  let thunderboltSwitchUIDs: [UInt64]

  var id: String { bsdName }
}

// MARK: - 采集

enum DiskHealthCollector {
  /// 整盘节点向父链查找时最多走多少层，避免异常 IORegistry 造成死循环。
  private static let maxParentDepth = 40
  /// 单块盘的读取上限。smartctl 正常会在一秒左右返回；超时就放弃，不卡住界面。
  private static let smartctlTimeout: TimeInterval = 12

  /// 只使用 App 包内的 smartctl，不查找 PATH 或 Homebrew。
  static func bundledSmartctlURL() -> URL? {
    Bundle.main.url(forResource: "smartctl", withExtension: nil, subdirectory: "smartmontools")
  }

  /// 采集当前所有可映射到 USB / 雷雳设备的物理整盘。
  /// `executable` 为空表示 App 内没有找到内置的 smartctl，此时只给出“不可用”。
  static func collect(executable: URL?) -> [DriveInfo] {
    let disks = physicalDisks()
    guard !disks.isEmpty else { return [] }

    return disks.map { disk in
      guard let executable,
            let result = run(
              executable: executable,
              arguments: ["-j", "-a", "/dev/\(disk.bsdName)"],
              timeout: smartctlTimeout
            ) else {
        return DriveInfo.unavailable(from: disk)
      }
      return parse(smartctlJSON: result.output, registry: disk)
    }
  }

  /// 枚举物理整盘：IOMedia 的 Whole 为 1、BSD 名是 diskN、直接父节点是 IOBlockStorageDriver，
  /// 且能沿着父链找到 USB 主机设备或雷雳交换机。这样会排除 APFS 合成盘、磁盘映像和内置盘。
  static func physicalDisks() -> [RegistryDisk] {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(
      kIOMainPortDefault,
      IOServiceMatching("IOMedia"),
      &iterator
    ) == KERN_SUCCESS else {
      return []
    }
    defer { IOObjectRelease(iterator) }

    var disks: [RegistryDisk] = []
    var service = IOIteratorNext(iterator)
    while service != 0 {
      if let disk = registryDisk(from: service) {
        disks.append(disk)
      }
      IOObjectRelease(service)
      service = IOIteratorNext(iterator)
    }
    return disks
  }

  // MARK: smartctl JSON

  /// 解析 `smartctl -j -a` 的输出。smartctl 的退出码是位掩码（例如读取错误日志失败也会非零），
  /// 所以只看 JSON 里是否有有效的健康数据，不看退出码。
  static func parse(smartctlJSON data: Data, registry: RegistryDisk) -> DriveInfo {
    guard let report = try? JSONDecoder().decode(SmartctlReport.self, from: data) else {
      return DriveInfo.unavailable(from: registry)
    }

    let protocolName = report.device?.protocolName
    let isSolidState = solidState(report: report, registry: registry)
    let model = nonEmpty(report.modelName) ?? nonEmpty(registry.productName)
    let nvme = report.nvmeSmartHealthInformationLog

    let health: DriveHealthStatus
    if let passed = report.smartStatus?.passed {
      health = passed ? .passed : .failed
    } else {
      health = .unavailable
    }

    // 磨损只对 SSD 有意义：NVMe 使用控制器上报的已用寿命百分比。
    let wearUsed = isSolidState
      ? report.enduranceUsed?.currentPercent ?? nvme?.percentageUsed
      : nil

    var dataWrittenBytes: UInt64?
    if let units = nvme?.dataUnitsWritten {
      // NVMe 规范：1 data unit = 1000 × 512 字节。
      dataWrittenBytes = units.multipliedReportingOverflow(by: 512_000).partialValue
    }

    return DriveInfo(
      bsdName: registry.bsdName,
      model: model,
      capacityBytes: registry.sizeBytes ?? report.userCapacity?.bytes,
      isSolidState: isSolidState,
      health: health,
      wearUsedPercent: wearUsed,
      availableSparePercent: report.spareAvailable?.currentPercent ?? nvme?.availableSpare,
      spareThresholdPercent: report.spareAvailable?.thresholdPercent ?? nvme?.availableSpareThreshold,
      temperatureCelsius: report.temperature?.current ?? nvme?.temperature,
      powerOnHours: report.powerOnTime?.hours ?? nvme?.powerOnHours.map(Int64.init),
      powerCycles: report.powerCycleCount ?? nvme?.powerCycles,
      unsafeShutdowns: nvme?.unsafeShutdowns,
      mediaErrors: nvme?.mediaErrors,
      dataWrittenBytes: dataWrittenBytes,
      reallocatedSectors: ataRawValue(id: 5, report: report),
      pendingSectors: ataRawValue(id: 197, report: report),
      uncorrectableSectors: ataRawValue(id: 198, report: report),
      protocolName: nonEmpty(protocolName),
      usbLocationID: registry.usbLocationID,
      thunderboltSwitchUIDs: registry.thunderboltSwitchUIDs
    )
  }

  private static func solidState(report: SmartctlReport, registry: RegistryDisk) -> Bool {
    if report.device?.protocolName?.lowercased() == "nvme" {
      return true
    }
    // ATA 盘的 rotation_rate 为 0 表示固态；大于 0 是机械硬盘。
    if let rotationRate = report.rotationRate {
      return rotationRate == 0
    }
    if let mediumType = registry.mediumType?.lowercased() {
      return mediumType.contains("solid")
    }
    return false
  }

  private static func ataRawValue(id: Int, report: SmartctlReport) -> String? {
    guard let attribute = report.ataSmartAttributes?.table?.first(where: { $0.id == id }) else {
      return nil
    }
    return nonEmpty(attribute.raw?.string)
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  // MARK: IORegistry

  private static func registryDisk(from media: io_registry_entry_t) -> RegistryDisk? {
    guard numberProperty(media, "Whole")?.intValue == 1,
          let bsdName = stringProperty(media, "BSD Name"),
          isWholeDiskName(bsdName) else {
      return nil
    }

    // 只有直接挂在 IOBlockStorageDriver 下的 IOMedia 才是物理整盘，
    // APFS 合成盘和磁盘映像不满足这个条件（磁盘映像另外也找不到 USB / 雷雳宿主）。
    var directParent: io_registry_entry_t = 0
    guard IORegistryEntryGetParentEntry(media, kIOServicePlane, &directParent) == KERN_SUCCESS else {
      return nil
    }
    let parentClass = className(directParent)
    IOObjectRelease(directParent)
    guard parentClass == "IOBlockStorageDriver" else { return nil }

    var usbLocationID: UInt64?
    var thunderboltUIDs: [UInt64] = []
    var productName: String?
    var mediumType: String?

    var current = media
    IOObjectRetain(current)
    var depth = 0
    while depth < maxParentDepth {
      let name = className(current)

      if name == "IOUSBHostDevice", usbLocationID == nil,
         let locationID = numberProperty(current, "locationID")?.uint64Value {
        usbLocationID = locationID
      }

      if let path = stringProperty(current, "Thunderbolt Path"),
         let uid = thunderboltSwitchUID(path: path), !thunderboltUIDs.contains(uid) {
        thunderboltUIDs.append(uid)
      }

      if let characteristics = dictionaryProperty(current, "Device Characteristics") {
        if productName == nil {
          productName = nonEmpty(characteristics["Product Name"] as? String)
        }
        if mediumType == nil {
          mediumType = nonEmpty(characteristics["Medium Type"] as? String)
        }
      }

      var parent: io_registry_entry_t = 0
      guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
        break
      }
      IOObjectRelease(current)
      current = parent
      depth += 1
    }
    IOObjectRelease(current)

    guard usbLocationID != nil || !thunderboltUIDs.isEmpty else { return nil }

    return RegistryDisk(
      bsdName: bsdName,
      productName: productName,
      mediumType: mediumType,
      sizeBytes: numberProperty(media, "Size")?.int64Value,
      usbLocationID: usbLocationID,
      thunderboltSwitchUIDs: thunderboltUIDs
    )
  }

  /// 从 PCI 节点的 Thunderbolt Path 找到所属的雷雳交换机，读取它的 UID。
  private static func thunderboltSwitchUID(path: String) -> UInt64? {
    var current = IORegistryEntryFromPath(kIOMainPortDefault, path)
    guard current != 0 else { return nil }
    defer { IOObjectRelease(current) }

    var depth = 0
    while depth < 12 {
      if className(current).hasPrefix("IOThunderboltSwitch") {
        return numberProperty(current, "UID")?.uint64Value
      }
      var parent: io_registry_entry_t = 0
      guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
        return nil
      }
      IOObjectRelease(current)
      current = parent
      depth += 1
    }
    return nil
  }

  private static func isWholeDiskName(_ name: String) -> Bool {
    guard name.hasPrefix("disk") else { return false }
    let suffix = name.dropFirst(4)
    return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
  }

  private static func stringProperty(_ entry: io_registry_entry_t, _ key: String) -> String? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? String
  }

  private static func numberProperty(_ entry: io_registry_entry_t, _ key: String) -> NSNumber? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? NSNumber
  }

  private static func dictionaryProperty(_ entry: io_registry_entry_t, _ key: String) -> [String: Any]? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? [String: Any]
  }

  private static func className(_ entry: io_registry_entry_t) -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    IOObjectGetClass(entry, &buffer)
    return String(cString: buffer)
  }

  // MARK: 子进程

  private struct ProcessResult {
    let output: Data
  }

  /// 把标准输出重定向到临时文件而不是管道，避免输出较大时管道写满、父子互相等待。
  private static func run(executable: URL, arguments: [String], timeout: TimeInterval) -> ProcessResult? {
    let outputURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("usb-c-speed-smartctl-\(UUID().uuidString).json")
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else { return nil }
    defer { try? FileManager.default.removeItem(at: outputURL) }

    do {
      let handle = try FileHandle(forWritingTo: outputURL)
      defer { try? handle.close() }

      let process = Process()
      process.executableURL = executable
      process.arguments = arguments
      process.standardOutput = handle
      process.standardError = FileHandle.nullDevice
      process.standardInput = FileHandle.nullDevice

      let exited = DispatchSemaphore(value: 0)
      process.terminationHandler = { _ in exited.signal() }

      try process.run()
      if exited.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if exited.wait(timeout: .now() + 2) == .timedOut {
          kill(process.processIdentifier, SIGKILL)
          _ = exited.wait(timeout: .now() + 2)
        }
        return nil
      }
    } catch {
      return nil
    }

    guard let output = try? Data(contentsOf: outputURL) else { return nil }
    return ProcessResult(output: output)
  }
}

// MARK: - 整盘的系统信息

struct RegistryDisk: Equatable {
  let bsdName: String
  let productName: String?
  let mediumType: String?
  let sizeBytes: Int64?
  let usbLocationID: UInt64?
  let thunderboltSwitchUIDs: [UInt64]
}

extension DriveInfo {
  static func unavailable(from disk: RegistryDisk) -> DriveInfo {
    DriveInfo(
      bsdName: disk.bsdName,
      model: disk.productName,
      capacityBytes: disk.sizeBytes,
      isSolidState: (disk.mediumType ?? "").localizedCaseInsensitiveContains("solid"),
      health: .unavailable,
      wearUsedPercent: nil,
      availableSparePercent: nil,
      spareThresholdPercent: nil,
      temperatureCelsius: nil,
      powerOnHours: nil,
      powerCycles: nil,
      unsafeShutdowns: nil,
      mediaErrors: nil,
      dataWrittenBytes: nil,
      reallocatedSectors: nil,
      pendingSectors: nil,
      uncorrectableSectors: nil,
      protocolName: nil,
      usbLocationID: disk.usbLocationID,
      thunderboltSwitchUIDs: disk.thunderboltSwitchUIDs
    )
  }
}

// MARK: - 设备匹配

/// 把整盘挂到对应的 USB 设备节点：system_profiler 的 locationID 是十六进制字符串。
func diskDrives(forUSBDevice device: USBDevice, in drives: [DriveInfo]) -> [DriveInfo] {
  guard let locationID = device.locationID.flatMap(hexValue) else { return [] }
  return drives.filter { $0.usbLocationID == locationID }
}

/// 把整盘挂到对应的雷雳设备节点：system_profiler 的 switch_uid_key 与 IORegistry 的 UID 一致。
func diskDrives(forThunderboltDevice device: ThunderboltDevice, in drives: [DriveInfo]) -> [DriveInfo] {
  guard let uid = device.switchUidKey.flatMap(hexValue) else { return [] }
  return drives.filter { $0.thunderboltSwitchUIDs.contains(uid) }
}

private func hexValue(_ raw: String) -> UInt64? {
  var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  if text.hasPrefix("0x") || text.hasPrefix("0X") {
    text.removeFirst(2)
  }
  return UInt64(text, radix: 16)
}

// MARK: - smartctl JSON 字段

private struct SmartctlReport: Decodable {
  struct Message: Decodable {
    let string: String?
    let severity: String?
  }

  struct SmartctlInfo: Decodable {
    let messages: [Message]?
  }

  struct SmartStatus: Decodable {
    let passed: Bool?
  }

  struct EnduranceUsed: Decodable {
    let currentPercent: Int?

    enum CodingKeys: String, CodingKey {
      case currentPercent = "current_percent"
    }
  }

  struct SpareAvailable: Decodable {
    let currentPercent: Int?
    let thresholdPercent: Int?

    enum CodingKeys: String, CodingKey {
      case currentPercent = "current_percent"
      case thresholdPercent = "threshold_percent"
    }
  }

  struct Temperature: Decodable {
    let current: Int?
  }

  struct PowerOnTime: Decodable {
    let hours: Int64?
  }

  struct UserCapacity: Decodable {
    let bytes: Int64?
  }

  struct Device: Decodable {
    let protocolName: String?

    enum CodingKeys: String, CodingKey {
      case protocolName = "protocol"
    }
  }

  struct NVMELog: Decodable {
    let temperature: Int?
    let availableSpare: Int?
    let availableSpareThreshold: Int?
    let percentageUsed: Int?
    let dataUnitsWritten: UInt64?
    let powerCycles: Int?
    let powerOnHours: Int?
    let unsafeShutdowns: Int?
    let mediaErrors: Int?

    enum CodingKeys: String, CodingKey {
      case temperature
      case availableSpare = "available_spare"
      case availableSpareThreshold = "available_spare_threshold"
      case percentageUsed = "percentage_used"
      case dataUnitsWritten = "data_units_written"
      case powerCycles = "power_cycles"
      case powerOnHours = "power_on_hours"
      case unsafeShutdowns = "unsafe_shutdowns"
      case mediaErrors = "media_errors"
    }
  }

  struct AtaSmartAttributes: Decodable {
    let table: [AtaAttribute]?
  }

  struct AtaAttribute: Decodable {
    struct Raw: Decodable {
      let string: String?
    }

    let id: Int?
    let raw: Raw?
  }

  let smartctl: SmartctlInfo?
  let smartStatus: SmartStatus?
  let modelName: String?
  let device: Device?
  let rotationRate: Int?
  let enduranceUsed: EnduranceUsed?
  let spareAvailable: SpareAvailable?
  let temperature: Temperature?
  let powerOnTime: PowerOnTime?
  let powerCycleCount: Int?
  let userCapacity: UserCapacity?
  let nvmeSmartHealthInformationLog: NVMELog?
  let ataSmartAttributes: AtaSmartAttributes?

  enum CodingKeys: String, CodingKey {
    case smartctl
    case smartStatus = "smart_status"
    case modelName = "model_name"
    case device
    case rotationRate = "rotation_rate"
    case enduranceUsed = "endurance_used"
    case spareAvailable = "spare_available"
    case temperature
    case powerOnTime = "power_on_time"
    case powerCycleCount = "power_cycle_count"
    case userCapacity = "user_capacity"
    case nvmeSmartHealthInformationLog = "nvme_smart_health_information_log"
    case ataSmartAttributes = "ata_smart_attributes"
  }
}
