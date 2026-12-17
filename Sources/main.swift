import AppKit
import CoreBluetooth
import Foundation
import IOKit

// MARK: - Protocol Constants (yzddmr6/onepluspad-2pro-macos#245)

private enum StylusProto {
  static let vendorServiceUUID = CBUUID(string: "18092DBC-2A69-11EC-8D3D-0242AC130003")
  static let vendorCharUUID = CBUUID(string: "18093046-2A69-11EC-8D3D-0242AC130003")
  static let deviceInfoServiceUUID = CBUUID(string: "180A")
  static let firmwareRevCharUUID = CBUUID(string: "2A26")

  static let cmdQueryFirmware = Data([0x2C, 0x06, 0x01, 0x05])
  static let cmdEnable120Hz = Data([0x2C, 0x90, 0x01, 0x01, 0x01])
  static let cmdUndockWrite = Data([0x2C, 0x39, 0x01, 0x01])
  static let cmdDockSleep = Data([0x2C, 0x38, 0x01, 0x01])

  static func penType(forFirmware fw: String) -> Int32? {
    let upper = fw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if upper.hasPrefix("4857") { return 1 }
    if upper.hasPrefix("4D45.03") { return 3 }
    if upper.hasPrefix("4D45.04") { return 5 }
    if upper.hasPrefix("4D45.05") { return 6 }
    if upper.hasPrefix("4D45") { return 2 }
    if upper.hasPrefix("5357.01") { return 4 }
    return nil
  }

  static func parseFirmwareReply(_ data: Data) -> String? {
    let bytes = [UInt8](data)
    guard bytes.count >= 9,
          bytes[0] == 0x2C, bytes[1] == 0x06, bytes[2] == 0x01, bytes[3] == 0x05 else {
      return nil
    }
    return String(format: "%02X%02X.%02X.%02X.%02X",
                  bytes[4], bytes[5], bytes[6], bytes[7], bytes[8])
  }

  static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined(separator: " ")
  }
}

// MARK: - IOKit Bridge (ErhaiTouchHID + ErhaiPenCharger)

private struct ChargerTelemetry {
  var available = false
  var attached = false
  var charging = false
  var soc: Int?
  var bleMac: String?
  var phase: String?
}

private enum ErhaiIO {
  static func readPenType() -> Int32? {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("ErhaiTouchHID"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    guard let prop = IORegistryEntryCreateCFProperty(svc, "ErhaiPenType" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
      return nil
    }
    return (prop as? NSNumber)?.int32Value
  }

  @discardableResult
  static func setPenType(_ type: Int32) -> Bool {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("ErhaiTouchHID"))
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    let rc = IORegistryEntrySetCFProperty(svc, "ErhaiPenType" as CFString, NSNumber(value: type))
    return rc == KERN_SUCCESS
  }

  static func readCharger() -> ChargerTelemetry {
    var out = ChargerTelemetry()
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("ErhaiPenCharger"))
    guard svc != 0 else { return out }
    defer { IOObjectRelease(svc) }
    out.available = true
    if let dict = IORegistryEntryCreateCFProperty(svc, "PenCharger" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
      out.attached = (dict["Attached"] as? Bool) ?? false
      out.charging = (dict["Charging"] as? Bool) ?? false
      if let soc = dict["PenSOC"] as? NSNumber { out.soc = soc.intValue }
      out.bleMac = dict["BleMacAddress"] as? String
      out.phase = dict["Phase"] as? String
    }
    return out
  }
}

// MARK: - Discovered Device Model

private struct ScannedDevice {
  let peripheral: CBPeripheral
  var name: String
  var rssi: Int
  var hasVendorService: Bool
  var lastSeen: Date
}

// MARK: - BLE Stylus Manager

private final class PenBLEManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  private let defaults = UserDefaults.standard
  private let boundUUIDKey = "boundPenUUID"
  private let preferredPenTypeKey = "preferredPenType"

  private var central: CBCentralManager!
  private var currentPeripheral: CBPeripheral?
  private var vendorChar: CBCharacteristic?
  private var fwChar: CBCharacteristic?
  private var probeQueue: [CBPeripheral] = []
  private var rejectedIDs: Set<UUID> = []
  private var isScanning = false
  private var autoProbeActive = false
  private var pendingCommands: [Data] = []
  private var commandInFlight = false
  private var reconnectDelay: TimeInterval = 2.0
  private var reconnectWorkItem: DispatchWorkItem?
  private var scanStopWorkItem: DispatchWorkItem?
  private var chargerTimer: Timer?
  private var lastAttached: Bool?

  var discovered: [UUID: ScannedDevice] = [:]
  var stateText = "初始化蓝牙中..."
  var firmwareText: String?
  var activePenType: Int32 = 3
  var charger = ChargerTelemetry()
  var isConnectedAndReady = false
  var logs: [String] = []
  var onUpdate: (() -> Void)?

  var boundUUID: UUID? {
    get { defaults.string(forKey: boundUUIDKey).flatMap(UUID.init(uuidString:)) }
    set {
      if let v = newValue {
        defaults.set(v.uuidString, forKey: boundUUIDKey)
      } else {
        defaults.removeObject(forKey: boundUUIDKey)
      }
    }
  }

  override init() {
    super.init()
    let savedType = Int32(defaults.integer(forKey: preferredPenTypeKey))
    if savedType >= 1 && savedType <= 6 { activePenType = savedType }
    central = CBCentralManager(delegate: self, queue: .main)
    startChargerMonitor()
  }

  func log(_ msg: String) {
    let df = DateFormatter()
    df.dateFormat = "HH:mm:ss"
    let line = "[\(df.string(from: Date()))] \(msg)"
    logs.append(line)
    if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    NSLog("ErhaiPenBLE: %@", msg)
    onUpdate?()
  }

  private func startChargerMonitor() {
    pollCharger()
    chargerTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
      self?.pollCharger()
    }
  }

  private func pollCharger() {
    let c = ErhaiIO.readCharger()
    let prev = lastAttached
    charger = c
    if c.available {
      lastAttached = c.attached
      if let prev = prev, prev != c.attached {
        if c.attached {
          log("检测到手写笔磁吸吸附 (SOC=\(c.soc.map(String.init) ?? "?")) -> 发送入仓指令")
          if isConnectedAndReady {
            enqueue([StylusProto.cmdDockSleep])
          }
        } else {
          log("检测到手写笔离仓取下 -> 激活 120Hz 书写")
          if isConnectedAndReady {
            applyPenTypeAndWake()
          } else if boundUUID != nil {
            reconnectBound(immediate: true)
          } else {
            startDiscovery(autoProbe: true, duration: 20)
          }
        }
      }
    }
    onUpdate?()
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    switch central.state {
    case .poweredOn:
      stateText = "蓝牙已就绪"
      log("CoreBluetooth poweredOn")
      if boundUUID != nil {
        reconnectBound(immediate: true)
      } else {
        startDiscovery(autoProbe: true, duration: 25)
      }
    case .poweredOff:
      stateText = "蓝牙已关闭"
      isConnectedAndReady = false
      log("CoreBluetooth poweredOff")
    case .unauthorized:
      stateText = "缺少蓝牙权限（请在系统设置授权）"
      isConnectedAndReady = false
      log("CoreBluetooth unauthorized - grant Bluetooth permission in System Settings > Privacy & Security > Bluetooth")
    case .unsupported:
      stateText = "不支持 BLE"
      log("CoreBluetooth unsupported")
    default:
      stateText = "蓝牙状态: \(central.state.rawValue)"
    }
    onUpdate?()
  }

  func startDiscovery(autoProbe: Bool, duration: TimeInterval = 25) {
    guard central.state == .poweredOn else {
      log("无法扫描：蓝牙未就绪 (\(stateText))")
      return
    }
    stopDiscovery()
    discovered.removeAll()
    probeQueue.removeAll()
    rejectedIDs.removeAll()
    autoProbeActive = autoProbe
    isScanning = true
    stateText = "正在扫描手写笔..."
    log("开始 BLE 扫描 (\(Int(duration))s, autoProbe=\(autoProbe))...")
    central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])

    let item = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      if self.isScanning {
        self.stopDiscovery()
        if !self.isConnectedAndReady {
          self.stateText = "未找到已激活手写笔（可磁吸取下后重试）"
          self.log("扫描结束，共发现 \(self.discovered.count) 个 BLE 设备")
        }
        self.onUpdate?()
      }
    }
    scanStopWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    onUpdate?()
  }

  func stopDiscovery() {
    scanStopWorkItem?.cancel()
    scanStopWorkItem = nil
    if isScanning {
      central.stopScan()
      isScanning = false
    }
  }

  func reconnectBound(immediate: Bool = false) {
    guard central.state == .poweredOn, let id = boundUUID else { return }
    reconnectWorkItem?.cancel()
    reconnectWorkItem = nil
    let run = { [weak self] in
      guard let self = self, self.central.state == .poweredOn else { return }
      let known = self.central.retrievePeripherals(withIdentifiers: [id])
      if let p = known.first {
        self.stateText = "正在回连已绑定手写笔..."
        self.log("被动回连已知设备 \(p.name ?? id.uuidString)")
        self.connectTo(p)
      } else {
        self.log("系统缓存未找到已知 UUID，转入扫描查找")
        self.startDiscovery(autoProbe: true, duration: 20)
      }
    }
    if immediate {
      run()
    } else {
      let item = DispatchWorkItem(block: run)
      reconnectWorkItem = item
      DispatchQueue.main.asyncAfter(deadline: .now() + reconnectDelay, execute: item)
      reconnectDelay = min(reconnectDelay * 2.0, 30.0)
    }
  }

  func connectManually(id: UUID) {
    guard let dev = discovered[id] else { return }
    stopDiscovery()
    autoProbeActive = false
    rejectedIDs.remove(id)
    log("手动尝试连接 \(dev.name) (RSSI \(dev.rssi))")
    connectTo(dev.peripheral)
  }

  private func connectTo(_ peripheral: CBPeripheral) {
    if let cur = currentPeripheral, cur.identifier != peripheral.identifier {
      central.cancelPeripheralConnection(cur)
    }
    currentPeripheral = peripheral
    vendorChar = nil
    fwChar = nil
    isConnectedAndReady = false
    pendingCommands.removeAll()
    commandInFlight = false
    peripheral.delegate = self
    central.connect(peripheral, options: nil)
    onUpdate?()
  }

  func forgetPen() {
    reconnectWorkItem?.cancel()
    stopDiscovery()
    if let cur = currentPeripheral {
      central.cancelPeripheralConnection(cur)
    }
    currentPeripheral = nil
    vendorChar = nil
    fwChar = nil
    isConnectedAndReady = false
    boundUUID = nil
    firmwareText = nil
    stateText = "已清除绑定"
    log("已忘记绑定的手写笔")
    onUpdate?()
  }

  func wakeNow() {
    applyPenTypeAndWake()
  }

  func setManualPenType(_ type: Int32) {
    activePenType = type
    defaults.set(Int(type), forKey: preferredPenTypeKey)
    let ok = ErhaiIO.setPenType(type)
    log("手动设置 ErhaiPenType=\(type) -> \(ok ? "成功" : "失败")")
    onUpdate?()
  }

  private func applyPenTypeAndWake() {
    let ok = ErhaiIO.setPenType(activePenType)
    log("写入 ErhaiPenType=\(activePenType) (\(ok ? "OK" : "FAIL"))")
    if isConnectedAndReady {
      enqueue([StylusProto.cmdEnable120Hz, StylusProto.cmdUndockWrite])
    } else if boundUUID != nil {
      reconnectBound(immediate: true)
    }
    onUpdate?()
  }

  private func looksLikeStylus(name: String, serviceUUIDs: [CBUUID]) -> Bool {
    if serviceUUIDs.contains(StylusProto.vendorServiceUUID) { return true }
    let lower = name.lowercased()
    return lower.contains("pencil") || lower.contains("stylo") ||
           lower.contains("oppo") || lower.contains("oneplus") ||
           lower.contains("pen")
  }

  func centralManager(_ central: CBCentralManager,
                      didDiscover peripheral: CBPeripheral,
                      advertisementData: [String: Any],
                      rssi RSSI: NSNumber) {
    let rssiVal = RSSI.intValue
    let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "(无名称)"
    let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
    let hasVendor = services.contains(StylusProto.vendorServiceUUID)

    let dev = ScannedDevice(
      peripheral: peripheral,
      name: advName,
      rssi: rssiVal,
      hasVendorService: hasVendor,
      lastSeen: Date()
    )
    let isNew = discovered[peripheral.identifier] == nil
    discovered[peripheral.identifier] = dev
    if isNew {
      log("发现 BLE: \(advName) | RSSI=\(rssiVal) | vendorSvc=\(hasVendor)")
    }

    if let bound = boundUUID, peripheral.identifier == bound {
      stopDiscovery()
      connectTo(peripheral)
      return
    }

    if autoProbeActive && !rejectedIDs.contains(peripheral.identifier) {
      let strongCandidate = hasVendor || looksLikeStylus(name: advName, serviceUUIDs: services) ||
                            (rssiVal >= -62 && rssiVal < 0)
      if strongCandidate && currentPeripheral == nil && !probeQueue.contains(where: { $0.identifier == peripheral.identifier }) {
        if hasVendor || looksLikeStylus(name: advName, serviceUUIDs: services) {
          probeQueue.insert(peripheral, at: 0)
        } else {
          probeQueue.append(peripheral)
        }
        probeNext()
      }
    }
    onUpdate?()
  }

  private func probeNext() {
    guard currentPeripheral == nil, !probeQueue.isEmpty else { return }
    let next = probeQueue.removeFirst()
    guard !rejectedIDs.contains(next.identifier) else {
      probeNext()
      return
    }
    let name = discovered[next.identifier]?.name ?? next.name ?? next.identifier.uuidString
    stateText = "正在探测 \(name)..."
    log("探测候选设备 \(name) 是否有厂商手写笔服务...")
    connectTo(next)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard peripheral == currentPeripheral else { return }
    reconnectDelay = 2.0
    stateText = "已连接，正在校验手写笔服务..."
    log("已连接 \(peripheral.name ?? peripheral.identifier.uuidString)，发现服务中...")
    peripheral.discoverServices([StylusProto.vendorServiceUUID, StylusProto.deviceInfoServiceUUID])
    onUpdate?()
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    guard peripheral == currentPeripheral else { return }
    log("连接失败: \(error?.localizedDescription ?? "unknown")")
    currentPeripheral = nil
    if autoProbeActive {
      rejectedIDs.insert(peripheral.identifier)
      probeNext()
    } else if boundUUID == peripheral.identifier {
      stateText = "连接失败，准备重连..."
      reconnectBound(immediate: false)
    }
    onUpdate?()
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    guard peripheral == currentPeripheral else { return }
    let wasReady = isConnectedAndReady
    currentPeripheral = nil
    vendorChar = nil
    fwChar = nil
    isConnectedAndReady = false
    pendingCommands.removeAll()
    commandInFlight = false
    log("BLE 断开: \(error?.localizedDescription ?? "normal")")
    if boundUUID == peripheral.identifier {
      stateText = "已断开，自动重连中..."
      reconnectBound(immediate: wasReady)
    } else if autoProbeActive {
      probeNext()
    }
    onUpdate?()
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard peripheral == currentPeripheral else { return }
    if let error = error {
      log("发现服务失败: \(error.localizedDescription)")
      rejectOrRetry(peripheral)
      return
    }
    guard let services = peripheral.services,
          let vendorSvc = services.first(where: { $0.uuid == StylusProto.vendorServiceUUID }) else {
      log("设备 \(peripheral.name ?? peripheral.identifier.uuidString) 无一加手写笔厂商服务，跳过")
      rejectOrRetry(peripheral)
      return
    }
    log("确认命中厂商手写笔服务 18092DBC-...!")
    peripheral.discoverCharacteristics([StylusProto.vendorCharUUID], for: vendorSvc)
    if let dis = services.first(where: { $0.uuid == StylusProto.deviceInfoServiceUUID }) {
      peripheral.discoverCharacteristics([StylusProto.firmwareRevCharUUID], for: dis)
    }
  }

  private func rejectOrRetry(_ peripheral: CBPeripheral) {
    rejectedIDs.insert(peripheral.identifier)
    central.cancelPeripheralConnection(peripheral)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard peripheral == currentPeripheral else { return }
    if let error = error {
      log("发现特征失败: \(error.localizedDescription)")
      return
    }
    guard let chars = service.characteristics else { return }
    for ch in chars {
      if ch.uuid == StylusProto.vendorCharUUID {
        vendorChar = ch
        log("命中命令特征 18093046-...，启用 Notify (CCCD)...")
        peripheral.setNotifyValue(true, for: ch)
      } else if ch.uuid == StylusProto.firmwareRevCharUUID {
        fwChar = ch
        peripheral.readValue(for: ch)
      }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
    guard peripheral == currentPeripheral, characteristic.uuid == StylusProto.vendorCharUUID else { return }
    if let error = error {
      log("启用 Notify 失败: \(error.localizedDescription)")
      return
    }
    guard characteristic.isNotifying else { return }
    stopDiscovery()
    autoProbeActive = false
    boundUUID = peripheral.identifier
    isConnectedAndReady = true
    stateText = "已连接并激活（120Hz）"
    log("CCCD Notify 已就绪！已持久化绑定 \(peripheral.name ?? peripheral.identifier.uuidString)")

    let currentType = ErhaiIO.readPenType() ?? 0
    if currentType == 0 {
      _ = ErhaiIO.setPenType(activePenType)
    } else {
      activePenType = currentType
    }

    var seq = [StylusProto.cmdQueryFirmware, StylusProto.cmdEnable120Hz]
    if charger.available && charger.attached {
      seq.append(StylusProto.cmdDockSleep)
    } else {
      seq.append(StylusProto.cmdUndockWrite)
    }
    enqueue(seq)
    onUpdate?()
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard peripheral == currentPeripheral, error == nil, let data = characteristic.value else { return }
    if characteristic.uuid == StylusProto.firmwareRevCharUUID {
      if let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines)), !s.isEmpty {
        handleFirmwareVersion(s, source: "DIS 2A26")
      }
      return
    }
    if characteristic.uuid == StylusProto.vendorCharUUID {
      log("RX: \(StylusProto.hex(data))")
      if let fw = StylusProto.parseFirmwareReply(data) {
        handleFirmwareVersion(fw, source: "2c06")
      }
    }
  }

  private func handleFirmwareVersion(_ fw: String, source: String) {
    firmwareText = fw
    if let mapped = StylusProto.penType(forFirmware: fw) {
      activePenType = mapped
      defaults.set(Int(mapped), forKey: preferredPenTypeKey)
      let ok = ErhaiIO.setPenType(mapped)
      log("固件版本(\(source)): \(fw) -> 自动设置 ErhaiPenType=\(mapped) (\(ok ? "OK" : "FAIL"))")
    } else {
      log("固件版本(\(source)): \(fw)（保持当前 ErhaiPenType=\(activePenType)）")
    }
    onUpdate?()
  }

  private func enqueue(_ cmds: [Data]) {
    pendingCommands.append(contentsOf: cmds)
    drainCommands()
  }

  private func drainCommands() {
    guard !commandInFlight, !pendingCommands.isEmpty,
          let p = currentPeripheral, let ch = vendorChar else { return }
    let next = pendingCommands.removeFirst()
    commandInFlight = true
    let writeType: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
    log("TX (\(writeType == .withResponse ? "rsp" : "norsp")): \(StylusProto.hex(next))")
    p.writeValue(next, for: ch, type: writeType)
    if writeType == .withoutResponse {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
        self?.commandInFlight = false
        self?.drainCommands()
      }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    guard peripheral == currentPeripheral else { return }
    if let error = error {
      log("写入失败: \(error.localizedDescription)")
    }
    commandInFlight = false
    drainCommands()
  }
}

// MARK: - LaunchAgent Helper

private enum LaunchAgentHelper {
  static let label = "com.skyworldp.erhaipenble"
  static var plistURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/LaunchAgents/\(label).plist")
  }
  static var isEnabled: Bool {
    FileManager.default.fileExists(atPath: plistURL.path)
  }
  static func toggle() {
    if isEnabled {
      try? FileManager.default.removeItem(at: plistURL)
    } else {
      guard let execPath = Bundle.main.executablePath else { return }
      let dir = plistURL.deletingLastPathComponent()
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let plist: [String: Any] = [
        "Label": label,
        "ProgramArguments": [execPath],
        "RunAtLoad": true,
        "KeepAlive": false,
      ]
      if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
        try? data.write(to: plistURL)
      }
    }
  }
}

// MARK: - Log Window & App Delegate

private final class AppDelegate: NSObject, NSApplicationDelegate {
  private var statusItem: NSStatusItem!
  private var manager: PenBLEManager!
  private var logWindow: NSWindow?
  private var logTextView: NSTextView?

  func applicationDidFinishLaunching(_ notification: Notification) {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    manager = PenBLEManager()
    manager.onUpdate = { [weak self] in self?.refreshUI() }
    refreshUI()
  }

  private func refreshUI() {
    if let btn = statusItem.button {
      let icon = manager.isConnectedAndReady ? "✏️✓" : "✏️"
      btn.title = icon
    }
    rebuildMenu()
    if let tv = logTextView {
      tv.string = manager.logs.joined(separator: "\n")
      tv.scrollToEndOfDocument(nil)
    }
  }

  private func rebuildMenu() {
    let menu = NSMenu()
    menu.addItem(withTitle: "ErhaiPenBLE · \(manager.stateText)", action: nil, keyEquivalent: "")

    let penTypeNow = ErhaiIO.readPenType()
    let fw = manager.firmwareText ?? "未读取"
    menu.addItem(withTitle: "固件: \(fw) | ErhaiPenType: \(penTypeNow.map(String.init) ?? "不可用")", action: nil, keyEquivalent: "")

    if manager.charger.available {
      let att = manager.charger.attached ? "已磁吸" : "离仓"
      let soc = manager.charger.soc.map { "\($0)%" } ?? "--"
      let mac = manager.charger.bleMac ?? "--"
      menu.addItem(withTitle: "磁吸: \(att) | 电量: \(soc) | MAC: \(mac)", action: nil, keyEquivalent: "")
    }

    menu.addItem(.separator())

    let wakeItem = NSMenuItem(title: "立即唤醒手写笔 (120Hz + 离仓)", action: #selector(onWake), keyEquivalent: "w")
    wakeItem.target = self
    menu.addItem(wakeItem)

    let scanItem = NSMenuItem(title: "重新扫描并绑定手写笔", action: #selector(onScan), keyEquivalent: "r")
    scanItem.target = self
    menu.addItem(scanItem)

    // Submenu: Nearby BLE devices (for manual fallback if name/UUID is hidden)
    let devRoot = NSMenuItem(title: "附近 BLE 设备 (\(manager.discovered.count))", action: nil, keyEquivalent: "")
    let devSub = NSMenu()
    let sorted = manager.discovered.values.sorted { $0.rssi > $1.rssi }
    if sorted.isEmpty {
      devSub.addItem(withTitle: "暂无扫描结果（点击上方重新扫描）", action: nil, keyEquivalent: "")
    } else {
      for dev in sorted.prefix(15) {
        let tag = dev.hasVendorService ? " ★手写笔服务" : ""
        let item = NSMenuItem(
          title: "\(dev.name) (RSSI \(dev.rssi))\(tag)",
          action: #selector(onConnectDevice(_:)),
          keyEquivalent: ""
        )
        item.target = self
        item.representedObject = dev.peripheral.identifier
        devSub.addItem(item)
      }
    }
    devRoot.submenu = devSub
    menu.addItem(devRoot)

    // Submenu: Manual ErhaiPenType override
    let typeRoot = NSMenuItem(title: "手动指定笔型 (当前: \(manager.activePenType))", action: nil, keyEquivalent: "")
    let typeSub = NSMenu()
    let labels = [
      (1, "Type 1 (4857 / 默认)"),
      (2, "Type 2 (4D45)"),
      (3, "Type 3 (4D45.03 / OnePlus Pencil Pro)"),
      (4, "Type 4 (5357.01)"),
      (5, "Type 5 (4D45.04 / 一代笔)"),
      (6, "Type 6 (4D45.05)"),
    ]
    for (t, title) in labels {
      let item = NSMenuItem(title: title, action: #selector(onSelectType(_:)), keyEquivalent: "")
      item.target = self
      item.tag = t
      item.state = (manager.activePenType == Int32(t)) ? .on : .off
      typeSub.addItem(item)
    }
    typeRoot.submenu = typeSub
    menu.addItem(typeRoot)

    menu.addItem(.separator())

    let logItem = NSMenuItem(title: "打开实时蓝牙日志窗口...", action: #selector(onShowLogs), keyEquivalent: "l")
    logItem.target = self
    menu.addItem(logItem)

    let loginItem = NSMenuItem(title: "登录时自动启动", action: #selector(onToggleLogin), keyEquivalent: "")
    loginItem.target = self
    loginItem.state = LaunchAgentHelper.isEnabled ? .on : .off
    menu.addItem(loginItem)

    let forgetItem = NSMenuItem(title: "忘记已绑定手写笔", action: #selector(onForget), keyEquivalent: "")
    forgetItem.target = self
    menu.addItem(forgetItem)

    menu.addItem(.separator())
    menu.addItem(withTitle: "退出 ErhaiPenBLE", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    statusItem.menu = menu
  }

  @objc private func onWake() { manager.wakeNow() }
  @objc private func onScan() { manager.startDiscovery(autoProbe: true, duration: 25) }
  @objc private func onForget() { manager.forgetPen() }
  @objc private func onToggleLogin() {
    LaunchAgentHelper.toggle()
    refreshUI()
  }
  @objc private func onSelectType(_ sender: NSMenuItem) {
    manager.setManualPenType(Int32(sender.tag))
  }
  @objc private func onConnectDevice(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? UUID {
      manager.connectManually(id: id)
    }
  }
  @objc private func onShowLogs() {
    if logWindow == nil {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 380),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
      )
      win.title = "ErhaiPenBLE 实时日志"
      win.center()
      let scroll = NSScrollView(frame: win.contentView!.bounds)
      scroll.hasVerticalScroller = true
      scroll.autoresizingMask = [.width, .height]
      let tv = NSTextView(frame: scroll.bounds)
      tv.isEditable = false
      tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
      tv.autoresizingMask = [.width, .height]
      scroll.documentView = tv
      win.contentView?.addSubview(scroll)
      logWindow = win
      logTextView = tv
    }
    logTextView?.string = manager.logs.joined(separator: "\n")
    logTextView?.scrollToEndOfDocument(nil)
    logWindow?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
