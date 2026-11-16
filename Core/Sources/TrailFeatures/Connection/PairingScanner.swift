import SwiftUI
import Vision
import VisionKit

struct PairingScanner: UIViewControllerRepresentable {
    var completion: (Result<String, any Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                   qualityLevel: .balanced, recognizesMultipleItems: false,
                                                   isGuidanceEnabled: true, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        do {
            try controller.startScanning()
        } catch {
            Task { @MainActor in context.coordinator.finish(.failure(error)) }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let completion: (Result<String, any Error>) -> Void
        private var finished = false

        init(completion: @escaping (Result<String, any Error>) -> Void) {
            self.completion = completion
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    dataScanner.stopScanning()
                    finish(.success(text))
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(.failure(error))
        }

        func finish(_ result: Result<String, any Error>) {
            guard !finished else { return }
            finished = true
            completion(result)
        }
    }
}
