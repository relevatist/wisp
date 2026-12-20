import Testing
@testable import WispCore

@Test
func coreMetadataIsDefined() {
    #expect(WispCore.appName == "Wisp")
    #expect(WispCore.bundleIdentifier == "com.relevatist.wisp")
}
