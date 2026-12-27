import Foundation

let args = CommandLine.arguments
if args.dropFirst().first == "--probe" {
    do {
        let text = args.count > 2 ? args[2] : Probe.example
        let seed = args.count > 3 ? UInt32(args[3]) ?? 42 : 42
        _ = try Probe.render(text: text, seed: seed, test: true)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
} else {
    ProbeApp.main()
}
