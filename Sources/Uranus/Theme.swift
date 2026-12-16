import SwiftUI
import AppKit

/// Uranus Clean 3-Color Palette (Apple Porcelain & Linear Light):
/// 1. Mineral Alabaster / Porcelain (#F5F5F8 canvas, #FFFFFF elevated cards)
/// 2. Sovereign Indigo (#5E6AD2) - Sole restrained modern accent
/// 3. Carbon Ink (#18181B) - Crisp neutral typography, monochrome icons & hairlines
enum UranusTheme {
    // MARK: - Core 3 Colors
    static let alabaster = Color(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 248.0 / 255.0)
    static let porcelain = Color(red: 255.0 / 255.0, green: 255.0 / 255.0, blue: 255.0 / 255.0)
    static let indigo = Color(red: 94.0 / 255.0, green: 106.0 / 255.0, blue: 210.0 / 255.0)
    static let ink = Color(red: 24.0 / 255.0, green: 24.0 / 255.0, blue: 27.0 / 255.0)

    // MARK: - Semantic Surface & Hierarchy
    static let panelFill = alabaster.opacity(0.92)
    static let insetSurface = porcelain.opacity(0.86)

    static let cardFillIdle = porcelain.opacity(0.94)
    static let cardFillHover = porcelain
    static let cardFillRunning = porcelain.opacity(0.98)

    static let tileFillIdle = ink.opacity(0.04)
    static let tileFillActive = indigo.opacity(0.105)

    static let borderOuter = ink.opacity(0.09)
    static let borderInnerHighlight = porcelain.opacity(0.92)
    static let borderCardIdle = ink.opacity(0.065)
    static let borderCardHover = indigo.opacity(0.36)
    static let borderCardRunning = indigo.opacity(0.24)

    static let textPrimary = ink.opacity(0.92)
    static let textSecondary = ink.opacity(0.50)
    static let textTertiary = ink.opacity(0.34)
    static let textAccent = indigo

    // MARK: - Locked Panel Dimensions & Motion Constants
    static let panelWidth: CGFloat = 348
    static let panelBaseHeight: CGFloat = 470
    static let shadowHorizontalPad: CGFloat = 22
    static let shadowTopPad: CGFloat = 6
    static let panelCanvasWidth: CGFloat = panelWidth + shadowHorizontalPad * 2
    static let panelCanvasHeight: CGFloat = 688
    static let panelCornerRadius: CGFloat = 18
    static let cardCornerRadius: CGFloat = 12.5

    static let hoverAnimation: Animation = .spring(response: 0.24, dampingFraction: 0.84)
    static let drawerAnimation: Animation = .spring(response: 0.34, dampingFraction: 0.86)
    static let routeAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    static let subtleFade: Animation = .easeOut(duration: 0.16)
}

enum Haptics {
    static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    static func align() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func level() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
