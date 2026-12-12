// fxnote <name> <text...>: posts a note to the FX MIC app's test hooks (the app must run with FXMIC_TEST=1)
import Foundation
let a = CommandLine.arguments
DistributedNotificationCenter.default().postNotificationName(.init("local.fxmic.app." + a[1]), object: a.dropFirst(2).joined(separator: "\n"), userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
