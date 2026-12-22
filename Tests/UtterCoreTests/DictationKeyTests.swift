import Foundation
import Testing
@testable import UtterCore

@Suite struct DictationKeyTests {
    @Test func settingsSavedWithAFixedKeyStillLoad() throws {
        let old = Data(#"{"trigger":"rightOption","onboarded":true}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: old)
        #expect(settings.trigger == .rightOption)
        #expect(settings.onboarded)
    }

    @Test func recordedKeySurvivesSaving() throws {
        var settings = Settings()
        settings.trigger = DictationKey(modifiers: [.leftOption], keyCode: 49)
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        #expect(back.trigger == settings.trigger)
        #expect(back.trigger.label == "⌥ Space")
    }

    @Test func capsReadTheWayTheKeysAreLabelled() {
        #expect(DictationKey.fn.caps == ["fn"])
        #expect(DictationKey.rightOption.caps == ["right ⌥"])
        #expect(DictationKey(modifiers: [.leftOption, .leftControl]).caps == ["⌃", "⌥"])
        #expect(DictationKey(modifiers: [.rightCommand, .rightOption]).caps == ["right ⌥", "right ⌘"])
        #expect(DictationKey(modifiers: [.fn, .leftControl]).caps == ["fn", "⌃"])
        #expect(DictationKey(modifiers: [], keyCode: 96).caps == ["F5"])
    }

    @Test func keysThatTypeAreRefused() {
        #expect(DictationKey(modifiers: [], keyCode: 0, keyName: "A").problem != nil)
        #expect(DictationKey(modifiers: [], keyCode: 49).problem != nil)
        #expect(DictationKey(modifiers: [.leftShift], keyCode: 0, keyName: "A").problem != nil)
        #expect(DictationKey(modifiers: [.rightShift]).problem != nil)
        #expect(DictationKey(modifiers: [.leftOption], keyCode: 49).problem == nil)
        #expect(DictationKey(modifiers: [], keyCode: 96).problem == nil)
        #expect(DictationKey.rightOption.problem == nil)
    }

    @Test func leftModifiersAloneComeWithACaution() {
        #expect(DictationKey(modifiers: [.leftCommand]).caution != nil)
        #expect(DictationKey.rightCommand.caution == nil)
        #expect(DictationKey.fn.caution == nil)
    }

    @Test func heldKeysAreReadFromDeviceBits() {
        let rightOption: UInt64 = 0x8_0000 | 0x40
        #expect(ModifierKey.held(in: rightOption) == [.rightOption])
        let bothCommands: UInt64 = 0x10_0000 | 0x8 | 0x10
        #expect(ModifierKey.held(in: bothCommands) == [.leftCommand, .rightCommand])
        #expect(ModifierKey.held(in: 0x80_0000) == [.fn])
        #expect(ModifierKey.held(in: 0x4_0000) == [.leftControl])
        #expect(ModifierKey.held(in: 0x100).isEmpty)
    }
}
