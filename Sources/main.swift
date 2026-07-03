// JabraMicMute
// Menu bar app that listens for the mute button on a Jabra Evolve2 30 SE
// (or any Jabra headset) and toggles the Mac's default input device mute.
//
// Copyright (C) 2026 Saif Hassan
// SPDX-License-Identifier: AGPL-3.0-or-later

import Cocoa
import CoreAudio
import IOKit.hid
import ServiceManagement

// MARK: - Config

enum AppConfig {
    // Run the binary from a terminal with --debug to see every HID event
    // the headset sends. Useful if the mute button uses an unexpected usage.
    static let debug = CommandLine.arguments.contains("--debug")
    // Pass --no-consumer-mute if the Consumer/Mute fallback causes the
    // speaker mute to fire twice on your unit.
    static let handleConsumerMute = !CommandLine.arguments.contains("--no-consumer-mute")
}

// Verbose diagnostics (per-event HID traffic, state transitions). Written
// only when launched with --debug; silent in normal use.
func debugLog(_ message: @autoclosure () -> String) {
    guard AppConfig.debug else { return }
    AppLog.log("[debug] \(message())")
}

// MARK: - File logging (~/Library/Logs/JabraMicMute.log)
// Production logging is intentionally sparse: lifecycle, permission state,
// device connect/disconnect, and errors. Everything else goes to debugLog.

enum AppLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/JabraMicMute.log")

    private static let maxSize: UInt64 = 262_144 // 256 KB, then rotate to .old

    private static let rotated: Bool = {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
           size > maxSize {
            let old = url.deletingPathExtension().appendingPathExtension("old.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        return true
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(_ message: String) {
        _ = rotated
        let line = "\(formatter.string(from: Date())) \(message)\n"
        if AppConfig.debug { print(line, terminator: "") }
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Microphone mute control (CoreAudio)

final class MicMuteController {
    var onChange: (() -> Void)?

    private var currentDevice = AudioDeviceID(kAudioObjectUnknown)
    private var deviceListenerInstalled = false
    private let savedVolumeKey = "JabraMicMute.savedInputVolume"

    private var defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private lazy var propertyListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async { self?.onChange?() }
    }

    private lazy var defaultDeviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async {
            self?.attachToDefaultDevice()
            self?.onChange?()
        }
    }

    init() {
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress,
            .main,
            defaultDeviceListener
        )
        attachToDefaultDevice()
    }

    private func defaultInputDevice() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress, 0, nil, &size, &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private func attachToDefaultDevice() {
        let newDevice = defaultInputDevice()
        guard newDevice != currentDevice else { return }

        if deviceListenerInstalled, currentDevice != kAudioObjectUnknown {
            for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                var addr = inputAddress(selector, element: UInt32(kAudioObjectPropertyElementMain))
                AudioObjectRemovePropertyListenerBlock(currentDevice, &addr, .main, propertyListener)
            }
            deviceListenerInstalled = false
        }

        currentDevice = newDevice
        guard currentDevice != kAudioObjectUnknown else { return }

        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            var addr = inputAddress(selector, element: UInt32(kAudioObjectPropertyElementMain))
            if AudioObjectHasProperty(currentDevice, &addr) {
                AudioObjectAddPropertyListenerBlock(currentDevice, &addr, .main, propertyListener)
                deviceListenerInstalled = true
            }
        }
        AppLog.log("default input device: \(deviceName())")
    }

    private func inputAddress(_ selector: AudioObjectPropertySelector, element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
    }

    // Elements that expose a given input property. Prefers the main element;
    // falls back to per-channel elements (1, 2) for devices without a master control.
    private func elements(supporting selector: AudioObjectPropertySelector) -> [UInt32] {
        guard currentDevice != kAudioObjectUnknown else { return [] }
        var addr = inputAddress(selector, element: UInt32(kAudioObjectPropertyElementMain))
        if AudioObjectHasProperty(currentDevice, &addr) {
            return [UInt32(kAudioObjectPropertyElementMain)]
        }
        var found: [UInt32] = []
        for channel: UInt32 in [1, 2] {
            addr.mElement = channel
            if AudioObjectHasProperty(currentDevice, &addr) { found.append(channel) }
        }
        return found
    }

    func deviceName() -> String {
        guard currentDevice != kAudioObjectUnknown else { return "No input device" }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nameRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(currentDevice, &addr, 0, nil, &size, &nameRef)
        guard status == noErr, let name = nameRef?.takeRetainedValue() else { return "Unknown device" }
        return name as String
    }

    var isMuted: Bool {
        let muteElements = elements(supporting: kAudioDevicePropertyMute)
        if !muteElements.isEmpty {
            for element in muteElements {
                var addr = inputAddress(kAudioDevicePropertyMute, element: element)
                var value: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(currentDevice, &addr, 0, nil, &size, &value) == noErr,
                   value != 0 {
                    return true
                }
            }
            return false
        }
        // No mute property; fall back to treating near-zero volume as muted.
        return (inputVolume() ?? 1.0) < 0.01
    }

    func toggle() {
        setMuted(!isMuted)
    }

    func setMuted(_ muted: Bool) {
        guard currentDevice != kAudioObjectUnknown else { return }
        var success = false

        for element in elements(supporting: kAudioDevicePropertyMute) {
            var addr = inputAddress(kAudioDevicePropertyMute, element: element)
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(currentDevice, &addr, &settable) == noErr,
                  settable.boolValue else { continue }
            var value: UInt32 = muted ? 1 : 0
            if AudioObjectSetPropertyData(currentDevice, &addr, 0, nil,
                                          UInt32(MemoryLayout<UInt32>.size), &value) == noErr {
                success = true
            }
        }

        if !success {
            // Device has no usable mute switch; emulate one with input volume.
            if muted {
                if let volume = inputVolume(), volume > 0.01 {
                    UserDefaults.standard.set(volume, forKey: savedVolumeKey)
                }
                setInputVolume(0)
            } else {
                let saved = UserDefaults.standard.object(forKey: savedVolumeKey) as? Float
                setInputVolume(saved ?? 0.8)
            }
        }

        debugLog("microphone \(muted ? "MUTED" : "UNMUTED") via \(success ? "mute property" : "volume fallback") on \(deviceName())")
        onChange?()
    }

    private func inputVolume() -> Float? {
        for element in elements(supporting: kAudioDevicePropertyVolumeScalar) {
            var addr = inputAddress(kAudioDevicePropertyVolumeScalar, element: element)
            var volume: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(currentDevice, &addr, 0, nil, &size, &volume) == noErr {
                return volume
            }
        }
        return nil
    }

    private func setInputVolume(_ volume: Float) {
        for element in elements(supporting: kAudioDevicePropertyVolumeScalar) {
            var addr = inputAddress(kAudioDevicePropertyVolumeScalar, element: element)
            var value = Float32(volume)
            AudioObjectSetPropertyData(currentDevice, &addr, 0, nil,
                                       UInt32(MemoryLayout<Float32>.size), &value)
        }
    }
}

// MARK: - Jabra HID button listener (IOKit)

final class JabraButtonListener {
    var onMuteTapped: (() -> Void)?
    var onPlayTapped: (() -> Void)?

    static let jabraVendorID = 0x0B0E // GN Audio / Jabra

    private static let telephonyPage: UInt32 = 0x0B
    private static let phoneMuteUsage: UInt32 = 0x2F
    private static let hookSwitchUsage: UInt32 = 0x20
    private static let consumerPage: UInt32 = 0x0C
    private static let consumerMuteUsage: UInt32 = 0xE2
    private static let playPauseUsage: UInt32 = 0xCD
    private static let playUsage: UInt32 = 0xB0
    private static let pauseUsage: UInt32 = 0xB1
    private static let ledPage: UInt32 = 0x08
    private static let ledMuteUsage: UInt32 = 0x09
    private static let ledOffHookUsage: UInt32 = 0x17

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var devices: [IOHIDDevice] = []
    private var lastTrigger = Date.distantPast
    private var lastPlayTrigger = Date.distantPast
    private var lastPhoneMuteValue: CFIndex = 0
    private var lastHookValue: CFIndex = 0
    private var offHookTimer: Timer?
    // Hook transitions we caused ourselves (sleep/wake, intentional release)
    // must not be mistaken for middle-button presses.
    private var suppressHookUntil = Date.distantPast
    private(set) var isRunning = false

    var connectedDeviceCount: Int { devices.count }

    func start() -> Bool {
        let matching: [String: Any] = [kIOHIDVendorIDKey: Self.jabraVendorID]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            let me = Unmanaged<JabraButtonListener>.fromOpaque(context).takeUnretainedValue()
            me.deviceAdded(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let me = Unmanaged<JabraButtonListener>.fromOpaque(context).takeUnretainedValue()
            me.deviceRemoved(device)
        }, context)

        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            let me = Unmanaged<JabraButtonListener>.fromOpaque(context).takeUnretainedValue()
            me.handle(value)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        isRunning = result == kIOReturnSuccess
        AppLog.log("HID manager open: \(isRunning ? "OK" : "FAILED (0x\(String(UInt32(bitPattern: result), radix: 16)))")")
        return isRunning
    }

    // Called on a timer after a failed open, e.g. once the user has granted
    // Input Monitoring in System Settings.
    func retryOpen() -> Bool {
        guard !isRunning else { return true }
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        isRunning = result == kIOReturnSuccess
        if isRunning { AppLog.log("HID manager opened after retry") }
        return isRunning
    }

    // The manager can open while Input Monitoring is denied, but no button
    // events arrive. Once permission is granted, cycle the connection so
    // event delivery starts without relaunching the app.
    func reopenAfterPermissionChange() {
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        isRunning = result == kIOReturnSuccess
        AppLog.log("HID manager reopened after permission change: \(isRunning ? "OK" : "FAILED")")
    }

    private func deviceAdded(_ device: IOHIDDevice) {
        if !devices.contains(where: { $0 === device }) {
            devices.append(device)
        }
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
        AppLog.log("Jabra HID interface connected: \(product ?? "unknown") (\(devices.count) total)")

        // Log the writable elements once, so we know which LEDs this unit has.
        if AppConfig.debug, let all = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] {
            let outputs = all
                .filter { IOHIDElementGetType($0) == kIOHIDElementTypeOutput }
                .map { "0x\(String(IOHIDElementGetUsagePage($0), radix: 16)):0x\(String(IOHIDElementGetUsage($0), radix: 16))" }
            debugLog("writable elements: \(outputs.joined(separator: " "))")
        }

        // Put the headset in "call active" mode so the mute button transmits.
        assertOffHook()
        if offHookTimer == nil {
            // Self-heal only: no USB traffic while the headset is off-hook.
            offHookTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                guard let self, self.lastHookValue == 0, !self.devices.isEmpty else { return }
                self.assertOffHook()
            }
        }
        NotificationCenter.default.post(name: .jabraDevicesChanged, object: nil)
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        devices.removeAll { $0 === device }
        AppLog.log("Jabra HID interface disconnected (\(devices.count) left)")
        NotificationCenter.default.post(name: .jabraDevicesChanged, object: nil)
    }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        debugLog("HID event page=0x\(String(page, radix: 16)) usage=0x\(String(usage, radix: 16)) value=\(intValue)")

        let now = Date()

        // With off-hook asserted, the mute button acts host-managed: it pulses
        // 0x2f 1-then-0 per press and expects the host to decide the state
        // (and reflect it back via the mute LED). Toggle on the press edge only.
        if page == Self.telephonyPage && usage == Self.phoneMuteUsage {
            if intValue != lastPhoneMuteValue {
                lastPhoneMuteValue = intValue
                if intValue != 0, now.timeIntervalSince(lastTrigger) > 0.25 {
                    lastTrigger = now
                    debugLog("mute button pressed")
                    DispatchQueue.main.async { self.onMuteTapped?() }
                }
            }
            return
        }

        // Hook switch: 0 -> 1 is just the headset acknowledging our off-hook
        // assertion. 1 -> 0 means the headset dropped the "call", which only
        // happens when the user presses the middle button. Re-assert off-hook
        // shortly after so the mute button keeps transmitting.
        if page == Self.telephonyPage && usage == Self.hookSwitchUsage {
            if intValue != lastHookValue {
                let wasOffHook = lastHookValue != 0
                lastHookValue = intValue
                if wasOffHook && intValue == 0 && now >= suppressHookUntil {
                    if now.timeIntervalSince(lastPlayTrigger) > 0.25 {
                        lastPlayTrigger = now
                        debugLog("middle button pressed (hook switch)")
                        DispatchQueue.main.async { self.onPlayTapped?() }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        self?.assertOffHook()
                    }
                }
            }
            return
        }

        // Momentary buttons below: react on press only, ignore release.
        guard intValue != 0 else { return }

        if AppConfig.handleConsumerMute && page == Self.consumerPage && usage == Self.consumerMuteUsage {
            guard now.timeIntervalSince(lastTrigger) > 0.25 else { return }
            lastTrigger = now
            debugLog("mute button pressed (consumer mute)")
            DispatchQueue.main.async { self.onMuteTapped?() }
            return
        }

        if page == Self.consumerPage,
           usage == Self.playPauseUsage || usage == Self.playUsage || usage == Self.pauseUsage {
            guard now.timeIntervalSince(lastPlayTrigger) > 0.25 else { return }
            lastPlayTrigger = now
            debugLog("middle button pressed (play/pause)")
            DispatchQueue.main.async { self.onPlayTapped?() }
        }
    }

    // Best effort: mirror the mic state onto the headset's mute LED, if the
    // device exposes one as a standard HID LED element.
    func setMuteLED(on: Bool) {
        setLED(usage: Self.ledMuteUsage, on: on)
    }

    // Tell the headset a call is active. Jabra headsets only transmit the
    // mute button over USB while off-hook; idle presses are local-only.
    //
    // The handshake matters: after the device drops the call (hook input 0),
    // re-writing off-hook=1 is ignored as stale state. The host must first
    // acknowledge with off-hook=0, then raise it again to start a new "call".
    func assertOffHook() {
        if lastHookValue != 0 {
            // Device already off-hook; refresh the state.
            setLED(usage: Self.ledOffHookUsage, on: true)
        } else {
            debugLog("re-establishing call mode (off-hook pulse)")
            setLED(usage: Self.ledOffHookUsage, on: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.setLED(usage: Self.ledOffHookUsage, on: true)
            }
        }
    }

    // Return the headset to idle when the app quits, so it isn't left
    // believing a call is active with nobody listening.
    func releaseOffHook() {
        suppressHookUntil = Date().addingTimeInterval(5)
        setLED(usage: Self.ledMuteUsage, on: false)
        setLED(usage: Self.ledOffHookUsage, on: false)
    }

    // System sleep: hang up gracefully so the headset idles overnight.
    func prepareForSleep() {
        debugLog("system sleeping; releasing off-hook")
        suppressHookUntil = Date().addingTimeInterval(30)
        releaseOffHook()
    }

    // Wake: re-arm call mode after the USB stack settles.
    func wake() {
        debugLog("system woke; re-arming call mode")
        suppressHookUntil = Date().addingTimeInterval(5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.assertOffHook()
        }
    }

    private func setLED(usage: UInt32, on: Bool) {
        let matching: [String: Any] = [
            kIOHIDElementUsagePageKey: Int(Self.ledPage),
            kIOHIDElementUsageKey: Int(usage),
        ]
        for device in devices {
            guard let elements = IOHIDDeviceCopyMatchingElements(device, matching as CFDictionary, 0) as? [IOHIDElement],
                  !elements.isEmpty else { continue }
            for element in elements {
                let value = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, mach_absolute_time(), on ? 1 : 0)
                let result = IOHIDDeviceSetValue(device, element, value)
                if result != kIOReturnSuccess {
                    AppLog.log("LED write failed (usage 0x\(String(usage, radix: 16)), 0x\(String(UInt32(bitPattern: result), radix: 16)))")
                }
            }
        }
    }
}

extension Notification.Name {
    static let jabraDevicesChanged = Notification.Name("JabraMicMute.devicesChanged")
}

// MARK: - Desktop overlay HUD (like the system volume bezel)

final class MuteHUD {
    private let panel: NSPanel
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hideTimer: Timer?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 17
        effect.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 16, weight: .semibold)
        iconView.imageScaling = .scaleProportionallyUpOrDown

        let stack = NSStackView(views: [iconView, label])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),
        ])
        panel.contentView = effect
    }

    func show(muted: Bool) {
        let symbol = muted ? "mic.slash.fill" : "mic.fill"
        let color: NSColor = muted ? .systemRed : .systemGreen
        let config = NSImage.SymbolConfiguration(pointSize: 30, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        label.stringValue = muted ? "Microphone Muted" : "Microphone On"

        position()
        hideTimer?.invalidate()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                self.panel.animator().alphaValue = 0
            }, completionHandler: {
                self.panel.orderOut(nil)
            })
        }
    }

    private func position() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let x = frame.midX - size.width / 2
        let y = frame.minY + frame.height * 0.12
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - App delegate / menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let mic = MicMuteController()
    private let jabra = JabraButtonListener()
    private let hud = MuteHUD()
    private var lastMuted: Bool?
    private var ledSyncedMuted: Bool?
    private var retryTimer: Timer?
    private var permissionPollTimer: Timer?

    private var inputMonitoringGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    private var deviceInfoItem: NSMenuItem!
    private var jabraStatusItem: NSMenuItem!
    private var muteItem: NSMenuItem!
    private var permissionItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    func applicationWillTerminate(_ notification: Notification) {
        jabra.releaseOffHook()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppLog.log("--- app launched ---")
        buildStatusItem()

        mic.onChange = { [weak self] in self?.refreshUI() }
        jabra.onMuteTapped = { [weak self] in self?.mic.toggle() }
        jabra.onPlayTapped = { [weak self] in self?.handleMiddleButton() }
        NotificationCenter.default.addObserver(
            forName: .jabraDevicesChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.ledSyncedMuted = nil // re-sync LED on (re)connect
            self?.refreshUI()
        }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.jabra.prepareForSleep()
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ledSyncedMuted = nil
            self?.jabra.wake()
            self?.refreshUI()
        }

        startListening()
        refreshUI()
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let menu = NSMenu()
        deviceInfoItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        deviceInfoItem.isEnabled = false
        menu.addItem(deviceInfoItem)

        jabraStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        jabraStatusItem.isEnabled = false
        menu.addItem(jabraStatusItem)

        menu.addItem(.separator())

        muteItem = NSMenuItem(title: "Mute Microphone", action: #selector(toggleMute), keyEquivalent: "m")
        muteItem.target = self
        menu.addItem(muteItem)

        menu.addItem(.separator())

        permissionItem = NSMenuItem(title: "Grant Input Monitoring…", action: #selector(openInputMonitoringSettings), keyEquivalent: "")
        permissionItem.target = self
        menu.addItem(permissionItem)

        let logMenuItem = NSMenuItem(title: "Open Log File", action: #selector(openLog), keyEquivalent: "")
        logMenuItem.target = self
        menu.addItem(logMenuItem)

        loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        let quit = NSMenuItem(title: "Quit Jabra Mic Mute", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func startListening() {
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let accessText = access == kIOHIDAccessTypeGranted ? "granted"
            : access == kIOHIDAccessTypeDenied ? "DENIED" : "not determined"
        AppLog.log("input monitoring access: \(accessText)")
        if access != kIOHIDAccessTypeGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        if !jabra.start() {
            scheduleOpenRetry()
        }
        // Opening can succeed while Input Monitoring is denied, but button
        // events silently never arrive. Treat missing permission as the
        // problem it is: tell the user and watch for the grant.
        if !inputMonitoringGranted {
            showPermissionAlert()
            schedulePermissionPoll()
        }
    }

    private func schedulePermissionPoll() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, self.inputMonitoringGranted else { return }
            self.permissionPollTimer?.invalidate()
            self.permissionPollTimer = nil
            AppLog.log("input monitoring granted; reconnecting to headset")
            self.jabra.reopenAfterPermissionChange()
            self.refreshUI()
        }
    }

    private func scheduleOpenRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.jabra.retryOpen() {
                self.retryTimer?.invalidate()
                self.retryTimer = nil
                self.refreshUI()
            }
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Input Monitoring permission needed"
        alert.informativeText = """
        Jabra Mic Mute needs Input Monitoring access to see the headset's buttons.

        In System Settings → Privacy & Security → Input Monitoring, turn ON \
        "Jabra Mic Mute". The app reconnects by itself once you grant it.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openInputMonitoringSettings()
        }
    }

    // Red rounded badge with a white slashed mic; unmistakable in the menu bar.
    private func mutedStatusIcon() -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: "Microphone muted")?
                .withSymbolConfiguration(config) {
                let s = symbol.size
                symbol.draw(
                    at: NSPoint(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2),
                    from: .zero, operation: .sourceOver, fraction: 1
                )
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private func refreshUI() {
        let muted = mic.isMuted

        if let button = statusItem.button {
            if muted {
                button.image = mutedStatusIcon()
            } else {
                let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Microphone on")
                image?.isTemplate = true
                button.image = image
            }
            button.toolTip = muted ? "Microphone muted" : "Microphone on"
        }

        deviceInfoItem.title = "Input: \(mic.deviceName())"
        if !inputMonitoringGranted {
            jabraStatusItem.title = "Jabra buttons: NO PERMISSION (Input Monitoring)"
        } else {
            jabraStatusItem.title = jabra.connectedDeviceCount > 0
                ? "Jabra headset: connected"
                : "Jabra headset: not detected"
        }
        muteItem.state = muted ? .on : .off
        permissionItem.isHidden = inputMonitoringGranted && jabra.isRunning
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off

        // Overlay bezel on actual state changes (not on startup or unrelated refreshes).
        if let last = lastMuted, last != muted {
            hud.show(muted: muted)
        }
        lastMuted = muted

        // Write the headset LED only when the state actually changed.
        if ledSyncedMuted != muted {
            ledSyncedMuted = muted
            jabra.setMuteLED(on: muted)
        }
    }

    @objc private func toggleMute() {
        mic.toggle()
    }

    // Middle button: launch Apple Music if it isn't running, otherwise
    // toggle play/pause in it.
    private func handleMiddleButton() {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty {
            openAppleMusic()
        } else {
            playPauseMusic()
        }
    }

    private func openAppleMusic() {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music")
            ?? URL(fileURLWithPath: "/System/Applications/Music.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        debugLog("opening Apple Music")
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error {
                AppLog.log("failed to open Apple Music: \(error.localizedDescription)")
            }
        }
    }

    private func playPauseMusic() {
        debugLog("toggling Music play/pause")
        var error: NSDictionary?
        NSAppleScript(source: "tell application \"Music\" to playpause")?
            .executeAndReturnError(&error)
        if let error {
            AppLog.log("Music playpause failed: \(error[NSAppleScript.errorMessage] ?? error)")
        }
    }

    @objc private func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(AppLog.url)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not update login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refreshUI()
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
