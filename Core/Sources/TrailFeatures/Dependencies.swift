import ComposableArchitecture
import CoreGraphics
import Foundation
import TrailData
import TrailDomain

extension StudyClient: DependencyKey {
    package static let liveValue = LiveStudyClient.client
}

struct PhotoClient: Sendable {
    var prepare: @Sendable (Data, CGRect?, Bool) async throws -> PreparedPhoto
}

extension PhotoClient: DependencyKey {
    static let liveValue = Self(prepare: PhotoRecognition.prepare)
}

extension DependencyValues {
    var study: StudyClient {
        get { self[StudyClient.self] }
        set { self[StudyClient.self] = newValue }
    }
    var photo: PhotoClient {
        get { self[PhotoClient.self] }
        set { self[PhotoClient.self] = newValue }
    }
}

func shownError(_ error: any Error, fallback: String) -> String {
    (error as? TrailError)?.localizedDescription ?? (error as? LocalizedError)?.errorDescription ?? fallback
}
