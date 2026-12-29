import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
@Observable
public final class DeviceEnrollmentController {
    public private(set) var state: DeviceEnrollmentMachine.State = .idle

    private let machine: DeviceEnrollmentMachine
    private var task: Task<Void, Never>?

    public init(machine: DeviceEnrollmentMachine) {
        self.machine = machine
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
    }

    public func send(_ event: DeviceEnrollmentMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct DeviceEnrollmentScreen: View {
    private let controller: DeviceEnrollmentController
    private let onDismiss: () -> Void

    public init(
        controller: DeviceEnrollmentController,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Link another device")
                .font(.largeTitle)
                .bold()
            switch controller.state {
            case .idle:
                Text(
                    "Generate a one-time code, then scan or enter it on the device you want to add. The code expires in five minutes."
                )
                .foregroundStyle(.secondary)
                Button("Generate pairing code") {
                    controller.send(.pairingRequested)
                }
                .buttonStyle(.borderedProminent)
            case .starting:
                ProgressView("Creating a one-time code…")
            case let .showing(pairing), let .cancelling(pairing):
                Text(
                    "On the new device, choose “Link this device” and scan this QR code or enter the words."
                )
                .foregroundStyle(.secondary)
                if let image = qrImage(pairing.link.absoluteString) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .background(.white)
                }
                Text(pairing.code)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Text("Waiting for the new device…")
                    .foregroundStyle(.secondary)
                Button("Cancel pairing") {
                    controller.send(.cancelRequested)
                }
                .disabled(controller.state == .cancelling(pairing))
            case .consumed:
                Text("The new device is linked.")
                    .foregroundStyle(.green)
                Button("Done") {
                    controller.send(.dismissed)
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
            case .cancelled:
                Text("Pairing cancelled.")
                    .foregroundStyle(.secondary)
                Button("Close") {
                    controller.send(.dismissed)
                    onDismiss()
                }
            case .expired:
                Text("The pairing code expired.")
                    .foregroundStyle(.secondary)
                Button("Generate a new code") {
                    controller.send(.pairingRequested)
                }
                .buttonStyle(.borderedProminent)
            case let .failed(message):
                Text(message)
                    .foregroundStyle(.red)
                Button("Try Again") {
                    controller.send(.pairingRequested)
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Link a device")
    }

    private func qrImage(_ string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard
            let output = filter.outputImage?.transformed(
                by: CGAffineTransform(scaleX: 12, y: 12)
            )
        else {
            return nil
        }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

#Preview("Device enrollment") {
    DeviceEnrollmentScreen(
        controller: DeviceEnrollmentController(
            machine: DeviceEnrollmentMachine(
                actors: DeviceEnrollmentMachine.Actors(
                    startPairing: {
                        DeviceEnrollmentMachine.StartedPairing(
                            code: "alpha bravo delta echo",
                            pairingID: "preview-pairing",
                            expiresAt: 1_800_000_000_000,
                            link: URL(
                                string: "https://agentp.lease/link#code=alpha%20bravo%20delta%20echo"
                            )!
                        )
                    },
                    waitForStatus: { _ in
                        try await Task.sleep(for: .seconds(60))
                        return "expired"
                    },
                    cancel: { _ in }
                )
            )
        )
    )
}
