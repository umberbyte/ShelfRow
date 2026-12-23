import Foundation
import SwiftUI
import Testing
@testable import ShelfRow

@MainActor
struct SyncLampTests {
    /// Sending and receiving overlap, and the first to finish must not put the
    /// lamp out.
    @Test func staysLitUntilEveryExchangeHasEnded() {
        var exchanges = CloudExchanges()
        let sending = UUID(), receiving = UUID()
        exchanges.record(sending, hasEnded: false)
        exchanges.record(receiving, hasEnded: false)
        exchanges.record(sending, hasEnded: true)
        let whileReceiving = exchanges.isActive
        exchanges.record(receiving, hasEnded: true)
        #expect(whileReceiving)
        #expect(!exchanges.isActive)
    }

    @Test func anEndWithoutABeginningLeavesItOff() {
        var exchanges = CloudExchanges()
        exchanges.record(UUID(), hasEnded: true)
        #expect(!exchanges.isActive)
    }

    @Test func syncingIsSaidBeforeUpdating() {
        #expect(SyncLampStatus(isExchanging: true, isReadingLibrary: true) == .syncing)
        #expect(SyncLampStatus(isExchanging: false, isReadingLibrary: true) == .updating)
        #expect(!SyncLampStatus(isExchanging: false, isReadingLibrary: false).isLit)
    }

    /// Lit, it is unmistakably red; unlit, it is dark.
    @Test func theLampLooksRedOnlyWhenLit() throws {
        func center(isLit: Bool) throws -> NSColor {
            let renderer = ImageRenderer(content: SyncLamp(isLit: isLit, diameter: 40))
            let image = try #require(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 6 / 10)
            return try #require(color?.usingColorSpace(.deviceRGB))
        }
        let lit = try center(isLit: true), unlit = try center(isLit: false)
        #expect(lit.redComponent > 0.8 && lit.greenComponent < 0.7)
        #expect(unlit.redComponent < 0.5)
    }
}
