import Foundation
import StickCore
import Testing

/// A log tail's output, as `LogTail.command` prints it: the size, then the bytes.
private func tailOutput(size: Int, _ content: String) -> [UInt8] {
    Array("\(size)\n".utf8) + Array(content.utf8)
}

/// A time written in ISO 8601 with its offset, such as `2027-01-05T12:00:00-05:00`.
private func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
}

@Suite("Slurm commands")
struct SlurmCommandTests {
    @Test("squeue and sacct run exactly as captured on the cluster")
    func listCommands() {
        #expect(Squeue.command == "squeue -u \"$USER\" -h -o '%i|%j|%P|%T|%M|%l|%D|%R'")
        #expect(
            Sacct.command(days: 2)
                == "SLURM_TIME_FORMAT=%s sacct -u \"$USER\" -X -n -P -S now-2days -o JobID,JobName,Partition,State,Elapsed,ExitCode,End"
        )
        #expect(Sacct.command(days: 0).contains("-S now-1days"))
    }

    @Test("scontrol takes the job's ID, or an array's own ID for its waiting tasks")
    func scontrolCommand() throws {
        #expect(try Scontrol.command(jobID: "42029223") == "scontrol show job 42029223")
        #expect(try Scontrol.command(jobID: "42029223_4") == "scontrol show job 42029223_4")
        #expect(try Scontrol.command(jobID: "42029223_[1-10%2]") == "scontrol show job 42029223")
        #expect(try Scontrol.command(jobID: "42029223+1") == "scontrol show job 42029223+1")
    }

    @Test("Anything but a job ID is refused before it reaches a shell")
    func badJobIDs() {
        for id in ["", "abc", "1; rm -rf ~", "$(id)", "_5", "12 34"] {
            #expect(throws: SlurmError.invalidJobID(id)) {
                try Scontrol.command(jobID: id)
            }
        }
    }

    @Test("A log's path reaches tail in single quotes, whatever it holds")
    func tailCommand() {
        #expect(
            LogTail.command(path: "/projects/a b/it's.log")
                == "f='/projects/a b/it'\\''s.log'\nwc -c < \"$f\" && tail -c 65536 -- \"$f\""
        )
    }
}

@Suite("Log tails")
struct LogTailTests {
    @Test("A short log comes back whole, line by line")
    func shortLog() throws {
        let tail = try #require(LogTail.parse(tailOutput(size: 14, "line 1\nline 2\n"), path: "/l/out.log"))
        #expect(tail.path == "/l/out.log")
        #expect(tail.size == 14)
        #expect(tail.lines == ["line 1", "line 2"])
        #expect(!tail.isPartial)
        #expect(tail.text == "line 1\nline 2")
    }

    @Test("From a long log, the line cut off by the byte limit is dropped")
    func longLog() throws {
        let tail = try #require(LogTail.parse(tailOutput(size: 100_000, "tial line\nA\nB"), path: "/l"))
        #expect(tail.lines == ["A", "B"])
        #expect(tail.isPartial)
    }

    @Test("Only the last lines are kept")
    func lineLimit() throws {
        let content = (1...250).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let tail = try #require(LogTail.parse(tailOutput(size: content.utf8.count, content), path: "/l"))
        #expect(tail.lines.count == LogTail.lineLimit)
        #expect(tail.lines.first == "line 51")
        #expect(tail.lines.last == "line 250")
        #expect(tail.isPartial)
    }

    @Test("An empty log has no lines, and output without a size isn't a tail")
    func emptyAndBroken() throws {
        let empty = try #require(LogTail.parse(tailOutput(size: 0, ""), path: "/l"))
        #expect(empty.lines.isEmpty)
        #expect(!empty.isPartial)
        #expect(LogTail.parse(Array("no newline".utf8), path: "/l") == nil)
        #expect(LogTail.parse(Array("size?\nline\n".utf8), path: "/l") == nil)
    }

    @Test("A progress bar redrawn with carriage returns shows its last drawing")
    func progressBar() throws {
        let line = "Epoch 1:  10%|#         |\rEpoch 1:  50%|#####     |\rEpoch 1: 100%|##########|\n"
        let tail = try #require(LogTail.parse(tailOutput(size: line.utf8.count, line), path: "/l"))
        #expect(tail.lines == ["Epoch 1: 100%|##########|"])
    }

    @Test("Lines draw as a terminal draws them")
    func terminalRules() throws {
        let content = [
            "done\r",
            "abcdef\rXY",
            "\u{1B}[32mOK\u{1B}[0m loss=0.1",
            "progress 99%\r\u{1B}[Kdone",
            "\u{1B}]0;window title\u{07}text",
            "a\tb",
            "ab\u{8}c",
            "\u{1B}(Bplain",
        ].joined(separator: "\n") + "\n"
        let tail = try #require(LogTail.parse(tailOutput(size: content.utf8.count, content), path: "/l"))
        #expect(tail.lines == ["done", "XYcdef", "OK loss=0.1", "done", "text", "a       b", "ac", "plain"])
    }

    @Test("A very long line is cut, and bytes that aren't UTF-8 don't stop the rest")
    func longAndBrokenLines() throws {
        let long = String(repeating: "x", count: 3_000)
        var output = tailOutput(size: 3_005, long + "\n")
        output += [0x66, 0xFF, 0x67, 0x0A]
        let tail = try #require(LogTail.parse(output, path: "/l"))
        #expect(tail.lines.count == 2)
        #expect(tail.lines[0].count == LogTail.maximumLineLength + 1)
        #expect(tail.lines[0].hasSuffix("…"))
        #expect(tail.lines[1] == "f\u{FFFD}g")
    }
}

@Suite("Maintenance days")
struct MaintenanceScheduleTests {
    @Test("Explorer's maintenance is the first Tuesday of the month, in Boston's time")
    func firstTuesday() throws {
        let explorer = MaintenanceSchedule.explorer
        #expect(explorer.isMaintenanceDay(try date("2027-01-05T12:00:00-05:00")))
        #expect(!explorer.isMaintenanceDay(try date("2027-01-12T12:00:00-05:00")))
        #expect(explorer.isMaintenanceDay(try date("2027-02-02T09:00:00-05:00")))
        #expect(explorer.isMaintenanceDay(try date("2027-06-01T23:30:00-04:00")))
        #expect(!explorer.isMaintenanceDay(try date("2027-06-08T12:00:00-04:00")))
    }

    @Test("The notice shows on the day and on the day before, across a month's end too")
    func notices() throws {
        let explorer = MaintenanceSchedule.explorer
        #expect(explorer.notice(at: try date("2027-01-05T08:00:00-05:00")) == .today)
        #expect(explorer.notice(at: try date("2027-01-04T20:00:00-05:00")) == .tomorrow)
        #expect(explorer.notice(at: try date("2027-01-06T08:00:00-05:00")) == nil)
        #expect(explorer.notice(at: try date("2027-01-11T08:00:00-05:00")) == nil)
        #expect(explorer.notice(at: try date("2027-05-31T10:00:00-04:00")) == .tomorrow)
    }

    @Test("Days begin and end in the cluster's time zone, not the phone's")
    func timeZone() throws {
        // 03:00 UTC on 5 January is still 22:00 on 4 January in Boston.
        #expect(MaintenanceSchedule.explorer.notice(at: try date("2027-01-05T03:00:00Z")) == .tomorrow)
    }

    @Test("Only Explorer's login host has a schedule Stick knows")
    func knownHosts() {
        #expect(MaintenanceSchedule.known(forHost: "login.explorer.northeastern.edu") == .explorer)
        #expect(MaintenanceSchedule.known(forHost: " Login.Explorer.Northeastern.edu. ") == .explorer)
        #expect(MaintenanceSchedule.known(forHost: "xfer.discovery.neu.edu") == nil)
        #expect(MaintenanceSchedule.known(forHost: "cluster.example.edu") == nil)
    }

    @Test("The notice names the cluster")
    func messages() {
        #expect(MaintenanceSchedule.explorer.message(for: .today).hasPrefix("Today is Explorer’s monthly maintenance day"))
        #expect(MaintenanceSchedule.explorer.message(for: .tomorrow).hasPrefix("Tomorrow is Explorer’s"))
    }
}
