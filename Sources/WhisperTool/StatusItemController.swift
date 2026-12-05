#if os(macOS)
import AppKit
import WhisperCore

/// The menu-bar icon and its menu. The menu is rebuilt each time it opens,
/// so it always reflects current state and nothing updates in the
/// background.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let model: AppModel
    private let openSettings: @MainActor () -> Void

    init(model: AppModel, openSettings: @escaping @MainActor () -> Void) {
        self.model = model
        self.openSettings = openSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        update()
    }

    /// Refreshes the icon. Call when dictation state or setup state changes.
    func update() {
        let symbol: String
        let description: String
        switch model.dictationState {
        case .recording:
            symbol = "mic.fill"
            description = "Whisper Tool: listening"
        case .transcribing:
            symbol = "ellipsis.circle"
            description = "Whisper Tool: transcribing"
        case .idle:
            symbol = model.needsSetup ? "waveform.badge.exclamationmark" : "waveform"
            description = "Whisper Tool"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: description)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = model.statusLine
    }

    // MARK: - NSMenuDelegate

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuild(menu) }
    }

    private func rebuild(_ menu: NSMenu) {
        model.refreshPermissions()
        menu.removeAllItems()

        let status = NSMenuItem(title: model.statusLine, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        if model.needsSetup {
            menu.addItem(item("Finish Setup…", action: #selector(showSettings)))
        }

        menu.addItem(.separator())
        menu.addItem(languageMenuItem())
        menu.addItem(.separator())
        menu.addItem(item("Settings…", action: #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Whisper Tool", action: #selector(quit), key: "q"))
    }

    /// Quick language switch: the featured languages, plus the current one
    /// if it's something else. The full list lives in Settings.
    private func languageMenuItem() -> NSMenuItem {
        let current = model.settings.language
        let parent = NSMenuItem(title: "Language: \(current.shortName)", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        var languages = [Language.auto] + Language.featured
        if !languages.contains(current) { languages.append(current) }
        for language in languages {
            let entry = item(language.name, action: #selector(selectLanguage(_:)))
            entry.representedObject = language.code
            entry.state = language == current ? .on : .off
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        submenu.addItem(item("More Languages…", action: #selector(showSettings)))
        parent.submenu = submenu
        return parent
    }

    private func item(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        model.settings.languageCode = code
    }

    @objc private func showSettings() {
        openSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
#endif
