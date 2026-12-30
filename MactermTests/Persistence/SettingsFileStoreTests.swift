import Foundation
@testable import Macterm
import Testing

/// Each case of "Two writers" in design 022.
@MainActor
struct SettingsFileStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("macterm-tests-settings-\(UUID().uuidString)", isDirectory: true)
    private let location: SettingsFileLocation
    private let fontSize: SettingsKey
    private let autoTile: SettingsKey

    init() throws {
        location = SettingsFileLocation(
            file: folder.appendingPathComponent("config/settings.yaml"),
            lastGood: folder.appendingPathComponent("data/last-good.yaml")
        )
        fontSize = try #require(SettingsKey.named("terminal", "font-size"))
        autoTile = try #require(SettingsKey.named("general", "auto-tile"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("data"), withIntermediateDirectories: true)
    }

    private func makeStore(goneTime: Duration = .seconds(1)) -> SettingsFileStore {
        SettingsFileStore(location: location, goneTime: goneTime)
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: location.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: location.file)
    }

    private func text() throws -> String {
        try String(decoding: Data(contentsOf: location.file), as: UTF8.self)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func removeFolder() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - No file

    @Test
    func no_file_gives_the_defaults_and_writes_nothing() throws {
        defer { removeFolder() }
        let store = makeStore()
        #expect(store.state == .good)
        #expect(store.value(for: fontSize) == .number(16))
        try store.set(.number(16), for: fontSize)
        #expect(!FileManager.default.fileExists(atPath: location.file.path))
    }

    @Test
    func the_first_change_makes_the_file() throws {
        defer { removeFolder() }
        let store = makeStore()
        try store.set(.number(14), for: fontSize)
        #expect(try text() == SettingsFileStore.newFile + "terminal:\n  font-size: 14\n")
        let folder = location.file.deletingLastPathComponent().path
        #expect(try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int == 0o700)
        #expect(store.value(for: fontSize) == .number(14))
        #expect(makeStore().value(for: fontSize) == .number(14))
    }

    /// A key that is in the file stays in it, also with its default.
    @Test
    func a_default_is_written_only_for_a_key_that_is_there() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        try store.set([(fontSize, .number(16)), (autoTile, .bool(false))])
        #expect(try text() == "terminal:\n  font-size: 16\n")
    }

    // MARK: - Settings writes while the user edits

    @Test
    func a_write_keeps_an_edit_that_the_store_did_not_see() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        var changed: [Set<SettingsKey>] = []
        store.onChange = { changed.append($0) }
        try write("# mine\nterminal:\n  font-size: 15 # big\nfuture: 1\ngeneral:\n  auto-tile: true\n")
        try store.set(.number(18), for: fontSize)
        #expect(try text() == "# mine\nterminal:\n  font-size: 18 # big\nfuture: 1\ngeneral:\n  auto-tile: true\n")
        #expect(store.value(for: autoTile) == .bool(true))
        #expect(changed.last?.contains(autoTile) == true)
    }

    @Test
    func a_value_that_the_file_has_writes_nothing() throws {
        defer { removeFolder() }
        try write("terminal: {font-size:   14.0}\n")
        let store = makeStore()
        try store.set(.number(14), for: fontSize)
        #expect(try text() == "terminal: {font-size:   14.0}\n")
    }

    @Test
    func a_wrong_value_from_the_app_writes_nothing() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        #expect(throws: SettingsFileError.wrongValue(path: "terminal.font-size")) {
            try store.set([(autoTile, .bool(true)), (fontSize, .text("big"))])
        }
        #expect(try text() == "terminal:\n  font-size: 14\n")
        try store.set(.number(1000), for: fontSize)
        #expect(try text() == "terminal:\n  font-size: 128\n")
    }

    @Test
    func no_value_removes_the_key() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n  font-family-bold: Menlo # b\n")
        let store = makeStore()
        let bold = try #require(SettingsKey.named("terminal", "font-family-bold"))
        try store.set([(bold, nil), (autoTile, nil), (fontSize, .number(15))])
        #expect(try text() == "terminal:\n  font-size: 15\n")
        #expect(store.value(for: bold) == .text(""))
    }

    /// A name that this build does not know is no reason to write.
    @Test
    func the_same_list_with_an_unknown_name_writes_nothing() throws {
        defer { removeFolder() }
        let old = "\u{FEFF}keys:\n  global: [\n    split_right, # mine\n    fly # a newer Mac\n  ]\n"
        try write(old)
        let store = makeStore()
        let global = try #require(SettingsKey.named("keys", "global"))
        try store.set(.list(["split_right", "fly"]), for: global)
        #expect(try text() == old)
        try store.set(.bool(true), for: autoTile)
        #expect(try text() == old + "general:\n  auto-tile: true\n")
    }

    // MARK: - The file changes on disk

    @Test
    func a_change_on_disk_applies_live() async throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        var changed: [Set<SettingsKey>] = []
        store.onChange = { changed.append($0) }
        store.watch()
        try Data("terminal:\n  font-size: 15\n".utf8).write(to: location.file, options: .atomic)
        try await wait { store.value(for: fontSize) == .number(15) }
        #expect(changed == [[fontSize]])
        // The store's own write is no change from outside.
        try store.set(.number(20), for: fontSize)
        try await Task.sleep(for: .milliseconds(400))
        #expect(changed == [[fontSize]])
    }

    // MARK: - A symlink

    @Test
    func a_write_goes_to_the_target_and_the_link_stays() throws {
        defer { removeFolder() }
        let manager = FileManager.default
        let target = folder.appendingPathComponent("dotfiles/macterm.yaml")
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: location.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: location.file.path, withDestinationPath: "../dotfiles/macterm.yaml")
        // The target is not there yet.
        let store = makeStore()
        try store.set(.number(14), for: fontSize)
        try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        try store.set(.number(15), for: fontSize)
        #expect(try manager.destinationOfSymbolicLink(atPath: location.file.path) == "../dotfiles/macterm.yaml")
        #expect(try String(contentsOf: target, encoding: .utf8) == SettingsFileStore.newFile + "terminal:\n  font-size: 15\n")
        #expect(try manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o640)
    }

    @Test
    func a_locked_file_stays_as_it_is() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: location.file.path)
        let store = makeStore()
        #expect(throws: SettingsFileError.readOnly) { try store.set(.number(15), for: fontSize) }
        #expect(try text() == "terminal:\n  font-size: 14\n")
        #expect(store.value(for: fontSize) == .number(14))
    }

    /// Settings shows the reason, so it has no code of macOS.
    @Test
    func a_folder_that_takes_no_file_gives_a_reason_in_plain_words() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        let folder = location.file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        #expect(throws: SettingsFileError.folderReadOnly) { try store.set(.number(15), for: fontSize) }
        #expect(try text() == "terminal:\n  font-size: 14\n")
        #expect(SettingsFileText.reason(of: .folderReadOnly) == "You cannot write to the folder of the settings file.")
        let detail = "NSCocoaErrorDomain error 512"
        #expect(!SettingsFileText.reason(of: .unwritable(detail: detail)).contains("512"))
        #expect(!SettingsFileText.reason(of: .unreadable(detail: detail)).contains("512"))
    }

    @Test
    func a_file_that_the_user_cannot_read_and_one_that_is_no_utf8_have_their_own_reason() throws {
        defer { removeFolder() }
        try Data([0x61, 0x3A, 0x20, 0xFF, 0xFE]).write(to: location.file)
        #expect(makeStore().state == .bad(.notUTF8))
        try write("terminal:\n  font-size: 14\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: location.file.path)
        guard case .bad(.unreadable) = makeStore().state else {
            Issue.record("the state is \(makeStore().state)")
            return
        }
    }

    // MARK: - A bad file

    @Test
    func a_bad_file_keeps_the_last_good_values_and_is_not_written() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore()
        let bad = "terminal:\n  font-size: [15\n"
        try write(bad)
        store.reload()
        guard case .bad(.syntax) = store.state else {
            Issue.record("the state is \(store.state)")
            return
        }
        #expect(store.value(for: fontSize) == .number(14))
        #expect(throws: SettingsFileError.self) { try store.set(.number(16), for: fontSize) }
        #expect(try text() == bad)

        // The next launch.
        let next = makeStore()
        #expect(next.state == store.state)
        #expect(next.value(for: fontSize) == .number(14))
        #expect(throws: SettingsFileError.self) { try next.set(.number(16), for: fontSize) }

        try write("terminal:\n  font-size: 17\n")
        next.reload()
        #expect(next.state == .good)
        #expect(next.value(for: fontSize) == .number(17))
    }

    @Test
    func a_file_that_is_not_text_is_bad() throws {
        defer { removeFolder() }
        try write("")
        try Data([0xFF, 0xFE, 0x00]).write(to: location.file)
        guard case .bad(.unreadable) = makeStore().state else {
            Issue.record("not .unreadable")
            return
        }
    }

    // MARK: - Values and keys that Macterm does not use

    @Test
    func a_problem_does_not_change_the_file() throws {
        defer { removeFolder() }
        let old = "terminal:\n  font-size: 900\n  padding-x: wide\nghostty:\n  command: x\n"
        try write(old)
        let store = makeStore()
        #expect(store.contents.problems.map(\.path) == ["terminal.font-size", "terminal.padding-x", "ghostty"])
        #expect(store.value(for: fontSize) == .number(128))
        #expect(try text() == old)
        // The limit itself, on purpose, repairs the line.
        try store.set(.number(128), for: fontSize)
        #expect(try text() == old.replacingOccurrences(of: "900", with: "128"))
    }

    @Test
    func a_newer_file_is_read_and_not_written() throws {
        defer { removeFolder() }
        let newer = "version: 2\nterminal:\n  font-size: 14\n"
        try write(newer)
        let store = makeStore()
        #expect(store.state == .newer(2))
        #expect(store.value(for: fontSize) == .number(14))
        #expect(throws: SettingsFileError.newerVersion(2)) { try store.set(.number(15), for: fontSize) }
        #expect(try text() == newer)
        // A version that does not read can be a newer one.
        try write("version: two\n")
        #expect(throws: SettingsFileError.notEditable(path: "version")) { try store.set(.number(15), for: fontSize) }
    }

    // MARK: - The file is gone

    @Test
    func a_file_that_is_gone_gives_the_defaults_after_a_time() async throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore(goneTime: .milliseconds(200))
        var changed: [Set<SettingsKey>] = []
        store.onChange = { changed.append($0) }
        try FileManager.default.removeItem(at: location.file)
        store.reload()
        #expect(store.value(for: fontSize) == .number(14))
        try await wait { store.value(for: fontSize) == .number(16) }
        #expect(changed == [[fontSize]])
        #expect(!FileManager.default.fileExists(atPath: location.file.path))
        // A bad file at the next launch does not bring the old value back.
        try write("terminal: [")
        #expect(makeStore().value(for: fontSize) == .number(16))
    }

    @Test
    func a_file_that_went_before_the_launch_leaves_no_old_values() async throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        _ = makeStore()
        try FileManager.default.removeItem(at: location.file)
        let store = makeStore(goneTime: .milliseconds(100))
        try await wait { !FileManager.default.fileExists(atPath: location.lastGood.path) }
        #expect(!FileManager.default.fileExists(atPath: location.lastGood.path))
        withExtendedLifetime(store) {}
    }

    @Test
    func a_file_that_comes_back_in_time_changes_nothing() async throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 14\n")
        let store = makeStore(goneTime: .milliseconds(200))
        var changed: [Set<SettingsKey>] = []
        store.onChange = { changed.append($0) }
        // An editor that empties the file before it writes.
        try write("")
        store.reload()
        try write("terminal:\n  font-size: 14\n")
        store.reload()
        try await Task.sleep(for: .milliseconds(500))
        #expect(changed.isEmpty)
        #expect(store.value(for: fontSize) == .number(14))
    }

    @Test
    func a_write_in_that_time_keeps_the_rest_of_the_file() throws {
        defer { removeFolder() }
        try write("# mine\nterminal:\n  font-size: 14\n")
        let store = makeStore()
        try FileManager.default.removeItem(at: location.file)
        try store.set(.bool(true), for: autoTile)
        #expect(try text() == "# mine\nterminal:\n  font-size: 14\ngeneral:\n  auto-tile: true\n")
    }
}
