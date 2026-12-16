import AppKit
import Foundation
import SwiftUI

struct IOSDeviceInfo: Identifiable, Hashable {
    let id: String // UDID
    let name: String
    let model: String
    let iosVersion: String
    let activationState: String
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@MainActor
final class ActivationRunner: ObservableObject {
    @Published var devices: [IOSDeviceInfo] = []
    @Published var selectedUDID: String = ""
    @Published var debugMode: Bool = false
    @Published var networkMode: Bool = false
    @Published var batchMode: Bool = true
    @Published var customServiceURL: String = ""

    @Published var isRunning: Bool = false
    @Published var lastCommand: String = ""
    @Published var lastExitCode: Int32 = 0
    @Published var outputText: String = "Ready. Connect an iOS device via USB (or enable Network mode) and click Refresh Devices."

    @Published var activationBinPath: String = ""
    @Published var ideviceIdPath: String = ""
    @Published var ideviceInfoPath: String = ""
    @Published var idevicePairPath: String = ""

    init() {
        refreshToolPaths()
        refreshDevices()
    }

    func refreshToolPaths() {
        activationBinPath = findBinary("ideviceactivation")
        ideviceIdPath = findBinary("idevice_id")
        ideviceInfoPath = findBinary("ideviceinfo")
        idevicePairPath = findBinary("idevicepair")
    }

    private func findBinary(_ name: String) -> String {
        let candidates = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name).path ?? "",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where !path.isEmpty && FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return ""
    }

    private func runSync(_ exe: String, args: [String]) -> (Int32, String) {
        guard !exe.isEmpty, FileManager.default.isExecutableFile(atPath: exe) else {
            return (-1, "Binary not found: \(exe)")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            return (proc.terminationStatus, out)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    func refreshDevices() {
        refreshToolPaths()
        guard !ideviceIdPath.isEmpty else {
            devices = []
            outputText = "idevice_id not found in /opt/homebrew/bin or PATH. Install with: brew install libimobiledevice"
            return
        }

        let idExe = ideviceIdPath
        let infoExe = ideviceInfoPath
        let useNet = networkMode

        Task.detached(priority: .userInitiated) {
            let args = useNet ? ["-l", "-n"] : ["-l"]
            let (code, raw) = Self.runSyncDetached(idExe, args: args)
            let udids = raw
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.lowercased().contains("error") }

            var found: [IOSDeviceInfo] = []
            for udid in udids {
                var name = "iOS Device"
                var model = "Unknown"
                var ver = "?"
                var actState = "Unknown"

                if !infoExe.isEmpty {
                    let infoArgs = useNet ? ["-u", udid, "-n"] : ["-u", udid]
                    let (ic, infoOut) = Self.runSyncDetached(infoExe, args: infoArgs)
                    if ic == 0 {
                        for line in infoOut.split(whereSeparator: \.isNewline) {
                            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                            guard parts.count == 2 else { continue }
                            switch parts[0] {
                            case "DeviceName": name = parts[1]
                            case "ProductType": model = parts[1]
                            case "ProductVersion": ver = parts[1]
                            case "ActivationState": actState = parts[1]
                            default: break
                            }
                        }
                    }
                }
                found.append(IOSDeviceInfo(id: udid, name: name, model: model, iosVersion: ver, activationState: actState))
            }

            await MainActor.run {
                self.devices = found
                if found.isEmpty {
                    if self.selectedUDID.isEmpty == false && !found.contains(where: { $0.id == self.selectedUDID }) {
                        self.selectedUDID = ""
                    }
                    if code != 0 && !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.outputText = raw
                    }
                } else if self.selectedUDID.isEmpty || !found.contains(where: { $0.id == self.selectedUDID }) {
                    self.selectedUDID = found[0].id
                }
            }
        }
    }

    nonisolated private static func runSyncDetached(_ exe: String, args: [String]) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    func runActivationCommand(_ subcommand: String) {
        guard !activationBinPath.isEmpty else {
            outputText = "Error: ideviceactivation not found at /opt/homebrew/bin/ideviceactivation."
            lastExitCode = -1
            return
        }
        var args = [subcommand]
        if debugMode { args.append("-d") }
        if networkMode { args.append("-n") }
        if batchMode && subcommand == "activate" { args.append("-b") }
        let udid = selectedUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !udid.isEmpty {
            args.append(contentsOf: ["-u", udid])
        }
        let svc = customServiceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !svc.isEmpty && subcommand == "activate" {
            args.append(contentsOf: ["-s", svc])
        }
        executeAsync(executable: activationBinPath, args: args)
    }

    func runPairCommand(_ action: String) {
        guard !idevicePairPath.isEmpty else {
            outputText = "Error: idevicepair not found."
            lastExitCode = -1
            return
        }
        var args: [String] = []
        let udid = selectedUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !udid.isEmpty {
            args.append(contentsOf: ["-u", udid])
        }
        args.append(action)
        executeAsync(executable: idevicePairPath, args: args)
    }

    func runDeviceInfo() {
        guard !ideviceInfoPath.isEmpty else {
            outputText = "Error: ideviceinfo not found."
            lastExitCode = -1
            return
        }
        var args: [String] = []
        if networkMode { args.append("-n") }
        let udid = selectedUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !udid.isEmpty {
            args.append(contentsOf: ["-u", udid])
        }
        executeAsync(executable: ideviceInfoPath, args: args)
    }

    private func executeAsync(executable: String, args: [String]) {
        let cmdPreview = ([executable] + args).joined(separator: " ")
        lastCommand = cmdPreview
        isRunning = true
        outputText = "Running: \(cmdPreview)\n"

        Task.detached(priority: .userInitiated) {
            let (code, text) = Self.runSyncDetached(executable, args: args)
            await MainActor.run {
                self.outputText = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "(completed with no output)"
                    : text
                self.lastExitCode = code
                self.isRunning = false
                self.refreshDevices()
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var runner: ActivationRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iDeviceActivation")
                        .font(.title2.bold())
                    Text("Standalone iOS Device Activation, Pairing & Lockdown Utility")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label(
                    runner.activationBinPath.isEmpty ? "ideviceactivation Missing" : "ideviceactivation Ready",
                    systemImage: runner.activationBinPath.isEmpty ? "xmark.circle.fill" : "checkmark.seal.fill"
                )
                .font(.caption.bold())
                .foregroundStyle(runner.activationBinPath.isEmpty ? .red : .green)
            }

            Divider()

            // Device Picker & Info
            GroupBox("Target iOS Device") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("Device:", selection: $runner.selectedUDID) {
                            Text("Auto (First Connected)").tag("")
                            ForEach(runner.devices) { dev in
                                Text("\(dev.name) (\(dev.model) · iOS \(dev.iosVersion) · \(dev.activationState)) — \(dev.id)")
                                    .tag(dev.id)
                            }
                        }
                        Button {
                            runner.refreshDevices()
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .disabled(runner.isRunning)
                    }

                    HStack(spacing: 12) {
                        Text("UDID:").font(.caption.bold()).foregroundStyle(.secondary)
                        TextField("Optional explicit UDID", text: $runner.selectedUDID)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                    }

                    if let active = runner.devices.first(where: { $0.id == runner.selectedUDID }) {
                        HStack(spacing: 16) {
                            Text("Model: \(active.model)").font(.caption)
                            Text("iOS: \(active.iosVersion)").font(.caption)
                            Text("Activation: \(active.activationState)")
                                .font(.caption.bold())
                                .foregroundStyle(active.activationState == "Activated" ? .green : .orange)
                        }
                    } else if runner.devices.isEmpty {
                        Text("No iOS devices detected yet. Connect via USB and unlock the device to trust this Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }

            // Activation & Pairing Actions
            GroupBox("Activation & Lockdown Actions") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            runner.runActivationCommand("state")
                        } label: {
                            Label("Check State", systemImage: "checkmark.shield")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            runner.runActivationCommand("activate")
                        } label: {
                            Label("Activate Device", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            runner.runActivationCommand("deactivate")
                        } label: {
                            Label("Deactivate", systemImage: "xmark.shield")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            runner.runActivationCommand("itunes")
                        } label: {
                            Label("iTunes Notify (<iOS 4)", systemImage: "music.note")
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(runner.isRunning)

                    HStack(spacing: 10) {
                        Button {
                            runner.runPairCommand("pair")
                        } label: {
                            Label("Pair / Trust", systemImage: "link.badge.plus")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            runner.runPairCommand("validate")
                        } label: {
                            Label("Validate Pairing", systemImage: "hand.thumbsup")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            runner.runDeviceInfo()
                        } label: {
                            Label("Full Device Info", systemImage: "info.circle")
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(runner.isRunning)

                    Divider()

                    HStack(spacing: 18) {
                        Toggle("Debug (-d)", isOn: $runner.debugMode)
                        Toggle("Network (-n)", isOn: $runner.networkMode)
                        Toggle("Batch (-b)", isOn: $runner.batchMode)
                        Spacer()
                    }
                    .font(.caption)

                    HStack {
                        Text("Custom Service URL (-s):").font(.caption).foregroundStyle(.secondary)
                        TextField("Leave blank for Apple default", text: $runner.customServiceURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                    }
                }
                .padding(6)
            }

            // Output Console
            HStack {
                Text("Output")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if !runner.lastCommand.isEmpty {
                    Text(runner.lastCommand)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(runner.outputText, forType: .string)
                }
                .font(.caption)
                Button("Clear") { runner.outputText = "" }
                    .font(.caption)
                Text("Exit: \(runner.lastExitCode)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(runner.lastExitCode == 0 ? .green : .red)
            }

            ScrollView {
                Text(runner.outputText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 580)
    }
}

@main
struct iDeviceActivationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var runner = ActivationRunner()

    var body: some Scene {
        WindowGroup("iDeviceActivation") {
            ContentView(runner: runner)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 820, height: 640)
    }
}
