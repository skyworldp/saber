import Cocoa
import FlutterMacOS
import IOKit.hid

class MainFlutterWindow: NSWindow {
  private var stylus: MacosStylusBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    stylus = MacosStylusBridge(controller: flutterViewController)

    super.awakeFromNib()
  }
}

// Direct IOHIDManager reader for ErhaiStylusHID (VID 0x1af4, PID 0x5055).
// macOS WindowServer flattens generic IOHIDEventDriver Pen events into plain
// mouseEvent (subtype 0, pressure 1.0); reading the 10-byte HID report directly
// gives exact pen-vs-finger classification and 14-bit hardware pressure (0..16384).
private final class ErhaiStylusHidReader {
  private static let vendorId = 0x1AF4
  private static let productId = 0x5055
  private static let reportBufLen = 64

  private var manager: IOHIDManager?
  private var reportBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: reportBufLen)
  private var isStarted = false

  var openStatus = "init"
  var deviceCount = 0
  var reportCount: UInt64 = 0
  var inRange = false
  var tip = false
  var barrel = false
  var isEraser = false
  var rawPressure: UInt16 = 0
  var pressure: Double = 0
  var tiltX: Double = 0
  var tiltY: Double = 0
  var lastReportUptime: TimeInterval = 0

  var onHidReport: (() -> Void)?

  deinit {
    stop()
    reportBuf.deallocate()
  }

  func start() {
    guard !isStarted else { return }
    isStarted = true

    let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
    if access != kIOHIDAccessTypeGranted {
      IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let match: [String: Any] = [
      kIOHIDVendorIDKey as String: Self.vendorId,
      kIOHIDProductIDKey as String: Self.productId,
    ]
    IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

    let ctx = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
      guard let ctx = ctx else { return }
      let me = Unmanaged<ErhaiStylusHidReader>.fromOpaque(ctx).takeUnretainedValue()
      me.deviceCount += 1
      IOHIDDeviceRegisterInputReportCallback(
        device,
        me.reportBuf,
        ErhaiStylusHidReader.reportBufLen,
        { ctx, _, _, _, _, report, length in
          guard let ctx = ctx else { return }
          let reader = Unmanaged<ErhaiStylusHidReader>.fromOpaque(ctx).takeUnretainedValue()
          reader.handleReport(report: report, length: length)
        },
        ctx
      )
    }, ctx)

    IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, _ in
      guard let ctx = ctx else { return }
      let me = Unmanaged<ErhaiStylusHidReader>.fromOpaque(ctx).takeUnretainedValue()
      me.deviceCount = max(0, me.deviceCount - 1)
      me.inRange = false
      me.tip = false
      me.rawPressure = 0
      me.pressure = 0
      me.onHidReport?()
    }, ctx)

    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    let rc = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    if rc == kIOReturnSuccess {
      openStatus = "ok"
    } else if rc == kIOReturnNotPermitted {
      openStatus = "need-input-monitoring"
    } else {
      openStatus = String(format: "err-0x%x", rc)
    }
    manager = mgr
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false
    if let mgr = manager {
      IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
      IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }
    manager = nil
    deviceCount = 0
    inRange = false
    tip = false
  }

  func isPenActive(now: TimeInterval) -> Bool {
    guard reportCount > 0 else { return false }
    let age = now - lastReportUptime
    return age >= 0 && age < 0.20 && (inRange || tip)
  }

  private func handleReport(report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
    // StylusHid.h wire layout:
    //   [0]=reportId(1), [1]=flags(tip|barrel|eraser|invert|inRange),
    //   [2..3]=x LE16, [4..5]=y LE16, [6..7]=pressure LE16 (0..16384),
    //   [8]=tiltX int8 (-60..60), [9]=tiltY int8 (-60..60)
    let offset: Int
    if length == 10 && report[0] == 1 {
      offset = 1
    } else if length == 9 {
      offset = 0
    } else {
      return
    }
    let flags = report[offset]
    let pLo = UInt16(report[offset + 5])
    let pHi = UInt16(report[offset + 6])
    let p = min(UInt16(16384), pLo | (pHi << 8))
    let tx = Int8(bitPattern: report[offset + 7])
    let ty = Int8(bitPattern: report[offset + 8])

    reportCount &+= 1
    tip = (flags & 0x01) != 0
    barrel = (flags & 0x02) != 0
    isEraser = (flags & 0x0C) != 0
    inRange = (flags & 0x10) != 0
    rawPressure = p
    pressure = Double(p) / 16384.0
    tiltX = max(-1.0, min(1.0, Double(tx) / 60.0))
    tiltY = max(-1.0, min(1.0, Double(ty) / 60.0))
    lastReportUptime = ProcessInfo.processInfo.systemUptime
    onHidReport?()
  }
}

// Keep this timing policy independent of AppKit so it can be replayed in tests.
struct HidPressureGate {
  private var contactDownUptime = 0.0
  private var lastDragUptime = 0.0
  private var lastUpdateUptime = 0.0
  private var mayBeHolding = false

  mutating func down(at now: Double) {
    contactDownUptime = now
    lastDragUptime = now
    lastUpdateUptime = now
    mayBeHolding = false
  }

  mutating func forwarded(_ pressure: Double) {
    mayBeHolding = pressure >= 0.55  // Minimum configurable erase threshold.
  }

  // A drop below the reporting floor must still disarm the 40 ms timer.
  // Send a single control signal, never a pointer event or a new ink point.
  mutating func shouldReset(at now: Double, pressure: Double) -> Bool {
    guard mayBeHolding, pressure < 0.45, now <= contactDownUptime + 0.55 else {
      return false
    }
    mayBeHolding = false
    return true
  }

  mutating func drag(at now: Double) {
    lastDragUptime = now
  }

  mutating func shouldSend(at now: Double, pressure: Double) -> Bool {
    guard pressure >= 0.45, now <= contactDownUptime + 0.55,
          now >= lastDragUptime + 0.025, now >= lastUpdateUptime + 0.025 else {
      return false
    }
    lastUpdateUptime = now
    forwarded(pressure)
    return true
  }
}

// Replace only stylus contacts destined for the Flutter view. Combines standard
// AppKit tablet events with direct ErhaiStylusHID IOHIDManager telemetry so
// stylus strokes carry real 14-bit hardware pressure while finger touches stay
// on Flutter's pan/zoom path.
private final class MacosStylusBridge: NSObject, FlutterStreamHandler {
  private weak var view: NSView?
  private var channel: FlutterEventChannel?
  private var monitor: Any?
  private var sink: FlutterEventSink?
  private let hid = ErhaiStylusHidReader()
  private var tools: [Int: String] = [:]
  private var contact: Int?
  private var contactViaHid = false
  private var lastViewPoint: CGPoint = .zero
  private var pressureGate = HidPressureGate()
  private var lastHidInRange = false
  private var lastHidTip = false
  private var mouseDown = false
  private var stylusCursorHidden = false

  init(controller: FlutterViewController) {
    view = controller.view
    super.init()
    let eventChannel = FlutterEventChannel(
      name: "saber/macos_stylus",
      binaryMessenger: controller.engine.binaryMessenger)
    eventChannel.setStreamHandler(self)
    channel = eventChannel
    hid.onHidReport = { [weak self] in self?.handleHidUpdate() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(resigned(_:)),
      name: NSWindow.didResignKeyNotification, object: controller.view.window)
  }

  @objc private func resigned(_ notification: Notification) {
    cancelContact()
    mouseDown = false
    tools.removeAll()
    setStylusCursorHidden(false)
  }

  private func setStylusCursorHidden(_ hide: Bool) {
    guard hide != stylusCursorHidden else { return }
    stylusCursorHidden = hide
    if hide {
      NSCursor.hide()
    } else {
      NSCursor.unhide()
    }
  }

  private func syncCursorForHid() {
    guard let view = view, let window = view.window, window.isKeyWindow else {
      setStylusCursorHidden(false)
      return
    }
    if hid.inRange || hid.tip {
      let loc = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
      setStylusCursorHidden(view.bounds.contains(loc))
    } else {
      setStylusCursorHidden(false)
    }
  }

  private func cancelContact() {
    if contact != nil { sink?(["phase": "cancel"]) }
    contact = nil
    contactViaHid = false
  }

  private func emitDiag(_ detail: String) {
    let hidInfo = "hid=\(hid.openStatus)(\(hid.deviceCount)) rx=\(hid.reportCount) rawP=\(hid.rawPressure) tip=\(hid.tip ? 1 : 0) rng=\(hid.inRange ? 1 : 0)"
    sink?(["phase": "diag", "info": "\(hidInfo) | \(detail)"])
  }

  // Push stationary pressure updates while an active HID stylus stroke is in
  // progress so stationary hard-press triggers even without cursor movement.
  private func handleHidUpdate() {
    if hid.inRange != lastHidInRange || hid.tip != lastHidTip {
      lastHidInRange = hid.inRange
      lastHidTip = hid.tip
      syncCursorForHid()
    }
    guard let sink = sink, contact != nil, contactViaHid, hid.tip else { return }
    let now = hid.lastReportUptime
    if pressureGate.shouldReset(at: now, pressure: hid.pressure) {
      sink(["phase": "resetHold", "time": now])
      return
    }
    guard pressureGate.shouldSend(at: now, pressure: hid.pressure) else { return }
    let tool = hid.isEraser ? "eraser" : "pen"
    sink(["phase": "move", "tool": tool,
          "x": lastViewPoint.x, "y": lastViewPoint.y,
          "time": now, "pressure": hid.pressure,
          "tiltX": hid.tiltX, "tiltY": hid.tiltY])
  }

  func onListen(withArguments arguments: Any?,
                eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    hid.start()
    emitDiag("bridge ready")
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved,
      .tabletPoint, .tabletProximity
    ]) { [weak self] event in
      guard let self = self else { return event }
      return self.route(event)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let monitor = monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    hid.stop()
    lastHidInRange = false
    lastHidTip = false
    setStylusCursorHidden(false)
    mouseDown = false
    contact = nil
    contactViaHid = false
    tools.removeAll()
    sink = nil
    return nil
  }

  private func route(_ event: NSEvent) -> NSEvent? {
    guard let sink = sink, let view = view, let window = view.window else { return event }
    // Only proximity events have valid pointingDeviceType / entering fields.
    if event.type == .tabletProximity ||
        (event.type != .tabletPoint && event.subtype == .tabletProximity) {
      let id = Int(event.deviceID)
      let tool: String
      switch event.pointingDeviceType {
      case .eraser: tool = "eraser"
      case .cursor:
        // Mouse-subtype proximity can come from a trackpad sharing the pen ID.
        guard event.type == .tabletProximity else { return event }
        tool = "cursor"
      default: tool = "pen"
      }
      if event.isEnteringProximity {
        tools[id] = tool
      } else {
        tools[id] = nil
        if contact == id { cancelContact() }
      }
      sink(["phase": "proximity", "tool": tool, "entering": event.isEnteringProximity,
            "time": event.timestamp])
      return event
    }

    guard event.window === window else { return event }
    let now = ProcessInfo.processInfo.systemUptime
    let hidActive = hid.isPenActive(now: now)
    let appkitPoint = event.type == .tabletPoint || event.subtype == .tabletPoint
    let point = appkitPoint || hidActive
    let location = view.convert(event.locationInWindow, from: nil)
    let insideView = view.bounds.contains(location)
    if point && insideView {
      setStylusCursorHidden(true)
    } else if !point && (event.type == .mouseMoved || event.type == .leftMouseDown) {
      setStylusCursorHidden(false)
    } else if !insideView {
      setStylusCursorHidden(false)
    }
    let viewX = location.x - view.bounds.minX
    let viewY = view.isFlipped ? location.y - view.bounds.minY : view.bounds.maxY - location.y
    let phase: String
    switch event.type {
    case .leftMouseDown:
      emitDiag("down t=\(event.type.rawValue) sub=\(event.subtype.rawValue) pt=\(point ? 1 : 0)")
      if !point {
        mouseDown = true
        return event
      }
      // A trackpad release outside this window may never reach the monitor.
      mouseDown = false
      let devId = hidActive ? -1 : Int(event.deviceID)
      guard view.bounds.contains(location),
            tools[devId] != "cursor" else { return event }
      cancelContact()
      contact = devId
      contactViaHid = hidActive
      pressureGate.down(at: now)
      lastViewPoint = CGPoint(x: viewX, y: viewY)
      phase = "down"
    case .leftMouseUp, .leftMouseDragged:
      if !point && mouseDown && contact == nil {
        if event.type == .leftMouseUp { mouseDown = false }
        return event
      }
      guard contact != nil, point || contactViaHid || event.type == .leftMouseUp else { return event }
      if event.type == .leftMouseDragged { pressureGate.drag(at: now) }
      lastViewPoint = CGPoint(x: viewX, y: viewY)
      phase = event.type == .leftMouseUp ? "up" : "move"
    case .tabletPoint, .mouseMoved:
      // HID contacts already receive positions from leftMouseDragged.
      guard appkitPoint, !contactViaHid else { return event }
      lastViewPoint = CGPoint(x: viewX, y: viewY)
      phase = contact == nil ? "hover" : "move"
    default: return event
    }

    let id: Int
    if contactViaHid || hidActive {
      id = -1
    } else if let dev = appkitPoint ? Int(event.deviceID) : contact {
      id = dev
    } else {
      return event
    }
    guard contact == nil || contact == id else { return event }

    let pressure: Double
    let tiltX: Double
    let tiltY: Double
    let tool: String
    if hidActive || contactViaHid {
      pressure = phase == "up" ? 0.0 : hid.pressure
      if contactViaHid { pressureGate.forwarded(pressure) }
      tiltX = hid.tiltX
      tiltY = hid.tiltY
      tool = hid.isEraser ? "eraser" : "pen"
    } else {
      pressure = Double(event.pressure)
      let tilt = appkitPoint ? event.tilt : NSPoint.zero
      tiltX = Double(tilt.x)
      tiltY = Double(tilt.y)
      tool = tools[id] ?? "pen"
    }

    sink(["phase": phase, "tool": tool,
          "x": viewX, "y": viewY,
          "time": event.timestamp, "pressure": pressure,
          "tiltX": tiltX, "tiltY": tiltY])
    if phase == "up" {
      contact = nil
      contactViaHid = false
    }
    return phase == "hover" ? event : nil
  }
}
