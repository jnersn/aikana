import SwiftUI

@main
struct AikanaApp: App {
    /// Not private, so that a test can see that it does not watch.
    @State var model: WatchModel
    @State private var updater: Updater?

    init() {
        let model = WatchModel.live()
        model.start(unlessHostingTests: WatchModel.isHostingTests, wakes: WatchModel.systemWakes())
        _model = State(initialValue: model)
        _updater = State(initialValue: Updater.forThisBuild(hostingTests: WatchModel.isHostingTests))
    }

    var body: some Scene {
        MenuBarExtra {
            StatusMenuView(model: model, updater: updater)
        } label: {
            Image(model.menuBarImageName)
                .accessibilityLabel("Aikana: \(model.headline)")
        }
        .menuBarExtraStyle(.window)
    }
}
