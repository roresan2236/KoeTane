import AppKit

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let mainMenu = NSMenu()
        mainMenu.addItem(submenuItem(appMenu()))
        mainMenu.addItem(submenuItem(editMenu()))
        let windowMenu = NSMenu(title: L("ウインドウ", "Window"))
        windowMenu.addItem(withTitle: L("閉じる", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("拡大／縮小", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fullScreen = windowMenu.addItem(withTitle: L("フルスクリーン", "Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        mainMenu.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu
        let help = NSMenu(title: L("ヘルプ", "Help"))
        help.addItem(withTitle: L("使い方・開発を応援する…", "Guide & Support…"), action: #selector(AppDelegate.openGuide), keyEquivalent: "")
        mainMenu.addItem(submenuItem(help))
        NSApp.helpMenu = help
        return mainMenu
    }

    private static func submenuItem(_ menu: NSMenu, title: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "KoeTane")
        menu.addItem(withTitle: L("KoeTane について", "About KoeTane"),
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        #if KOETANE_RELEASE
        let updates = AppUpdates.shared.makeMenu()
        menu.addItem(submenuItem(updates, title: updates.title))
        #endif
        menu.addItem(.separator())
        if UserDefaults.standard.bool(forKey: "configured") {
            menu.addItem(withTitle: L("設定…", "Settings…"), action: #selector(AppDelegate.openPreferences), keyEquivalent: ",")
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: L("KoeTane を隠す", "Hide KoeTane"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = menu.addItem(withTitle: L("ほかを隠す", "Hide Others"),
                                      action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: L("すべてを表示", "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("KoeTane を終了", "Quit KoeTane"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: L("編集", "Edit"))
        menu.addItem(withTitle: L("取り消す", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: L("やり直す", "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: L("カット", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: L("コピー", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: L("ペースト", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: L("すべてを選択", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(submenuItem(findMenu(), title: L("検索", "Find")))
        return menu
    }

    /// 入力欄の検索バー（usesFindBar）を開く・操作する項目。tag で操作の種類を選ぶ。
    private static func findMenu() -> NSMenu {
        let menu = NSMenu(title: L("検索", "Find"))
        let items: [(String, String, NSEvent.ModifierFlags, NSTextFinder.Action)] = [
            (L("検索…", "Find…"), "f", [.command], .showFindInterface),
            (L("検索と置換…", "Find and Replace…"), "f", [.command, .option], .showReplaceInterface),
            (L("次を検索", "Find Next"), "g", [.command], .nextMatch),
            (L("前を検索", "Find Previous"), "g", [.command, .shift], .previousMatch),
            (L("選択部分で検索", "Use Selection for Find"), "e", [.command], .setSearchString),
        ]
        for (title, key, modifiers, action) in items {
            let item = menu.addItem(withTitle: title, action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = action.rawValue
        }
        return menu
    }
}
