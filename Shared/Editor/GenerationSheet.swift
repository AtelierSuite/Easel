import Foundation
import Paintbrush
import SwiftUI

private final class GenerationDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum GenerationClient {
    static func endpoint(_ address: String) -> URL? {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard host == "localhost" || host == "127.0.0.1" || (host.hasSuffix(".local") && host.count > 6),
              host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }),
              !host.contains(".."), !host.hasPrefix(".") else { return nil }
        return URL(string: "http://\(host):7860/sdapi/v1/img2img")
    }

    static func send(_ body: Data, to endpoint: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration, delegate: GenerationDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 24 * 1024 * 1024
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= limit else { throw GenerativeEdit.Failure.response }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw GenerativeEdit.Failure.response }
            data.append(byte)
        }
        return data
    }
}

struct GenerationSheet: View {
    @Bindable var state: EditorState
    var expansion: CGSize?
    var anchor = CGPoint(x: 0.5, y: 0.5)
    var didApply: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var host = "localhost"
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Generate.Prompt", text: $prompt, axis: .vertical)
                        .lineLimit(2...5)
                    if let expansion {
                        Text(verbatim: "\(Int(expansion.width)) × \(Int(expansion.height)) px")
                    }
                }
                Section {
                    TextField("Generate.Server", text: $host, prompt: Text(verbatim: "studio.local"))
                        .autocorrectionDisabled()
                    if let url = GenerationClient.endpoint(host) {
                        Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: "localhost / studio.local").font(.caption)
                    }
                } header: {
                    Text("Generate.Server")
                } footer: {
                    Text("Generate.Disclosure")
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                if task != nil { ProgressView("Generate.Wait") }
            }
            .disabled(task != nil)
            .navigationTitle(expansion == nil ? Text("Generate.Fill") : Text("Generate.Expand"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Common.Cancel") { task?.cancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate.Start") { generate() }
                        .disabled(task != nil || state.isBusy || GenerationClient.endpoint(host) == nil ||
                                  prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 370)
        #endif
        .onDisappear { task?.cancel() }
    }

    private func generate() {
        guard let endpoint = GenerationClient.endpoint(host), task == nil else { return }
        errorMessage = nil
        let original = state.composition, selection = state.selection
        let target = expansion ?? .zero, position = anchor, description = prompt
        task = Task {
            defer { task = nil }
            do {
                let plan = try await Task.detached {
                    try GenerativeEdit(original, selection: selection, width: Int(target.width), height: Int(target.height), anchor: position)
                }.value
                let body = try await Task.detached { try plan.request(prompt: description) }.value
                try Task.checkCancellation()
                let response = try await GenerationClient.send(body, to: endpoint)
                try Task.checkCancellation()
                let (picture, id) = try await Task.detached {
                    try plan.applying(response, to: original, selection: selection)
                }.value
                try Task.checkCancellation()
                guard !state.isBusy, state.composition == original, state.selection == selection else {
                    throw GenerativeEdit.Failure.stale
                }
                state.write(picture)
                if expansion != nil { state.deselect() }
                state.activeLayerID = id
                dismiss()
                didApply()
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}
