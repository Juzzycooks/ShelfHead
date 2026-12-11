import SwiftUI

// MARK: - Nearby transfer sheets (Batch 500)
//
// "Send to Nearby Device…" (from a finished download) and "Receive From Nearby Device" (from the
// Downloads screen). Both are ordinary sheets with a Cancel/Done button; the engine and the rules
// are in `NearbyTransferService.swift` / `NearbyTransferProtocol.swift`. The receiver shows a
// six-digit code, the sender types it (the TLS pre-shared key is derived from it).

/// Receiving: starts listening when it appears, stops when it goes away.
struct NearbyReceiveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = NearbyReceiveModel()

    var body: some View {
        NavigationStack {
            List {
                switch model.phase {
                case .starting:
                    Section { HStack(spacing: Space.m) { ProgressView(); Text("Getting ready\u{2026}") } }
                case .waiting, .connected:
                    codeSection
                case .receiving(let title, let fraction):
                    Section {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Text(verbatim: title).font(.headline).lineLimit(2)
                            ProgressView(value: fraction)
                            Text("Receiving\u{2026}").font(.footnote).foregroundStyle(Color.shelfMuted)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
                    } footer: { stayHint }
                case .failed(let message, let denied):
                    Section {
                        Text(message)
                        if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: url)
                        }
                    }
                }
                if let title = model.lastReceivedTitle, model.phase == .waiting || model.phase == .connected {
                    Section {
                        Label {
                            Text("Received \u{201C}\(title)\u{201D}. It\u{2019}s in your downloads.")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.shelfAccentText)
                        }
                    }
                }
                if let notice = model.notice {
                    Section { Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(Color.shelfMuted) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.shelfBackground)
            .listRowBackground(Color.shelfCard)
            .navigationTitle("Receive From Nearby Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { model.start() }
        .onDisappear { model.stop() }
        .interactiveDismissDisabled({ if case .receiving = model.phase { return true } else { return false } }())
        .presentationDetents([.medium, .large])
    }

    private var codeSection: some View {
        Section {
            VStack(spacing: Space.s) {
                Text("Enter this code on the other device")
                    .font(.subheadline).foregroundStyle(Color.shelfMuted)
                Text(verbatim: model.passcode)
                    .font(.system(size: 44, weight: .semibold, design: .monospaced))
                    .kerning(4)
                    .foregroundStyle(Color.shelfCream)
                    .accessibilityLabel(Text(verbatim: model.passcode.map(String.init).joined(separator: " ")))
                HStack(spacing: Space.s) {
                    ProgressView()
                    Text(model.phase == .connected ? "Connected\u{2026}" : "Waiting for a book\u{2026}")
                        .font(.footnote).foregroundStyle(Color.shelfMuted)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.s)
        } footer: {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("On the other device, open a finished download and choose Send to Nearby Device. Both devices need to be signed in to the same account.")
                stayHint
            }
        }
    }

    private var stayHint: some View {
        Text("Keep both devices on this screen until it finishes.")
    }
}

/// Sending one finished download.
struct NearbySendSheet: View {
    let itemId: String
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var model: NearbySendModel
    @State private var selected: NearbyReceiver?
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    init(itemId: String, title: String) {
        self.itemId = itemId
        self.title = title
        _model = State(initialValue: NearbySendModel(itemId: itemId, title: title))
    }

    var body: some View {
        NavigationStack {
            List {
                switch model.phase {
                case .choosing:
                    if let selected { codeEntry(for: selected) } else { receiverList }
                case .sending(let fraction):
                    Section {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Text(verbatim: title).font(.headline).lineLimit(2)
                            ProgressView(value: fraction)
                            Text("Sending\u{2026}").font(.footnote).foregroundStyle(Color.shelfMuted)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
                    } footer: { Text("Keep both devices on this screen until it finishes.") }
                case .sent:
                    Section {
                        Label {
                            Text("Sent \u{201C}\(title)\u{201D}.")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.shelfAccentText)
                        }
                    }
                case .failed(let message):
                    Section {
                        Text(message)
                        // Batch 504: Try Again goes back to the same device's code entry; Choose
                        // Another Device goes back to the list.
                        Button("Try Again") {
                            code = ""
                            model.backToChoosing()
                            if selected != nil { codeFocused = true }
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        if selected != nil { chooseAnotherDeviceButton }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.shelfBackground)
            .navigationTitle("Send to Nearby Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.phase != .sent { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.phase == .sent { Button("Done") { dismiss() } }
                }
            }
        }
        .task { model.startBrowsing() }
        .onDisappear { model.stop() }
        .interactiveDismissDisabled({ if case .sending = model.phase { return true } else { return false } }())
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var receiverList: some View {
        Section {
            if model.permissionDenied {
                Text("ShelfHead needs Local Network access to find your other devices. Turn it on in Settings > Privacy & Security > Local Network.")
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open Settings", destination: url)
                }
            } else if model.receivers.isEmpty {
                HStack(spacing: Space.m) {
                    ProgressView()
                    Text("Looking for nearby devices\u{2026}")
                }
                .accessibilityElement(children: .combine)
            } else {
                ForEach(model.receivers) { receiver in
                    Button {
                        selected = receiver
                        codeFocused = true
                    } label: {
                        Label { Text(verbatim: receiver.name) } icon: { Image(systemName: "iphone") }
                            .frame(minHeight: 44, alignment: .leading)
                    }
                }
            }
        } header: {
            Text("Nearby devices")
        } footer: {
            Text("On the other device, open Downloads and choose Receive From Nearby Device. Both devices need to be signed in to the same account.")
        }
        .listRowBackground(Color.shelfCard)
    }

    @ViewBuilder
    private func codeEntry(for receiver: NearbyReceiver) -> some View {
        Section {
            TextField("6-digit code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(.title2, design: .monospaced))
                .focused($codeFocused)
                .onChange(of: code) { _, newValue in
                    let digits = String(newValue.filter(\.isASCII).filter(\.isNumber).prefix(6))
                    if digits != newValue { code = digits }
                }
            Button("Send") {
                model.send(to: receiver, code: code)
            }
            .disabled(!NearbyTransfer.isValidPasscode(code))
        } header: {
            Text(verbatim: receiver.name)
        } footer: {
            Text("Enter the code shown on \(receiver.name).")
        }
        .listRowBackground(Color.shelfCard)
        // Batch 504: a way back after picking the wrong device (before, only Cancel). A row in the
        // sheet's own content, because the leading toolbar slot already holds Cancel.
        Section {
            chooseAnotherDeviceButton
        }
        .listRowBackground(Color.shelfCard)
    }

    /// Batch 504: back to the device list, with the code cleared. Only reachable while choosing or
    /// after a failure (the code entry and the failure row aren't shown during `.sending`, when
    /// Cancel is the way out). `backToChoosing()` cancels and drops any sender the same way the
    /// sheet's Cancel does through `stop()`, so going back can't leave a connection half-open;
    /// browsing keeps running, so the list is already there.
    private var chooseAnotherDeviceButton: some View {
        Button {
            code = ""
            codeFocused = false
            selected = nil
            model.backToChoosing()
        } label: {
            Label("Choose Another Device", systemImage: "chevron.backward")
                .frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(Text("Choose Another Device"))
        .accessibilityHint(Text("Goes back to the list of nearby devices."))
    }
}
