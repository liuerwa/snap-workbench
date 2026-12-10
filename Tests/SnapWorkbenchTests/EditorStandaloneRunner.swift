#if EDITOR_STANDALONE_TEST_RUNNER
// Optional runner for a swiftc-built editor module when SwiftPM or the app entry point
// is unavailable. Never included in normal test discovery.
import Darwin
import Testing

@main
enum EditorStandaloneRunner {
    static func main() async {
        let status: CInt = await Testing.__swiftPMEntryPoint()
        exit(status)
    }
}
#endif
