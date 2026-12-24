import MaqsUI
import SwiftUI

/// The still picture just drawn, with the button that shares it.
struct SharePictureSheet: View {
    let picture: SharePicture
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let image = Image(uiImage: picture.snapshot.image)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("Picture of the map")
                    if !picture.snapshot.isComplete {
                        Label("Some of the map could not be loaded, so parts of the picture are empty.",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                    ShareLink(item: image, preview: SharePreview("Map", image: image))
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            }
            .navigationTitle("Share picture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
