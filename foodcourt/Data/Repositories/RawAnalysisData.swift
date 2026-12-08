import Foundation

enum RawAnalysisFile: String, CaseIterable {
    case trajectoryCSV = "trajectories.csv"
    case trajectoryParquet = "trajectories.parquet"
    case performance = "performance.json"
    case renderReplay = "render_replay.jsonl.gz"
}

struct AnalysisRunMetadata: Codable {
    struct Camera: Codable {
        let id: String
        let label: String
        let sourceFile: String
        let frameWidth: Int
        let frameHeight: Int
        let timelineStartSec: Double
        let sourceStartSec: Double
        let durationSec: Double?
        let timeOffsetSec: Double
        let calibration: CalibrationDTO?
    }

    let submittedAt: Date
    let mode: String
    let blurPeople: Bool
    let cameras: [Camera]

    init(request: JobRequestDTO) {
        submittedAt = .now
        mode = request.mode
        blurPeople = request.options.blurPeople
        cameras = request.cameras.map { camera in
            Camera(id: camera.cameraId, label: camera.label,
                   sourceFile: URL(fileURLWithPath: camera.videoPath).lastPathComponent,
                   frameWidth: camera.frameWidth, frameHeight: camera.frameHeight,
                   timelineStartSec: camera.startSec, sourceStartSec: camera.startSec + camera.timeOffsetSec,
                   durationSec: camera.durationSec, timeOffsetSec: camera.timeOffsetSec,
                   calibration: camera.calibration)
        }
    }
}
