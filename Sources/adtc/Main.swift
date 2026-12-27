// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Darwin

let version = "0.1.0"

@main
struct Main {
    static func main() {
        exit(run(Array(CommandLine.arguments.dropFirst())))
    }

    /// Runs the program and returns its exit code.
    static func run(_ arguments: [String]) -> Int32 {
        do {
            switch try Command(arguments: arguments) {
            case .help: try writeFile("-", Array(Command.usage.utf8))
            case .version: try writeFile("-", Array("Version: adtc \(version)\n".utf8))
            case .convert(let options): try Conversion(options: options, report: report).run()
            }
            return 0
        } catch OptionError.usage(let message) {
            report("\(Command.usage)\nError: \(message)")
        } catch OptionError.fatal(let message) {
            report("FATAL ERROR: \(message)")
        } catch let error as FileError {
            report("FATAL ERROR: \(error.message)")
        } catch let error as Failure {
            if !error.message.isEmpty { report("FATAL ERROR: \(error.message)") }
            return error.exitCode
        } catch {
            report("FATAL ERROR: \(error)")
        }
        return 1
    }

    private static func report(_ message: String) {
        fputs("\(message)\n", stderr)
    }
}
