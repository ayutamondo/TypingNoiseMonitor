import AppKit
import CoreGraphics
import Foundation
import IOKit.hid

final class KeyboardMonitor {
    private var manager: IOHIDManager?
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var globalKeyMonitor: Any?
    private var keyDownCounterTimer: Timer?
    private var lastKeyDownCount: UInt32 = 0
    private var lastKeyDownCounterPollUptime: TimeInterval = 0
    private var lastAppKitKeyDownUptime: TimeInterval = 0
    private var didRequestInputMonitoringAccess = false
    var onKeyDown: ((KeystrokeEvent) -> Void)?
    var onDevicesChanged: (([KeyboardDeviceDescriptor]) -> Void)?
    var onPermissionChanged: ((InputPermissionState) -> Void)?

    private(set) var devices: [KeyboardDeviceDescriptor] = [] {
        didSet { onDevicesChanged?(devices) }
    }

    var permissionState: InputPermissionState {
        // Some macOS versions report a stale false value from the preflight
        // API after Input Monitoring has been enabled. A successfully-created
        // listen-only event tap is the definitive runtime check.
        if eventTap != nil || globalKeyMonitor != nil || CGPreflightListenEventAccess() { return .granted }
        return didRequestInputMonitoringAccess ? .denied : .unknown
    }

    func requestInputMonitoringAccess() {
        didRequestInputMonitoringAccess = true
        _ = CGRequestListenEventAccess()
        onPermissionChanged?(permissionState)
    }

    func start() {
        guard manager == nil else {
            refreshDevices()
            return
        }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        let keyboardMatch: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: 0x01, // Generic Desktop
            kIOHIDDeviceUsageKey as String: 0x06      // Keyboard
        ]
        IOHIDManagerSetDeviceMatching(manager, keyboardMatch as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.refreshDevices()
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.refreshDevices()
        }, context)

        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.handle(value: value)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            self.manager = nil
            devices = []
            startEventTap()
            onPermissionChanged?(permissionState)
            return
        }

        refreshDevices()
        onPermissionChanged?(permissionState)
    }

    func stop() {
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        self.manager = nil
        stopEventTap()
        devices = []
    }

    func refreshDevices() {
        // Retrying here is essential after the person turns Input Monitoring on
        // in System Settings: a previous denied open leaves no usable manager.
        guard let manager else {
            start()
            return
        }

        guard let set = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            devices = []
            // A keyboard utility or a device-specific driver can make the HID
            // manager open successfully while exposing no keyboards. Continue
            // to observe macOS KeyDown timing so sound registration remains
            // available through the generic "global-keyboard" profile.
            startEventTap()
            return
        }
        let detected = set.map(descriptor(for:)).sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        devices = detected
        if detected.isEmpty {
            // NuPhy and other keyboards using configuration utilities may not
            // appear in IOHIDManager even with Input Monitoring granted.
            startEventTap()
        } else {
            stopEventTap()
        }
    }

    private func handle(value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        guard usagePage == 0x07 else { return } // Keyboard/Keypad page

        // HID reports a nonzero value on physical key down and zero on release.
        guard IOHIDValueGetIntegerValue(value) != 0 else { return }
        let device = IOHIDElementGetDevice(element)
        let descriptor = descriptor(for: device)

        let event = KeystrokeEvent(
            timestamp: ProcessInfo.processInfo.systemUptime,
            deviceID: descriptor.id
        )
        DispatchQueue.main.async { [weak self] in
            self?.onKeyDown?(event)
        }
    }

    private func startEventTap() {
        guard eventTap == nil else { return }

        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: keyboardEventTapCallback,
            userInfo: context
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, CFRunLoopMode.commonModes)
            eventTap = tap
            eventTapSource = source
            if let globalKeyMonitor {
                NSEvent.removeMonitor(globalKeyMonitor)
                self.globalKeyMonitor = nil
            }
            return
        }

        // Some keyboard configuration utilities own the lower-level HID path.
        // AppKit's global monitor observes the resulting macOS KeyDown event.
        if globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
                self?.handleAppKitKeyDown()
            }
        }
        startKeyDownCounter()
    }

    private func stopEventTap() {
        if let source = eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, CFRunLoopMode.commonModes)
        }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        keyDownCounterTimer?.invalidate()
        eventTapSource = nil
        eventTap = nil
        globalKeyMonitor = nil
        keyDownCounterTimer = nil
        lastKeyDownCount = 0
        lastKeyDownCounterPollUptime = 0
        lastAppKitKeyDownUptime = 0
    }

    private func startKeyDownCounter() {
        guard keyDownCounterTimer == nil else { return }

        lastKeyDownCount = CGEventSource.counterForEventType(
            .combinedSessionState,
            eventType: .keyDown
        )
        lastKeyDownCounterPollUptime = ProcessInfo.processInfo.systemUptime
        keyDownCounterTimer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
            guard let self else { return }
            let currentUptime = ProcessInfo.processInfo.systemUptime
            let previousPollUptime = self.lastKeyDownCounterPollUptime
            self.lastKeyDownCounterPollUptime = currentUptime
            let currentCount = CGEventSource.counterForEventType(
                .combinedSessionState,
                eventType: .keyDown
            )
            let previousCount = self.lastKeyDownCount
            self.lastKeyDownCount = currentCount
            guard currentCount > previousCount else { return }

            // If AppKit supplied this key event, it is already counted. The
            // counter is only a fallback for devices whose event delivery is
            // intercepted by a keyboard utility.
            guard ProcessInfo.processInfo.systemUptime - self.lastAppKitKeyDownUptime > 0.10 else { return }

            // This API exposes only a total event count, never key codes or text.
            // The counter can report several events in a 10ms poll interval.
            // Spread their timestamps across that interval instead of assigning
            // the same instant to every event; this prevents false 0ms bursts
            // in the speed report while retaining all detected key presses.
            let newEventCount = min(currentCount - previousCount, 8)
            let pollDuration = max(currentUptime - previousPollUptime, 0.001)
            for index in 0..<newEventCount {
                let fraction = Double(index + 1) / Double(newEventCount + 1)
                let estimatedTimestamp = previousPollUptime + pollDuration * fraction
                self.handleEventTapKeyDown(at: estimatedTimestamp)
            }
        }
    }

    private func handleAppKitKeyDown() {
        lastAppKitKeyDownUptime = ProcessInfo.processInfo.systemUptime
        handleEventTapKeyDown()
    }

    fileprivate func handleEventTapKeyDown(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // macOS may deny direct HID-device access even when Input Monitoring is
        // allowed. The event tap is the supported fallback; it intentionally
        // receives only the KeyDown timing, never the key code or text.
        let event = KeystrokeEvent(
            timestamp: timestamp,
            deviceID: devices.first?.id ?? "global-keyboard"
        )
        DispatchQueue.main.async { [weak self] in
            self?.onKeyDown?(event)
        }
    }

    private func descriptor(for device: IOHIDDevice) -> KeyboardDeviceDescriptor {
        let product = stringProperty(device, key: kIOHIDProductKey) ?? "Keyboard"
        let manufacturer = stringProperty(device, key: kIOHIDManufacturerKey)
        let transport = stringProperty(device, key: kIOHIDTransportKey)
        let serial = stringProperty(device, key: kIOHIDSerialNumberKey)
        let vendor = intProperty(device, key: kIOHIDVendorIDKey)
        let productID = intProperty(device, key: kIOHIDProductIDKey)
        let location = intProperty(device, key: kIOHIDLocationIDKey)

        let vendorPart = vendor.map(String.init) ?? "unknownVendor"
        let productPart = productID.map(String.init) ?? "unknownProduct"
        let stableID: String
        if let serial, !serial.isEmpty {
            stableID = "serial|\(vendorPart)|\(productPart)|\(serial)"
        } else if let location {
            stableID = "location|\(vendorPart)|\(productPart)|\(location)"
        } else {
            // Some Bluetooth/receiver keyboards expose neither serial nor location.
            // This keeps a useful per-model profile but cannot distinguish two identical units.
            stableID = "model|\(manufacturer ?? "")|\(product)|\(transport ?? "")|\(vendorPart)|\(productPart)"
        }

        return KeyboardDeviceDescriptor(
            id: stableID,
            productName: product,
            manufacturer: manufacturer,
            transport: transport,
            vendorID: vendor,
            productID: productID,
            locationID: location,
            serialNumber: serial
        )
    }

    private func stringProperty(_ device: IOHIDDevice, key: String) -> String? {
        IOHIDDeviceGetProperty(device, key as CFString) as? String
    }

    private func intProperty(_ device: IOHIDDevice, key: String) -> Int? {
        if let number = IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber {
            return number.intValue
        }
        return nil
    }
}

private func keyboardEventTapCallback(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .keyDown, let userInfo {
        Unmanaged<KeyboardMonitor>.fromOpaque(userInfo).takeUnretainedValue().handleEventTapKeyDown()
    }
    return Unmanaged.passUnretained(event)
}
