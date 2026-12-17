import Cocoa
import FlutterMacOS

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

// Replace only tablet contacts destined for the Flutter view. Sending the
// position and pressure together avoids racing the engine's lossy mouse packet.
private final class MacosStylusBridge: NSObject, FlutterStreamHandler {
  private weak var view: NSView?
  private var channel: FlutterEventChannel?
  private var monitor: Any?
  private var sink: FlutterEventSink?
  private var tools: [Int: String] = [:]
  private var contact: Int?
  private var mouseDown = false

  init(controller: FlutterViewController) {
    view = controller.view
    super.init()
    let eventChannel = FlutterEventChannel(
      name: "saber/macos_stylus",
      binaryMessenger: controller.engine.binaryMessenger)
    eventChannel.setStreamHandler(self)
    channel = eventChannel
    NotificationCenter.default.addObserver(
      self, selector: #selector(resigned(_:)),
      name: NSWindow.didResignKeyNotification, object: controller.view.window)
  }

  @objc private func resigned(_ notification: Notification) {
    cancelContact()
    mouseDown = false
    tools.removeAll()
  }

  private func cancelContact() {
    if contact != nil { sink?(["phase": "cancel"]) }
    contact = nil
  }

  func onListen(withArguments arguments: Any?,
                eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    events(["phase": "diag", "info": "bridge ready"])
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
    mouseDown = false
    contact = nil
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
    let point = event.type == .tabletPoint || event.subtype == .tabletPoint
    let location = view.convert(event.locationInWindow, from: nil)
    let phase: String
    switch event.type {
    case .leftMouseDown:
      sink(["phase": "diag",
            "info": "down t=\(event.type.rawValue) sub=\(event.subtype.rawValue) p=\(Int((event.pressure * 100).rounded()))% pt=\(point ? 1 : 0) tools=\(tools.count)"])
      if !point {
        mouseDown = true
        return event
      }
      // A trackpad release outside this window may never reach the monitor.
      mouseDown = false
      guard view.bounds.contains(location),
            tools[Int(event.deviceID)] != "cursor" else { return event }
      cancelContact()
      contact = Int(event.deviceID)
      phase = "down"
    case .leftMouseUp, .leftMouseDragged:
      // Some drivers drop the tablet subtype on release.
      if !point && mouseDown {
        if event.type == .leftMouseUp { mouseDown = false }
        return event
      }
      guard contact != nil, point || event.type == .leftMouseUp else { return event }
      phase = event.type == .leftMouseUp ? "up" : "move"
    case .tabletPoint, .mouseMoved:
      guard point else { return event }
      phase = contact == nil ? "hover" : "move"
    default: return event
    }

    let device = point ? Int(event.deviceID) : contact
    guard let id = device, contact == nil || contact == id else { return event }
    let tilt = point ? event.tilt : NSPoint.zero
    sink(["phase": phase, "tool": tools[id] ?? "pen",
          "x": location.x - view.bounds.minX,
          "y": view.isFlipped ? location.y - view.bounds.minY : view.bounds.maxY - location.y,
          "time": event.timestamp, "pressure": event.pressure,
          "tiltX": tilt.x, "tiltY": tilt.y])
    if phase == "up" { contact = nil }
    return phase == "hover" ? event : nil
  }
}
