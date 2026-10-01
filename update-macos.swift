import AppKit

let files = FileManager.default
let env = ProcessInfo.processInfo.environment
let bundleID = "com.raphaelamorim.rio"

do {
  try update()
} catch {
  NSLog("Rio update failed: %@", String(describing: error))
  exit(1)
}

func update() throws {
  let path = env["RIO_INSTALL_PATH"] ?? "~/Applications/Rio.app"
  let app = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
  guard app.pathExtension == "app" else {
    throw UpdateError("Set RIO_INSTALL_PATH to a writable Rio.app bundle.")
  }

  let release = try build()
  let parent = app.deletingLastPathComponent()
  let staging = parent.appendingPathComponent(".rio-\(UUID().uuidString)")
  try files.createDirectory(at: staging, withIntermediateDirectories: true)
  defer { try? files.removeItem(at: staging) }

  let staged = staging.appendingPathComponent("Rio.app")
  try stage(release, at: staged)
  try install(staged, at: app)
  try launch(app)
  print("Updated \(app.path)")
}

typealias Release = (executable: URL, version: String)

func build() throws -> Release {
  let messages = try run(
    "cargo",
    [
      "build", "--locked", "--release", "-p", "rioterm", "--bin", "rio",
      "--message-format=json-render-diagnostics",
    ])

  for line in messages.split(separator: UInt8(ascii: "\n")).reversed() {
    guard let item = try JSONSerialization.jsonObject(with: line) as? [String: Any],
      item["reason"] as? String == "compiler-artifact",
      let target = item["target"] as? [String: Any], target["name"] as? String == "rio",
      let path = item["executable"] as? String,
      let package = item["package_id"] as? String,
      let version = package.split(whereSeparator: { $0 == "#" || $0 == "@" }).last
    else { continue }
    return (URL(fileURLWithPath: path), String(version))
  }
  throw UpdateError("Cargo did not report a Rio executable.")
}

func stage(_ release: Release, at app: URL) throws {
  try files.copyItem(at: URL(fileURLWithPath: "misc/osx/Rio.app"), to: app)
  let contents = app.appendingPathComponent("Contents")
  let bin = contents.appendingPathComponent("MacOS")
  try files.createDirectory(at: bin, withIntermediateDirectories: false)
  try files.copyItem(at: release.executable, to: bin.appendingPathComponent("rio"))

  let plist = contents.appendingPathComponent("Info.plist").path
  for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
    _ = try run("/usr/bin/plutil", ["-replace", key, "-string", release.version, plist])
  }

  _ = try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
  _ = try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
}

func install(_ staged: URL, at app: URL) throws {
  let backup = app.appendingPathExtension("bak")
  try checkDestination(app)
  try checkDestination(backup)
  try closeRio(at: app)

  if files.fileExists(atPath: app.path) {
    _ = try files.replaceItemAt(
      app, withItemAt: staged, backupItemName: backup.lastPathComponent,
      options: [.withoutDeletingBackupItem, .usingNewMetadataOnly])
    print("Backup: \(backup.path)")
  } else {
    try files.moveItem(at: staged, to: app)
  }
}

func checkDestination(_ app: URL) throws {
  if (try? files.destinationOfSymbolicLink(atPath: app.path)) != nil {
    throw UpdateError("Refusing to replace a symlink at \(app.path).")
  }
  if files.fileExists(atPath: app.path) {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard NSDictionary(contentsOf: plist)?["CFBundleIdentifier"] as? String == bundleID,
      files.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/rio").path)
    else {
      throw UpdateError("Refusing to replace a different app at \(app.path).")
    }
  }
}

func closeRio(at app: URL) throws {
  let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .filter { $0.bundleURL?.resolvingSymlinksInPath() == app.resolvingSymlinksInPath() }
  guard !running.isEmpty else { return }

  try surviveTerminalClose()
  for instance in running where !instance.isTerminated {
    guard instance.terminate() else { throw UpdateError("Cannot close \(app.path).") }
  }

  let deadline = ProcessInfo.processInfo.systemUptime + 30
  while running.contains(where: { !$0.isTerminated }) {
    guard ProcessInfo.processInfo.systemUptime < deadline else {
      throw UpdateError("Rio is still running. Installation unchanged.")
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
  }
}

func surviveTerminalClose() throws {
  guard getpgrp() == getpid() || setsid() != -1 else {
    throw UpdateError("Cannot detach from the current terminal.")
  }
  signal(SIGHUP, SIG_IGN)
  signal(SIGPIPE, SIG_IGN)
}

func launch(_ app: URL) throws {
  var launchEnv = env
  for name in (env["RIO_RESTART_UNSET"] ?? "HERDR_ENV").split(
    whereSeparator: \.isWhitespace)
  {
    launchEnv.removeValue(forKey: String(name))
  }
  _ = try run("open", ["-n", app.path], environment: launchEnv)
}

func run(_ command: String, _ arguments: [String], environment: [String: String] = env) throws
  -> Data
{
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [command] + arguments
  process.environment = environment
  let output = Pipe()
  process.standardOutput = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw UpdateError("\(command) failed (\(process.terminationStatus))")
  }
  return data
}

struct UpdateError: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) { description = message }
}
