import AppKit

/// Rozměry výřezu (notche) a okna, které ho překrývá.
struct NotchGeometry {
    let screen: NSScreen
    let notchSize: CGSize
    /// Velikost okna – dost velká, aby se do ní vešel rozbalený stav.
    let windowSize = CGSize(width: 1040, height: 340)
    let expandedSize = CGSize(width: 900, height: 152)

    /// Vybere monitor podle nastavení (víc monitorů): s výřezem / hlavní / pod kurzorem.
    static func targetScreen(mode: String = AppSettings.shared.displayMode) -> NSScreen {
        let all = NSScreen.screens
        guard !all.isEmpty else { return NSScreen.main! }
        switch mode {
        case "main": return all[0]
        case "mouse":
            let p = NSEvent.mouseLocation
            return all.first { NSMouseInRect(p, $0.frame, false) } ?? all[0]
        default: return all.first { $0.safeAreaInsets.top > 0 } ?? all[0]
        }
    }

    static func detect(on target: NSScreen? = nil) -> NotchGeometry {
        let screen = target ?? targetScreen()
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            return NotchGeometry(screen: screen, notchSize: CGSize(width: width, height: top))
        }
        // Monitor bez notche – simulujeme ostrůvek vysoký jako horní lišta.
        let bar = screen.frame.maxY - screen.visibleFrame.maxY
        return NotchGeometry(screen: screen, notchSize: CGSize(width: 200, height: bar > 20 && bar < 50 ? bar : 32))
    }

    /// Frame okna v souřadnicích obrazovky (origin vlevo dole).
    var windowFrame: CGRect {
        let f = screen.frame
        return CGRect(x: f.midX - windowSize.width / 2,
                      y: f.maxY - windowSize.height,
                      width: windowSize.width,
                      height: windowSize.height)
    }

    /// Obdélník sbaleného notche v souřadnicích obrazovky.
    var collapsedRect: CGRect {
        let f = screen.frame
        return CGRect(x: f.midX - notchSize.width / 2, y: f.maxY - notchSize.height,
                      width: notchSize.width, height: notchSize.height)
    }

    var expandedRect: CGRect { expandedRect(height: expandedSize.height) }
    func expandedRect(height: CGFloat) -> CGRect {
        let f = screen.frame
        return CGRect(x: f.midX - expandedSize.width / 2, y: f.maxY - height, width: expandedSize.width, height: height)
    }
}
