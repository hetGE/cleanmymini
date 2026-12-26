import Foundation

/// The user-level paths clean-appleai.sh removes with `--force`, computed the
/// same way the script's zsh globs do, so an estimate needs no script run.
/// Paths whose resolved real path differs from the literal path, or that are
/// symlinks, are skipped (the script's "redirected path" rule).
enum AppleAIUserPaths {
    static let biomeSubdirs = ["streams", "streams/restricted", "streams/public", "databases", "sets/Default", "compute"]
    static let biomeName = try! NSRegularExpression(pattern:
        #"^(Siri|AppleIntelligence|GenerativeModels|IntelligenceEngine|IntelligenceFlow|ModelCatalog|WritingTools|VisualIntelligence|ProactiveHarvesting|TextUnderstanding)\..*$"#)
    static let cacheName = try! NSRegularExpression(pattern:
        #"^com\.apple\.(siri|siri\..*|Siri|Siri\..*|sirittsd|assistantd|AssistantServices|VisualIntelligenceCore|visualintelligenced|intelligenceflowd|generativemodelsd|modelcatalogd|proactive\.eventtracker)$"#)
    static let reportName = try! NSRegularExpression(pattern:
        #"^(assistantd|Siri|siriactionsd|sirittsd|intelligenceflowd|generativemodelsd|visualintelligenced)[-_].*\.(ips|crash|hang|spin)$"#)

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func collect(home: String) -> (selected: [String], skipped: [String]) {
        let fm = FileManager.default
        let lib = "\(home)/Library"
        var candidates: [String] = []

        func list(_ dir: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        for sub in biomeSubdirs {
            let dir = "\(lib)/Biome/\(sub)"
            candidates += list(dir).filter { matches(biomeName, $0) }.map { "\(dir)/\($0)" }
        }
        for sub in ["Caches", "Logs"] {
            let dir = "\(lib)/\(sub)"
            candidates += list(dir).filter { matches(cacheName, $0) }.map { "\(dir)/\($0)" }
        }
        let reports = "\(lib)/Logs/DiagnosticReports"
        for name in list(reports) where matches(reportName, name) {
            let p = "\(reports)/\(name)"
            var st = stat()
            if stat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { candidates.append(p) }   // zsh (N.) = regular files
        }

        var selected: [String] = [], skipped: [String] = []
        for p in candidates {
            if isRedirected(p) { skipped.append(p) } else { selected.append(p) }
        }
        return (selected, skipped)
    }

    static func isRedirected(_ path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK { return true }
        guard let real = realpath(path, nil) else { return true }
        defer { free(real) }
        return String(cString: real) != path
    }
}
