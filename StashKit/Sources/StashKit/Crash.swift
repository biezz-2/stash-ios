import Foundation

/// A crash as iOS tells it at the next start (MetricKit), in lines a report can carry.
public enum Crash {
    /// The calls of the thread that crashed, from MetricKit's own JSON (`MXCallStackTree`): "Stash +183288", in its order, and which build
    /// of each binary that was. With the build's symbols that finds the lines in the source.
    public static func calls(_ stacks: Data, limit: Int = 120) -> String? {
        guard let threads = JSON(stacks)?["callStacks"]?.array, let crashed = threads.first(where: { $0["threadAttributed"]?.isTrue == true }) ?? threads.first
        else { return nil }
        var lines: [String] = [], builds: [String] = []
        // One call under the other: a crash has no branches.
        var call = crashed["callStackRootFrames"]?.array?.first
        while let c = call, lines.count < limit {
            let name = c["binaryName"]?.text ?? "?"
            lines.append("\(name) +\(Int(c["offsetIntoBinaryTextSegment"]?.number ?? 0))")
            if let build = c["binaryUUID"]?.text.map({ "\(name) \($0)" }), !builds.contains(build) { builds.append(build) }
            call = c["subFrames"]?.array?.first
        }
        guard !lines.isEmpty else { return nil }
        return (lines + ["Builds:"] + builds).joined(separator: "\n")
    }
}
