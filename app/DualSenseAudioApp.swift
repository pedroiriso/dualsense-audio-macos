import AppKit
import CoreAudio

private let dualSenseUID = "com.psgrok.DualSenseAudio.Headphones"

private func propertyAddress(_ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

private func deviceIDs() -> [AudioDeviceID] {
    var address = propertyAddress(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

private func stringProperty(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
    var address = propertyAddress(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
          let string = value?.takeUnretainedValue() else { return nil }
    return string as String
}

private func device(withUID uid: String) -> AudioDeviceID? {
    deviceIDs().first { stringProperty($0, kAudioDevicePropertyDeviceUID) == uid }
}

private func defaultOutput() -> AudioDeviceID? {
    var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr ? id : nil
}

@discardableResult
private func setDefaultOutput(_ id: AudioDeviceID) -> Bool {
    var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
    var value = id
    let size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &value) == noErr
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status = NSMenuItem(title: "Buscando DualSense…", action: nil, keyEquivalent: "")
    private let toggle = NSMenuItem(title: "Activar audio", action: #selector(toggleAudio), keyEquivalent: "")
    private var timer: Timer?
    private var active = false
    private var previousUID: String?
    private var restoreAttempted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        toggle.target = self
        let menu = NSMenu()
        menu.addItem(status)
        menu.addItem(toggle)
        menu.addItem(.separator())
        let sound = NSMenuItem(title: "Abrir configuración de sonido…", action: #selector(openSoundSettings), keyEquivalent: "")
        sound.target = self
        menu.addItem(sound)
        let diagnostics = NSMenuItem(title: "Copiar diagnóstico", action: #selector(copyDiagnostics), keyEquivalent: "")
        diagnostics.target = self
        menu.addItem(diagnostics)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Salir y restaurar audio", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        refresh(autoActivate: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh(autoActivate: true) }
    }

    private func refresh(autoActivate: Bool) {
        let available = device(withUID: dualSenseUID) != nil
        let selected = defaultOutput().flatMap { stringProperty($0, kAudioDevicePropertyDeviceUID) } == dualSenseUID
        active = selected
        if selected {
            status.title = "DualSense conectado · 48 kHz"
            toggle.title = "Desactivar y restaurar salida"
            statusItem.button?.image = NSImage(systemSymbolName: "headphones.circle.fill", accessibilityDescription: "DualSense activo")
        } else if available {
            status.title = "DualSense disponible"
            toggle.title = "Activar audio"
            statusItem.button?.image = NSImage(systemSymbolName: "headphones.circle", accessibilityDescription: "DualSense disponible")
            if autoActivate && !restoreAttempted { activate() }
        } else {
            status.title = "DualSense no conectado"
            toggle.title = "Activar audio"
            statusItem.button?.image = NSImage(systemSymbolName: "headphones.slash", accessibilityDescription: "DualSense desconectado")
        }
        toggle.isEnabled = available || active
    }

    private func activate() {
        guard let target = device(withUID: dualSenseUID) else { return }
        if previousUID == nil, let current = defaultOutput() {
            previousUID = stringProperty(current, kAudioDevicePropertyDeviceUID)
        }
        restoreAttempted = false
        _ = setDefaultOutput(target)
        refresh(autoActivate: false)
    }

    private func restore() {
        restoreAttempted = true
        if let uid = previousUID, let previous = device(withUID: uid) { _ = setDefaultOutput(previous) }
        previousUID = nil
        active = false
        refresh(autoActivate: false)
    }

    @objc private func toggleAudio() { active ? restore() : activate() }

    @objc private func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    @objc private func copyDiagnostics() {
        let output = defaultOutput().flatMap { stringProperty($0, kAudioDevicePropertyDeviceUID) } ?? "unknown"
        let text = "DualSense available=\(device(withUID: dualSenseUID) != nil) active=\(output == dualSenseUID) defaultUID=\(output)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status.title = "Diagnóstico copiado"
    }

    @objc private func quit() {
        restore()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) { restore() }
}

@main
struct DualSenseAudioMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
