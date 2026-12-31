import SwiftUI

@main
struct AudioConverterApp: App {
    @StateObject private var viewModel = AudioConverterViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingFileURL(url)
                }
        }
    }
}
