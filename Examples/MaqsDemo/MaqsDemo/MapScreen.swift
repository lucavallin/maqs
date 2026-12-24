import MaqsCore
import MaqsUI
import SwiftUI

/// The one screen: the map, the app's own chrome over it, and the sheets.
struct MapScreen: View {
    @Bindable var model: DemoModel
    /// How much of the map's bottom a sheet that keeps the map in use covers, in points; 0 for none. Only the
    /// sight-line sheet writes it.
    @State private var sheetHeight: CGFloat = 0

    var body: some View {
        // The map runs under the status bar and the bottom bar; its centre and fitted boxes keep to what they leave
        // free. The reader keeps to the safe area, so its insets count the bars: a reader that ignores it reports zero
        // insets. Only the map ignores it.
        GeometryReader { proxy in
            MaqsMapView(map: model.map)
                .ignoresSafeArea()
                .onChange(of: proxy.safeAreaInsets, initial: true) { _, insets in updateInsets(insets) }
                .onChange(of: sheetHeight) { updateInsets(proxy.safeAreaInsets) }
        }
        .safeAreaInset(edge: .bottom) { BottomBar(model: model) }
        .overlay(alignment: .top) {
            HStack(alignment: .top) {
                Banners(model: model)
                Spacer(minLength: 8)
                MapButtons(model: model)
            }
            .padding(.horizontal)
        }
        .onAppear {
            model.map.show(DemoModel.startArea)
            model.growingTrack.startIfAsked()
        }
        .task { await model.start() }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .regions: RegionsSheet(model: model)
            case .trailSearch: TrailSearchSheet(model: model)
            case .sightLine: SightLineSheet(model: model, height: $sheetHeight)
            case .trail(let trail): TrailRecordSheet(model: model, trail: trail)
            case .place(let place): PlaceRecordSheet(place: place)
            case .picture(let picture): SharePictureSheet(picture: picture)
            }
        }
    }
}

extension MapScreen {
    /// The bars, or a sheet the map stays usable above, whichever covers more of the bottom.
    private func updateInsets(_ safeArea: EdgeInsets) {
        var insets = safeArea
        insets.bottom = max(insets.bottom, sheetHeight)
        model.map.contentInsets = insets
    }
}

/// The credits and the buttons that open the sheets.
private struct BottomBar: View {
    let model: DemoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MapAttributionView(map: model.map)
            HStack {
                SheetButton("Regions", systemImage: "square.and.arrow.down") { model.sheet = .regions }
                Spacer()
                SheetButton("Trails", systemImage: "figure.hiking") { model.sheet = .trailSearch }
                Spacer()
                SheetButton("Sight line", systemImage: "eye") { model.sheet = .sightLine }
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background(.regularMaterial)
    }
}

/// The app's own camera buttons, since the map draws no compass and no location button, the one that starts and stops a
/// growing track, the one that makes a picture of the map to share and, with areas installed, the one that fills them.
private struct MapButtons: View {
    let model: DemoModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 8) {
            Button {
                model.locationButtonTapped()
            } label: {
                Image(systemName: model.locationButton.systemImage)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(model.locationButton.label)
            Button {
                model.map.resetNorth()
            } label: {
                Image(systemName: "location.north.line")
                    .rotationEffect(.degrees(-model.map.camera.heading))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Turn the map to north")
            Button {
                if model.growingTrack.isRunning { model.growingTrack.stop() } else { model.growingTrack.start() }
            } label: {
                Image(systemName: model.growingTrack.isRunning ? "stop.circle.fill" : "record.circle")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(model.growingTrack.isRunning ? "Stop the growing track" : "Growing track")
            Button {
                // Not stored: the model lives as long as the app, and the picture has its own time limit.
                Task { await model.sharePicture(dark: colorScheme == .dark) }
            } label: {
                Image(systemName: "photo")
                    .opacity(model.isDrawingPicture ? 0 : 1)
                    .overlay { if model.isDrawingPicture { ProgressView() } }
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(model.isDrawingPicture)
            .accessibilityLabel("Share picture")
            if model.hasAreas {
                Button {
                    // Not stored: the model lives as long as the app, and the reading ends by itself.
                    Task { await model.toggleAreaFill() }
                } label: {
                    Image(systemName: model.areaFill == nil ? "square.grid.2x2" : "square.grid.2x2.fill")
                        .opacity(model.areaReads.isReading ? 0 : 1)
                        .overlay { if model.areaReads.isReading { ProgressView() } }
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(model.areaReads.isReading)
                .accessibilityLabel(model.areaFill == nil ? "Fill the municipalities by their roads" : "Clear the municipalities")
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// What the map reports that the user should know: no network, paused tiles, a style error, a download to offer
/// or in progress, and the demo's own last problem.
private struct Banners: View {
    let model: DemoModel

    var body: some View {
        let downloads = model.downloads
        let banners = anyBanner(downloading: !downloads.isEmpty)
        VStack(alignment: .leading, spacing: 6) {
            if model.map.connectivity == .offline {
                Label("Offline: the map shows the downloaded regions and what it saw before.", systemImage: "wifi.slash")
            }
            if model.map.onlineTilesPaused {
                Label("The tile server asked the map to slow down; online tiles resume shortly.", systemImage: "pause.circle")
            }
            if let error = model.map.lastError {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
            }
            ForEach(downloads, id: \.id) { download in
                ProgressView(value: download.fraction) { Text("Downloading \(download.name)") }
            }
            if let region = model.map.uninstalledRegion {
                HStack {
                    Text("\(region.displayName) is not downloaded.")
                    Button("Download \(region.totalBytes.formatted(.byteCount(style: .file)))") {
                        model.install(region.id)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if let message = model.message {
                HStack(alignment: .top) {
                    Text(message)
                    Button {
                        model.message = nil
                    } label: {
                        // The footnote-sized symbol alone would be a small target; the frame makes it 44 pt.
                        Label("Dismiss", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
        }
        .font(.footnote)
        .padding(banners ? 10 : 0)
        .background(.regularMaterial.opacity(banners ? 1 : 0), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Whether any banner shows, so the material is drawn only behind one.
    private func anyBanner(downloading: Bool) -> Bool {
        model.map.connectivity == .offline || model.map.onlineTilesPaused || model.map.lastError != nil
            || downloading || model.map.uninstalledRegion != nil || model.message != nil
    }
}
