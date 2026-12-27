import Foundation
import CleanCore

/// Dry run (`--icon-tour`): drives the menu bar icon through every state, like the mockup's `TOUR`,
/// in a loop. It feeds the real animator with made-up inputs; the app's state is left alone.
@MainActor
final class MiniIconTour {
    enum Action: Equatable {
        case none
        case start
        case finish, stop, fail
        case level(DiskLevel)
    }

    /// The mockup's `TOUR`: what happens, then how long to wait before the next step.
    static let steps: [(Action, Double)] = [
        (.none, 1.3), (.start, 3.7), (.finish, 3.8),
        (.level(.warning), 3.6), (.level(.critical), 3.6),
        (.start, 3.6), (.fail, 3.8),
        (.start, 3.9), (.finish, 3.8),
        (.level(.warning), 2.8), (.level(.normal), 2.6), (.level(.critical), 2.6),
        (.start, 3.2), (.stop, 2.6), (.level(.normal), 2.4),
    ]

    /// The free-space text shown for each level (the mockup's `GB`).
    static func title(_ level: DiskLevel) -> String {
        switch level {
        case .warning: "12 GB"
        case .critical: "4.2 GB"
        default: "38 GB"
        }
    }

    var trace: ((String) -> Void)?
    private let show: (MenuBarLabel.Content) -> Void
    private var inputs = MiniIconAnimator.Inputs(level: .normal)
    private var index = 0
    private var timer: Timer?

    init(show: @escaping (MenuBarLabel.Content) -> Void) {
        self.show = show
    }

    func start() {
        index = 0
        inputs = MiniIconAnimator.Inputs(level: .normal)
        run()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func run() {
        let (action, wait) = Self.steps[index]
        apply(action)
        trace?("icon tour: step \(index + 1)/\(Self.steps.count) \(Self.describe(action))")
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.index = (self.index + 1) % Self.steps.count
                self.run()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Applies one step to the inputs and shows them. Internal so tests can walk the tour.
    func apply(_ action: Action) {
        switch action {
        case .none: break
        case .start: inputs.cleaning = true
        case .finish:
            // The mockup's "finishes by itself" also brings the space back to normal.
            inputs.cleaning = false
            inputs.level = .normal
            inputs.lastRun = .init()
        case .stop:
            inputs.cleaning = false
            inputs.lastRun = .init(stopped: true)
        case .fail:
            inputs.cleaning = false
            inputs.lastRun = .init(failed: true)
        case .level(let level): inputs.level = level
        }
        show(MenuBarLabel.Content(icon: inputs, title: Self.title(inputs.level)))
    }

    static func describe(_ action: Action) -> String {
        switch action {
        case .none: "space is fine"
        case .start: "a clean starts"
        case .finish: "it finishes by itself"
        case .stop: "the user stops it"
        case .fail: "it fails"
        case .level(let l): "space is \(l)"
        }
    }
}
