#if RECORDING_STANDALONE_TEST_RUNNER
// Opt-in only: lets CLT installations without XCTest execute this module's Swift Testing tests.
// Normal SwiftPM test discovery does not include an entry point from this file.
import Darwin
import Testing

@main
struct RecordingStandaloneRunner {
    static func main() async {
        let result: CInt = await Testing.__swiftPMEntryPoint()
        exit(result)
    }
}
#endif
