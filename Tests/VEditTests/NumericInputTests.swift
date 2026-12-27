import Foundation
import Testing
@testable import VEdit

@Suite struct NumericInputTests {
    private let percent = NumericInput(range: 0...1) { String(format: "%.0f %%", $0 * 100) }
    private let gain = NumericInput(range: -60...12) { String(format: "%+.1f dB", $0) }
    private let split = NumericInput(range: -3...3) {
        $0 == 0 ? "cut" : String(format: $0 < 0 ? "J %.1f s" : "L %.1f s", abs($0))
    }

    @Test("Typed numbers, with or without unit, point or comma")
    func parsing() throws {
        #expect(abs(try #require(percent.value(from: "33.3")) - 0.333) < 1e-9)
        #expect(percent.value(from: " 50 % ") == 0.5)
        #expect(gain.value(from: "-3,25 dB") == -3.25)
        #expect(gain.value(from: "+2.") == 2)
        #expect(gain.value(from: ".5") == 0.5)
        #expect(split.value(from: "J 0.25 s") == -0.25)
        #expect(split.value(from: "-0.25") == -0.25)
    }

    @Test("Values are limited to the range, other text is rejected")
    func limits() {
        #expect(percent.value(from: "250") == 1)
        #expect(gain.value(from: "-100") == -60)
        for text in ["", "abc", "1.2.3", "1 2", "-", "nan"] { #expect(gain.value(from: text) == nil) }
    }

    @Test("The readout shows the decimals that were typed, but rounds dragged values")
    func labels() {
        #expect(percent.label(0.333) == "33.3 %")
        #expect(percent.label(0.5) == "50 %")
        #expect(percent.label(1.0 / 3) == "33 %")
        #expect(gain.label(-3.25) == "-3.25 dB")
        #expect(split.label(-0.25) == "J 0.25 s")
        #expect(split.label(0) == "cut")
        #expect(percent.editingText(0.333) == "33.3")
        #expect(gain.editingText(-0.0001) == "0")
    }
}
