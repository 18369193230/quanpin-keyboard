import Foundation

/// App Group shared container layout and one-time migration
/// from the keyboard extension's private container.
///
/// Layout inside the group container:
///   dicts/    dictionary DBs, addon state JSON, overlay index
///   model/    compiled VimeML model (.mlmodelc) + vocab
///   learning/ learning JSON tables
///   clipboard/ clipboard history + capture journal
///              (ClipboardHistory; capture stays in the
///              keyboard, management in the host app)
///
/// The host app owns dictionary updates and model downloads
/// and writes here; the keyboard only reads (plus its own
/// learning tables and the overlay index cache).
///
/// Migration policy (user decision 2026-12-13): copy only
/// during migration. deleteLegacyFiles() below is called
/// on keyboard appear (utility queue) and refuses until
/// every category exists in the shared container.
///
/// Resolution per category, evaluated once per process:
/// - group unavailable: legacy directory (old behaviour).
/// - shared already populated: shared directory. If the
///   legacy copy was never migrated (e.g. the app installed
///   a fresh dictionary before the keyboard ever ran the
///   migration), a background copy fills in whatever files
///   are still missing, move-if-absent, so newer shared
///   files are never overwritten by stale legacy ones.
/// - shared empty, legacy populated: legacy directory for
///   this process (keyboard keeps working on the old files
///   immediately) and a background copy to shared; the next
///   keyboard launch resolves to shared.
/// - both empty: shared directory (first install; the app
///   downloads into it).
///
/// Only the keyboard process migrates: the legacy files live
/// in the extension container, which the host app cannot see
/// (its own Documents/Application Support are different
/// directories). Learning JSON is small and copied
/// synchronously before Engine decodes it, so no learning
/// write can land in the legacy copy after the snapshot;
/// dictionary/model files are large and copy in background.
enum SharedContainer {
    static var rootURL: URL? {
        guard let groupID = Settings.groupID else { return nil }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupID)
    }

    static var isAvailable: Bool { rootURL != nil }

    /// BariStore resigning appends the team id, so the
    /// keyboard bundle id ends in ".keyboard" either way
    /// (com.bianyuan.shuangpin.keyboard or
    /// com.bianyuan.shuangpin.<TEAM>.keyboard).
    static var isKeyboardProcess: Bool {
        Bundle.main.bundleIdentifier?.hasSuffix(".keyboard") ?? false
    }

    // MARK: - Legacy locations (keyboard private container)

    private static var legacyDocuments: URL {
        FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static var legacyApplicationSupport: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var legacyDictsURL: URL {
        legacyDocuments.appendingPathComponent(
            "dicts", isDirectory: true)
    }

    static var legacyModelURL: URL {
        legacyApplicationSupport.appendingPathComponent(
            "vimeml", isDirectory: true)
    }

    static let learningFileNames = [
        "user_counts.json", "user_code_counts.json",
        "user_code_count_times.json", "user_phrases.json",
        "user_phrase_times.json",
        // Migrated out of the shared suite into files
        // (Engine.loadMigratedTable); listed so a launch
        // that resolved to the legacy directory (no group)
        // still copies them when the group appears.
        "bigram_counts.json", "user_last_learned.json",
        // Context learning tables (Engine.contextCounts);
        // listed so a legacy-resolution launch still copies
        // them when the group appears.
        "user_context_counts.json",
        "user_context_count_times.json",
        // Legacy quanpin learning table; listed so a
        // legacy-resolution launch still copies it
        // when the group appears (never deleted).
        "qp_learning.json",
    ]

    /// Everything the post-verification cleanup should remove
    /// from the keyboard's private container. Listed here so
    /// the later deletion round does not have to re-audit:
    /// - Documents/dicts/            (DBs, addon JSON, index)
    /// - Application Support/vimeml/ (model + vocab)
    /// - Documents/user_*.json       (learning tables)
    /// Clipboard history legacy copy
    /// (Documents/clipboard_history.json) is NOT deleted
    /// here either; ClipboardHistory copied it into the
    /// shared container and the legacy file stays as backup.
    static var legacyCleanupPaths: [URL] {
        [legacyDictsURL, legacyModelURL]
            + learningFileNames.map {
                legacyDocuments.appendingPathComponent($0)
            }
    }

    /// Cleanup entry point, called on keyboard appear
    /// on a utility queue (only the keyboard can reach
    /// these paths); refuses until the shared copies
    /// of every category exist.
    static func deleteLegacyFiles() {
        guard isKeyboardProcess, isAvailable,
              !Settings.defaults.bool(
                  forKey: "legacy_files_deleted")
        else { return }
        // Refuse to delete unless every category really is
        // in the shared container now.
        guard dictsPopulated(sharedURL("dicts")),
              modelPopulated(sharedURL("model")),
              learningPopulated(sharedURL("learning"))
        else { return }
        for path in legacyCleanupPaths {
            try? FileManager.default.removeItem(at: path)
        }
        Settings.defaults.set(
            true, forKey: "legacy_files_deleted")
    }

    // MARK: - Directory resolution

    private static func sharedURL(_ name: String) -> URL? {
        rootURL?.appendingPathComponent(name, isDirectory: true)
    }

    private static func contents(of dir: URL?) -> [URL] {
        guard let dir else { return [] }
        return (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    private static func dictsPopulated(_ dir: URL?) -> Bool {
        // Engine packs live in dicts/engine/;
        // legacy .db files still count for
        // pre-cutover installs resolving their
        // container.
        if let dir,
           FileManager.default.fileExists(
               atPath: dir.appendingPathComponent("engine")
                   .path) {
            return true
        }
        return contents(of: dir).contains {
            $0.lastPathComponent.hasSuffix(".db")
        }
    }

    private static func modelPopulated(_ dir: URL?) -> Bool {
        guard let dir else { return false }
        return FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "model.mlmodelc").path)
    }

    private static func learningPopulated(_ dir: URL?) -> Bool {
        guard let dir else { return false }
        return learningFileNames.contains {
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent($0).path)
        }
    }

    /// Transient import work files never migrate.
    private static func isTransient(_ name: String) -> Bool {
        name.hasSuffix(".staging.db")
            || name.hasSuffix(".merging.db")
            || name.hasSuffix(".patching.db")
            || name.hasSuffix(".backup.db")
            || name == "package.zip"
            || name == "staging"
            || name.hasSuffix(".bak")
            || name.hasPrefix(".migrating-")
    }

    private static let migrationQueue = DispatchQueue(
        label: "shuangpin.shared-migration", qos: .utility,
        autoreleaseFrequency: .workItem)

    /// Copy every non-transient item of `source` into
    /// `destination`, never overwriting an existing file:
    /// each item lands under a staging name first and is
    /// moved into place only if the destination is still
    /// absent, so a dictionary the app just installed into
    /// shared cannot be clobbered by the stale legacy copy.
    /// Returns true when everything present was copied (or
    /// already existed).
    @discardableResult
    private static func copyMissing(from source: URL,
                                    to destination: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: destination, withIntermediateDirectories: true)
        } catch { return false }
        var complete = true
        for item in contents(of: source)
        where !isTransient(item.lastPathComponent) {
            let target = destination.appendingPathComponent(
                item.lastPathComponent)
            if fm.fileExists(atPath: target.path) { continue }
            let staging = destination.appendingPathComponent(
                ".migrating-" + item.lastPathComponent)
            try? fm.removeItem(at: staging)
            do {
                try fm.copyItem(at: item, to: staging)
                if fm.fileExists(atPath: target.path) {
                    try? fm.removeItem(at: staging)
                } else {
                    try fm.moveItem(at: staging, to: target)
                }
            } catch {
                try? fm.removeItem(at: staging)
                complete = false
            }
        }
        return complete
    }

    private static func scheduleMigration(
        from legacy: URL, to shared: URL, flagKey: String
    ) {
        guard isKeyboardProcess,
              !Settings.defaults.bool(forKey: flagKey)
        else { return }
        migrationQueue.async {
            if copyMissing(from: legacy, to: shared) {
                Settings.defaults.set(true, forKey: flagKey)
            }
            // On failure the flag stays unset and the next
            // keyboard launch retries; the legacy files are
            // untouched either way.
        }
    }

    private static func resolve(
        name: String, legacy: URL, flagKey: String,
        populated: (URL?) -> Bool
    ) -> URL {
        guard let shared = sharedURL(name) else { return legacy }
        let sharedReady = populated(shared)
        let legacyReady = isKeyboardProcess && populated(legacy)
        if legacyReady {
            scheduleMigration(
                from: legacy, to: shared, flagKey: flagKey)
        }
        if sharedReady || !legacyReady {
            try? FileManager.default.createDirectory(
                at: shared, withIntermediateDirectories: true)
            return shared
        }
        // Shared empty but legacy has the files: serve this
        // process from legacy while the background copy
        // runs; next launch resolves to shared.
        return legacy
    }

    // Directory resolution is once per process: the
    // two engines resolving independently could split
    // across legacy/shared when a migration landed
    // between their calls. static let is the
    // once-only mechanism; the header comment's
    // "evaluated once per process" is now literal.
    private static let resolvedDictsDirectory: URL =
        resolve(name: "dicts", legacy: legacyDictsURL,
                flagKey: "shared_dicts_migrated",
                populated: dictsPopulated)

    private static let resolvedModelDirectory: URL =
        resolve(name: "model", legacy: legacyModelURL,
                flagKey: "shared_model_migrated",
                populated: modelPopulated)

    private static let resolvedLearningDirectory: URL =
        resolveLearningDirectory()

    static func dictsDirectory() -> URL {
        resolvedDictsDirectory
    }

    static func modelDirectory() -> URL {
        resolvedModelDirectory
    }

    /// Learning tables: small JSON, copied synchronously
    /// (fill-if-absent) before Engine reads them, so the
    /// shared copy is authoritative from the first launch
    /// and no later legacy write can be lost. Only the
    /// keyboard process can see the legacy files.
    static func learningDirectory() -> URL {
        resolvedLearningDirectory
    }

    private static func resolveLearningDirectory() -> URL {
        guard let shared = sharedURL("learning") else {
            return legacyDocuments
        }
        try? FileManager.default.createDirectory(
            at: shared, withIntermediateDirectories: true)
        if isKeyboardProcess,
           !Settings.defaults.bool(
               forKey: "shared_learning_migrated") {
            var complete = true
            for name in learningFileNames {
                let source = legacyDocuments
                    .appendingPathComponent(name)
                let target = shared.appendingPathComponent(name)
                guard FileManager.default.fileExists(
                    atPath: source.path),
                      !FileManager.default.fileExists(
                        atPath: target.path)
                else { continue }
                do {
                    try FileManager.default.copyItem(
                        at: source, to: target)
                } catch { complete = false }
            }
            if complete {
                Settings.defaults.set(
                    true, forKey: "shared_learning_migrated")
            }
        }
        return shared
    }
}
