import Foundation
import Observation

/// Follows observable values outside SwiftUI, such as from a Metal view.
enum Watch {
    /// Calls `changed` on the main thread after anything `read` touches changes, for as long as
    /// `owner` exists. Several changes in a row call it once.
    static func follow<Owner: AnyObject>(_ owner: Owner, _ read: @escaping (Owner) -> Void,
                                         _ changed: @escaping (Owner) -> Void) {
        withObservationTracking { read(owner) } onChange: { [weak owner] in
            DispatchQueue.main.async {
                guard let owner else { return }
                follow(owner, read, changed)
                changed(owner)
            }
        }
    }
}
