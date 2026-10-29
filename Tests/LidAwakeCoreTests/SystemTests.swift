import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct SystemTests {
    @Test func parsesSleepDisabledOn() {
        #expect(PmsetParser.sleepDisabled(fromPmsetG: " SleepDisabled\t\t1\n sleep 1"))
        #expect(!PmsetParser.sleepDisabled(fromPmsetG: " SleepDisabled\t\t0"))
        #expect(!PmsetParser.sleepDisabled(fromPmsetG: " sleep 1"))
    }

    @Test func parsesClamshell() {
        #expect(PmsetParser.clamshellClosed(fromIoreg: "| |   \"AppleClamshellState\" = Yes"))
        #expect(!PmsetParser.clamshellClosed(fromIoreg: "| |   \"AppleClamshellState\" = No"))
        #expect(!PmsetParser.clamshellClosed(fromIoreg: ""))
    }

    @Test func eventLogRotates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("events.log")
        let log = EventLog(url: url, maxBytes: 100)
        log.write(String(repeating: "a", count: 150))
        log.write("last")
        let rotated = URL(fileURLWithPath: url.path + ".1")
        #expect(FileManager.default.fileExists(atPath: rotated.path))
        let main = try String(contentsOf: url, encoding: .utf8)
        #expect(main.hasSuffix(" last\n"))
        #expect(main.split(separator: "\n").count == 1)
        #expect(try String(contentsOf: rotated, encoding: .utf8).contains("aaaa"))
    }

    @Test func fakePowerRecords() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("power.log")
        let p = FakePowerControl(logURL: url)
        try p.setSleepDisabled(true)
        try p.sleepNow()
        #expect(try String(contentsOf: url, encoding: .utf8) == "disablesleep 1\nsleepnow\n")
    }

    @Test func macProbeSmoke() {
        let env = MacProbe().environment()
        #expect(env.bootTime < Date())
        if let b = env.batteryPercent { #expect((0...100).contains(b)) }
    }
}
