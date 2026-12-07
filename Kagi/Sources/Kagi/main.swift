import Foundation
import AppKit
import AudioToolbox
import CoreAudio
import CoreImage
import HAP
import Quartz

// MARK: - Configuration & Logging

let appSupportDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Kagi")

func loadOrCreateSetupCode() -> String {
    let codeURL = appSupportDir.appendingPathComponent("setup_code.txt")
    if let existing = try? String(contentsOf: codeURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
       existing.count == 10 {
        return existing
    }
    // Generate a random 8-digit HomeKit setup code (XXX-XX-XXX), avoiding trivial sequences
    let forbidden: Set<String> = [
        "000-00-000", "111-11-111", "222-22-222", "333-33-333",
        "444-44-444", "555-55-555", "666-66-666", "777-77-777",
        "888-88-888", "999-99-999", "123-45-678", "876-54-321"
    ]
    var code: String
    repeat {
        let p1 = Int.random(in: 0...999)
        let p2 = Int.random(in: 0...99)
        let p3 = Int.random(in: 0...999)
        code = String(format: "%03d-%02d-%03d", p1, p2, p3)
    } while forbidden.contains(code)

    try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
    try? code.write(to: codeURL, atomically: true, encoding: .utf8)
    return code
}

let homeKitSetupCode = loadOrCreateSetupCode()
let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
let hostDisplayName = Host.current().localizedName ?? "Mac"
let maxLogFileSizeBytes: UInt64 = 5 * 1024 * 1024 // 5 MB

let logFileURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Kagi.log")

func log(_ message: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
    print(message)
    guard let data = line.data(using: .utf8) else { return }

    let fm = FileManager.default
    let logDir = logFileURL.deletingLastPathComponent()
    try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)

    if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
       let size = attrs[.size] as? UInt64,
       size >= maxLogFileSizeBytes {
        let backupURL = logFileURL.appendingPathExtension("1")
        try? fm.removeItem(at: backupURL)
        try? fm.moveItem(at: logFileURL, to: backupURL)
    }

    if fm.fileExists(atPath: logFileURL.path),
       let handle = try? FileHandle(forWritingTo: logFileURL) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: logFileURL)
    }
}

// MARK: - macOS System Helpers

func lockMac() {
    typealias LockFn = @convention(c) () -> Void
    let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
    guard let handle = dlopen(path, RTLD_NOW),
          let sym = dlsym(handle, "SACLockScreenImmediate") else {
        print("[Kagi] Gagal memuat SACLockScreenImmediate")
        return
    }
    let fn = unsafeBitCast(sym, to: LockFn.self)
    fn()
}

func isMacLocked() -> Bool {
    guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any],
          let locked = dict["CGSSessionScreenIsLocked"] as? Bool else {
        return false
    }
    return locked
}

func setNightShift(_ enabled: Bool) {
    let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
    guard dlopen(path, RTLD_NOW) != nil,
          let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else {
        print("[Kagi] Gagal memuat CBBlueLightClient")
        return
    }
    let client = cls.init()
    let sel = NSSelectorFromString("setEnabled:")
    if client.responds(to: sel) {
        let imp = client.method(for: sel)
        typealias SetEnabledFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(imp, to: SetEnabledFn.self)
        fn(client, sel, enabled)
    }
}

func setBrightness(_ level: Float) {
    typealias SetBrightnessFn = @convention(c) (UInt32, Float) -> Int32
    let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    guard let handle = dlopen(path, RTLD_NOW),
          let sym = dlsym(handle, "DisplayServicesSetBrightness") else {
        return
    }
    let fn = unsafeBitCast(sym, to: SetBrightnessFn.self)
    _ = fn(CGMainDisplayID(), max(0.0, min(1.0, level)))
}

func getBrightness() -> Int {
    typealias GetBrightnessFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    guard let handle = dlopen(path, RTLD_NOW),
          let sym = dlsym(handle, "DisplayServicesGetBrightness") else {
        return 85
    }
    let fn = unsafeBitCast(sym, to: GetBrightnessFn.self)
    var val: Float = 0.85
    _ = fn(CGMainDisplayID(), &val)
    return Int(round(val * 100))
}

func defaultOutputDeviceID() -> AudioDeviceID? {
    var deviceID = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &size,
        &deviceID
    )
    return status == noErr ? deviceID : nil
}

func setVolume(_ level: Int) {
    guard let deviceID = defaultOutputDeviceID() else { return }
    var vol = Float32(max(0, min(100, level))) / 100.0
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    let size = UInt32(MemoryLayout<Float32>.size)
    AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &vol)
}

func setMute(_ muted: Bool) {
    guard let deviceID = defaultOutputDeviceID() else { return }
    var muteVal: UInt32 = muted ? 1 : 0
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    let size = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &muteVal)
}

func getVolumeAndMute() -> (volume: Int, muted: Bool) {
    guard let deviceID = defaultOutputDeviceID() else { return (50, false) }

    var vol: Float32 = 0.5
    var volSize = UInt32(MemoryLayout<Float32>.size)
    var volAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    if AudioObjectGetPropertyData(deviceID, &volAddress, 0, nil, &volSize, &vol) != noErr {
        vol = 0.5
    }

    var muteVal: UInt32 = 0
    var muteSize = UInt32(MemoryLayout<UInt32>.size)
    var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    if AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &muteSize, &muteVal) != noErr {
        muteVal = 0
    }

    return (Int(round(vol * 100)), muteVal != 0)
}

// MARK: - HAP Accessories

try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
let storage = FileStorage(filename: appSupportDir.appendingPathComponent("configuration.json").path)

let lockAccessory = Accessory.LockMechanism(
    info: Service.Info(name: "Macbook Lock", serialNumber: "ML-001", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion)
)

let warmAccessory = Accessory.Lightbulb(
    info: Service.Info(name: "Mode Hangat", serialNumber: "ML-002", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion)
)

let brightnessAccessory = Accessory.Lightbulb(
    info: Service.Info(name: "Kecerahan Layar", serialNumber: "ML-003", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion),
    type: .monochrome,
    isDimmable: true
)

let caffeinateAccessory = Accessory.Lightbulb(
    info: Service.Info(name: "Keep Awake", serialNumber: "ML-004", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion)
)

let volumeAccessory = Accessory.Lightbulb(
    info: Service.Info(name: "Volume Mac", serialNumber: "ML-005", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion),
    type: .monochrome,
    isDimmable: true
)

let device = Device(
    bridgeInfo: Service.Info(name: "Kagi (\(hostDisplayName))", serialNumber: "KAGI-BRIDGE", manufacturer: "Kagi", model: hostDisplayName, firmwareRevision: appVersion),
    setupCode: .override(homeKitSetupCode),
    storage: storage,
    accessories: [lockAccessory, warmAccessory, brightnessAccessory, caffeinateAccessory, volumeAccessory]
)

var caffeinateProcess: Process?

class MacDelegate: DeviceDelegate {
    func characteristic<T>(
        _ characteristic: GenericCharacteristic<T>,
        ofService service: Service,
        ofAccessory accessory: Accessory,
        didChangeValue newValue: T?
    ) {
        log("[Kagi] \(accessory.info.name.value ?? "") -> \(String(describing: newValue))")
        if characteristic === lockAccessory.lockMechanism.lockTargetState,
           let target = newValue as? Enums.LockTargetState {
            if target == .secured {
                log("[Kagi] Mengunci Mac...")
                lockMac()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    lockAccessory.lockMechanism.lockCurrentState.value = .secured
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    lockAccessory.lockMechanism.lockTargetState.value = .secured
                }
            }
        } else if characteristic === warmAccessory.lightbulb.powerState,
                  let on = newValue as? Bool {
            log("[Kagi] Mode Hangat: \(on ? "ON" : "OFF")")
            setNightShift(on)
        } else if characteristic === brightnessAccessory.lightbulb.powerState,
                  let on = newValue as? Bool {
            let target = on ? Float(brightnessAccessory.lightbulb.brightness?.value ?? 85) / 100.0 : 0.1
            log("[Kagi] Layar: \(on ? "ON" : "Redup")")
            setBrightness(target)
        } else if characteristic === brightnessAccessory.lightbulb.brightness,
                  let pct = newValue as? Int {
            log("[Kagi] Brightness: \(pct)%")
            setBrightness(Float(pct) / 100.0)
        } else if characteristic === caffeinateAccessory.lightbulb.powerState,
                  let on = newValue as? Bool {
            if on && caffeinateProcess == nil {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
                proc.arguments = ["-d", "-i"]
                try? proc.run()
                caffeinateProcess = proc
                log("[Kagi] Keep Awake: ON")
            } else if !on, let proc = caffeinateProcess {
                proc.terminate()
                caffeinateProcess = nil
                log("[Kagi] Keep Awake: OFF")
            }
        } else if characteristic === volumeAccessory.lightbulb.powerState,
                  let on = newValue as? Bool {
            log("[Kagi] Speaker: \(on ? "UNMUTED" : "MUTED")")
            setMute(!on)
        } else if characteristic === volumeAccessory.lightbulb.brightness,
                  let vol = newValue as? Int {
            log("[Kagi] Volume: \(vol)%")
            setVolume(vol)
        }
    }
}

let delegate = MacDelegate()
device.delegate = delegate

brightnessAccessory.lightbulb.brightness?.value = getBrightness()
brightnessAccessory.lightbulb.powerState.value = (brightnessAccessory.lightbulb.brightness?.value ?? 85) > 0

let initialAudio = getVolumeAndMute()
volumeAccessory.lightbulb.brightness?.value = initialAudio.volume
volumeAccessory.lightbulb.powerState.value = !initialAudio.muted

let server = try Server(device: device)

// Sinkronisasi status Lock & Brightness setiap 3 detik
Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
    let locked = isMacLocked()
    let currentLock: Enums.LockCurrentState = locked ? .secured : .unsecured
    let targetLock: Enums.LockTargetState = locked ? .secured : .unsecured
    if lockAccessory.lockMechanism.lockCurrentState.value != currentLock {
        lockAccessory.lockMechanism.lockCurrentState.value = currentLock
        lockAccessory.lockMechanism.lockTargetState.value = targetLock
    }

    let pct = getBrightness()
    if abs((brightnessAccessory.lightbulb.brightness?.value ?? 85) - pct) >= 2 {
        brightnessAccessory.lightbulb.brightness?.value = pct
        brightnessAccessory.lightbulb.powerState.value = pct > 0
    }

    let audio = getVolumeAndMute()
    if abs((volumeAccessory.lightbulb.brightness?.value ?? 50) - audio.volume) >= 2 {
        volumeAccessory.lightbulb.brightness?.value = audio.volume
    }
    if volumeAccessory.lightbulb.powerState.value != !audio.muted {
        volumeAccessory.lightbulb.powerState.value = !audio.muted
    }
}

print("=== Kagi Bridge (Pure Swift) berjalan ===")
print("PIN Pairing Apple Home : \(homeKitSetupCode)")

// MARK: - Native Menu Bar GUI & LaunchAgent Auto-Start

let launchAgentLabel = "com.rizki.kagi"
let launchAgentURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")

func isAutoStartEnabled() -> Bool {
    FileManager.default.fileExists(atPath: launchAgentURL.path)
}

func toggleAutoStart() {
    if isAutoStartEnabled() {
        try? FileManager.default.removeItem(at: launchAgentURL)
    } else {
        let execPath = CommandLine.arguments[0]
        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": true
        ]
        let dir = launchAgentURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        (plist as NSDictionary).write(to: launchAgentURL, atomically: true)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var autoStartItem: NSMenuItem!
    var qrWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "lock.laptopcomputer", accessibilityDescription: "MacLock")

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Kagi: Aktif", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "PIN HomeKit: \(homeKitSetupCode)", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())

        let qrItem = NSMenuItem(title: "Tampilkan QR Code Pairing", action: #selector(onShowQRCode), keyEquivalent: "p")
        qrItem.target = self
        menu.addItem(qrItem)

        autoStartItem = NSMenuItem(title: "Auto-Start saat Login", action: #selector(onToggleAutoStart), keyEquivalent: "")
        autoStartItem.target = self
        autoStartItem.state = isAutoStartEnabled() ? .on : .off
        menu.addItem(autoStartItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Keluar", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc func onShowQRCode() {
        if qrWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 320),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = "Scan di Apple Home"
            win.center()
            win.isReleasedWhenClosed = false

            let imageView = NSImageView(frame: NSRect(x: 20, y: 50, width: 240, height: 240))
            if let data = device.setupURI.data(using: .utf8),
               let filter = CIFilter(name: "CIQRCodeGenerator") {
                filter.setValue(data, forKey: "inputMessage")
                filter.setValue("M", forKey: "inputCorrectionLevel")
                if let output = filter.outputImage {
                    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
                    let rep = NSCIImageRep(ciImage: scaled)
                    let nsImage = NSImage(size: rep.size)
                    nsImage.addRepresentation(rep)
                    imageView.image = nsImage
                }
            }

            let label = NSTextField(labelWithString: "PIN: \(homeKitSetupCode)")
            label.frame = NSRect(x: 20, y: 15, width: 240, height: 24)
            label.alignment = .center

            win.contentView?.addSubview(imageView)
            win.contentView?.addSubview(label)
            qrWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        qrWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func onToggleAutoStart() {
        toggleAutoStart()
        autoStartItem.state = isAutoStartEnabled() ? .on : .off
    }

    @objc func onQuit() {
        caffeinateProcess?.terminate()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.run()
