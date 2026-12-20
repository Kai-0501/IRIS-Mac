import SwiftUI
import AppKit
import LabCore

@main
struct IRISApp: App {
    var body: some Scene {
        Window("IRIS · Local Lab", id: "lab") { LabView() }
            .windowResizability(.contentSize)
    }
}

struct LabView: View {
    @State private var lab = Lab()
    @State private var goal = "show Cards"
    @State private var act = false
    @State private var local = false
    @State private var work: Task<Void, Never>?
    @State private var timeout: Task<Void, Never>?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("IRIS", systemImage: "command").font(.title2.bold())
                Spacer()
                Text("LOCAL  /  PRACTICE").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            TextField("Find a control…", text: $goal).textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
                .onChange(of: goal) { _, _ in cancel() }
            HStack {
                Picker("Mode", selection: $act) {
                    Text("Guide").tag(false)
                    Text("Act").tag(true)
                }.pickerStyle(.segmented).frame(width: 175)
                    .onChange(of: act) { _, _ in cancel() }
                Toggle("Local model on miss", isOn: $local)
                    .onChange(of: local) { _, _ in cancel() }
                Spacer()
                Button("Run") { submit() }.disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Stop") { cancel() }.keyboardShortcut(.escape, modifiers: [])
            }
            Divider()
            HStack(spacing: 12) {
                ForEach(Target.allCases) { item in
                    let active = item == lab.layout || (item == .grid && lab.grid)
                    Text(item.label).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(active ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(
                            lab.highlight == item ? Color.orange : Color.clear, lineWidth: 3))
                        .accessibilityIdentifier(item.id)
                }
            }
            HStack {
                Text(lab.status).font(.body.weight(.medium))
                Spacer()
                if let target = lab.pending {
                    let ticket = lab.epoch
                    Button("Apply \(target.label)") {
                        lab.confirm(target, ticket: ticket, now: now)
                        timeout?.cancel()
                    }.buttonStyle(.borderedProminent)
                }
            }.frame(height: 32)
            Text("Only these practice controls can change. No other app is observed.")
                .foregroundStyle(.secondary).font(.caption)
        }.padding(24).frame(width: 600)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in cancel() }
            .onDisappear { cancel() }
    }

    private func cancel() {
        work?.cancel()
        timeout?.cancel()
        lab.stop()
    }

    private func submit() {
        cancel()
        let ticket = lab.begin(act: act, now: now)
        let query = goal
        timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, ticket == lab.epoch else { return }
            if lab.pending != nil || lab.highlight != nil { lab.stop("Expired") }
        }
        if let item = Target.exact(query) {
            lab.offer(item, ticket: ticket, now: now)
        } else if local {
            work = Task { @MainActor in
                do {
                    let target = try await LocalRanker.rank(query)
                    guard !Task.isCancelled else { return }
                    lab.offer(target, ticket: ticket, now: now)
                } catch {
                    if ticket == lab.epoch { lab.stop("Local model unavailable or invalid. Check the launcher.") }
                }
            }
        } else {
            lab.offer(nil, ticket: ticket, now: now)
        }
    }
}
