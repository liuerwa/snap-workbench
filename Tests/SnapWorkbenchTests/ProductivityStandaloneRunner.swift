#if PRODUCTIVITY_STANDALONE_TEST_RUNNER
// Optional runner for testing this module while other shared-repository test
// targets are being edited. Normal SwiftPM discovery does not include a main.
import Darwin
import Testing

@main
enum ProductivityStandaloneRunner {
    static func main() async {
        let status: CInt = await Testing.__swiftPMEntryPoint()
        exit(status)
    }
}
#endif
