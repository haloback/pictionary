import SwiftUI

struct ContentView: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottom) {
            switch model.screen {
            case .start: StartView()
            case .variations: WallView()
            case .editor:
                switch model.editorFace {
                case .studio: StudioView()
                case .notes: ReviewView()
                case .hand: EditorView()
                }
            }
            if let t = model.toast {
                Toast(text: t)
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: t) {
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        withAnimation { self.model.toast = nil }
                    }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.toast)
        .tint(Theme.accent)
        .onAppear { model.applyAppearance() }
        .onChange(of: model.screen) { _, _ in self.model.applyAppearance() }
        .onChange(of: model.editorFace) { _, _ in self.model.applyAppearance() }
        .sheet(isPresented: $model.showExport) { ExportSheet().environment(model) }
        .sheet(isPresented: $model.showSeries) { SeriesSheet().environment(model) }
        .sheet(isPresented: $model.showPaperback) { PaperbackSheet().environment(model) }
        .sheet(isPresented: $model.showCompare) { CompareSheet().environment(model) }
        .sheet(isPresented: $model.showShortcuts) { ShortcutsSheet() }
        .sheet(isPresented: Binding(get: { model.showDecor != nil }, set: { if !$0 { model.showDecor = nil } })) {
            DecorBrowserSheet(kind: model.showDecor, palette: model.document.palette) { model.addDecor($0) }
        }
        .sheet(isPresented: $model.showTemplates) { TemplateBrowserSheet().environment(model) }
        .sheet(isPresented: $model.showSaveTemplate) { SaveTemplateSheet().environment(model) }
        .sheet(isPresented: $model.showMaterialBackground) {
            MaterialPickerSheet(purpose: .background, palette: model.document.palette) { model.addMaterialFill($0) }
        }
    }
}
