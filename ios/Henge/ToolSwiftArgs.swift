// Henge: builds CommandLine.arguments for Swift tools that run inside Henge.
// libswiftCore reads the app's own argv, so tl_tool.h sends the tool's
// CommandLine.arguments getter here with the tool's own argc/argv.
@_cdecl("henge_tool_swift_args")
func hengeToolSwiftArgs(_ argc: Int32, _ argv: UnsafePointer<UnsafePointer<CChar>?>?) -> UnsafeMutableRawPointer {
    var a: [String] = []
    if let argv = argv {
        for i in 0..<Int(max(argc, 0)) { if let s = argv[i] { a.append(String(cString: s)) } }
    }
    // Hand one retained array buffer to the caller, who owns it (+1) like the real getter.
    let box = UnsafeMutablePointer<[String]>.allocate(capacity: 1)
    box.initialize(to: a)
    let raw = UnsafeRawPointer(box).load(as: UnsafeMutableRawPointer.self)
    box.deallocate()
    return raw
}
