import AppKit
import AppleVisionCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(Translation)
import Translation
#endif

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
    @State private var isTargeted = false
    @State private var showsFlaggedLinesOnly = false

    private var statusStyle: ViewStatusStyle {
        if viewModel.isProcessing {
            return .processing
        }

        if hasError {
            return .error
        }
        let message = viewModel.statusMessage.lowercased()
        if message.contains("completed") || message.hasPrefix("saved") {
            return .success
        }
        if viewModel.hasPendingExport {
            return .reviewing
        }
        if !viewModel.droppedURLs.isEmpty {
            return .ready
        }
        return .idle
    }

    /// Errors are detected first: an error message such as "couldn't be saved"
    /// must not be shown as a success.
    private var hasError: Bool {
        let message = viewModel.statusMessage.lowercased()
        let detail = viewModel.statusDetail.lowercased()
        return detail.contains("stopped before completion")
            || ["unable", "failed", "error", "couldn’t", "couldn't", "could not", "doesn’t exist", "not found"]
                .contains { message.contains($0) }
    }

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text("Something went wrong")
                    .font(.headline)
                Text(viewModel.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let lowDiskSpaceHint {
                    Label(lowDiskSpaceHint, systemImage: "internaldrive")
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.red.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.3), lineWidth: 1)
        )
    }

    /// Vision and PDF rendering fail with vague errors when the disk is full,
    /// so point that out when free space is low.
    private var lowDiskSpaceHint: String? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage,
              available < 5_000_000_000
        else {
            return nil
        }
        let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
        return "Your Mac is almost out of storage (\(free) free). Free up a few GB and try again."
    }

    private var isReviewing: Bool {
        guard viewModel.hasPendingExport, let report = viewModel.reviewReport else {
            return false
        }
        return !report.issues.isEmpty
    }

    var body: some View {
        translationManagedContent {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 270, ideal: 300, max: 360)
            } detail: {
                workspace
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        footerBar
                    }
                    .toolbar { toolbarContent }
            }
            .navigationTitle("AppleVision OCR")
        }
        .frame(minWidth: 960, idealWidth: 1200, minHeight: 640, idealHeight: 780)
        .animation(.easeInOut(duration: 0.2), value: isTargeted)
        .animation(.easeInOut(duration: 0.2), value: viewModel.isProcessing)
        .animation(.easeInOut(duration: 0.2), value: viewModel.generatedFiles)
        .animation(.easeInOut(duration: 0.2), value: viewModel.droppedURLs)
        .task {
            await viewModel.refreshTranslationAvailability()
        }
        .onChange(of: viewModel.translationTarget) { _ in
            Task {
                await viewModel.refreshTranslationAvailability()
            }
        }
        .onChange(of: viewModel.translationProvider) { _ in
            Task {
                await viewModel.refreshTranslationAvailability()
            }
        }
    }

    @ViewBuilder
    private func translationManagedContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
#if canImport(Translation)
        if #available(macOS 15.0, *) {
            content()
                .modifier(
                    ReviewedTranslationTaskModifier(
                        descriptor: viewModel.pendingTranslationConfiguration,
                        sourceText: viewModel.pendingTranslationText,
                        onSuccess: { translatedText in
                            viewModel.finishPendingTranslation(with: translatedText)
                        },
                        onFailure: { error in
                            viewModel.failPendingTranslation(with: error)
                        }
                    )
                )
        } else {
            content()
        }
#else
        content()
#endif
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                presentFilePicker()
            } label: {
                Label("Add Files", systemImage: "plus")
            }
            .help("Add images, PDFs or folders (⌘O)")
            .keyboardShortcut("o", modifiers: .command)
            .disabled(viewModel.isProcessing || viewModel.hasPendingExport)

            Button {
                viewModel.openOutputDirectory()
            } label: {
                Label("Show Output Folder", systemImage: "folder")
            }
            .help("Open the folder where files are saved")

            Menu {
                Button("Clear File List") {
                    clearFiles()
                }
                .disabled(viewModel.droppedURLs.isEmpty || viewModel.isProcessing || viewModel.hasPendingExport)

                Divider()

                Button("Open Logs in Console") {
                    viewModel.openLogs()
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .help("More actions")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                SidebarSection(title: "Arabic Text", footnote: "Which version of the text to save.") {
                    OptionRow(
                        title: "Both Versions",
                        subtitle: "With and without vowel marks",
                        symbol: "square.split.2x1",
                        isSelected: viewModel.outputMode == .both
                    ) {
                        viewModel.outputMode = .both
                    }
                    OptionRow(
                        title: "With Harakat",
                        subtitle: "Keep the vowel marks",
                        symbol: "character.textbox",
                        isSelected: viewModel.outputMode == .withHarakat
                    ) {
                        viewModel.outputMode = .withHarakat
                    }
                    OptionRow(
                        title: "Without Harakat",
                        subtitle: "Remove the vowel marks",
                        symbol: "textformat",
                        isSelected: viewModel.outputMode == .withoutHarakat
                    ) {
                        viewModel.outputMode = .withoutHarakat
                    }
                }

                SidebarSection(title: "Save As", footnote: nil) {
                    OptionRow(
                        title: "Text Files",
                        subtitle: "Plain .txt files",
                        symbol: "doc.plaintext",
                        isSelected: viewModel.exportChoice == .text
                    ) {
                        viewModel.exportChoice = .text
                    }
                    OptionRow(
                        title: "Searchable PDF",
                        subtitle: "Looks like the original, text is selectable",
                        symbol: "doc.richtext",
                        isSelected: viewModel.exportChoice == .searchablePDF
                    ) {
                        viewModel.exportChoice = .searchablePDF
                    }
                    OptionRow(
                        title: "Text and PDF",
                        subtitle: "Save both kinds of file",
                        symbol: "doc.on.doc",
                        isSelected: viewModel.exportChoice == .both
                    ) {
                        viewModel.exportChoice = .both
                    }
                }

                SidebarSection(title: "PDF Pages", footnote: "Always read the page if a PDF's own text is garbled.") {
                    OptionRow(
                        title: "Use PDF Text First",
                        subtitle: "Faster when the PDF already has text",
                        symbol: "bolt",
                        isSelected: viewModel.pdfTextMode == .preferEmbeddedText
                    ) {
                        viewModel.pdfTextMode = .preferEmbeddedText
                    }
                    OptionRow(
                        title: "Always Read the Page",
                        subtitle: "Run OCR on every PDF page",
                        symbol: "doc.viewfinder",
                        isSelected: viewModel.pdfTextMode == .ocrOnly
                    ) {
                        viewModel.pdfTextMode = .ocrOnly
                    }
                }

                SidebarSection(title: "Review", footnote: nil) {
                    Toggle(isOn: $viewModel.reviewBeforeExport) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Check uncertain lines")
                                .font(.callout.weight(.medium))
                            Text("Pause before saving if some lines look wrong")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }

                outputFolderSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .disabled(viewModel.isProcessing)
        }
    }

    private var outputFolderSection: some View {
        SidebarSection(title: "Save To", footnote: nil) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: viewModel.outputDirectory.path))
                    .resizable()
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.outputDirectory.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(abbreviatedPath(viewModel.outputDirectory))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(viewModel.outputDirectory.path)
                }

                Spacer(minLength: 6)

                Button("Change…") {
                    viewModel.chooseOutputDirectory()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Workspace

    @ViewBuilder
    private var workspace: some View {
        if isReviewing, let report = viewModel.reviewReport {
            if viewModel.isFullReviewActive {
                fullReviewWorkspace
            } else {
                ScrollView(.vertical) {
                    checkpointReviewPanel(report)
                        .padding(28)
                        .frame(maxWidth: 900)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            ScrollView(.vertical) {
                VStack(spacing: 20) {
                    if hasError, !viewModel.isProcessing {
                        errorBanner
                    }

                    if viewModel.isProcessing {
                        processingCard
                    } else if viewModel.droppedURLs.isEmpty {
                        dropZone
                    } else {
                        queueCard
                    }

                    if !viewModel.generatedFiles.isEmpty, !viewModel.isProcessing {
                        generatedFilesPanel
                    }
                }
                .padding(28)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if isTargeted, !viewModel.droppedURLs.isEmpty {
                    dropOverlay
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
                handleDrop(providers)
            }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(isTargeted ? 0.2 : 0.1))
                    .frame(width: 92, height: 92)
                Image(systemName: isTargeted ? "arrow.down.doc.fill" : "doc.text.viewfinder")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 8) {
                Text(isTargeted ? "Drop to Add" : "Drop Your Pages Here")
                    .font(.title2.weight(.semibold))

                Text("Photos, scans, PDFs or a whole folder. Pages are read in order, right on your Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            Button {
                presentFilePicker()
            } label: {
                Label("Choose Files…", systemImage: "plus")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("or press ⌘O")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 380)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.5, dash: [8, 6])
                )
        )
        .contentShape(Rectangle())
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
            .overlay(
                Label("Drop to add more pages", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
            )
            .padding(16)
            .allowsHitTesting(false)
    }

    private var queueCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(queueTitle)
                        .font(.title3.weight(.semibold))
                    Text("Drop more here, or press Read Pages to start.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add More…") {
                    presentFilePicker()
                }
                Button("Clear") {
                    clearFiles()
                }
            }
            .padding(18)

            Divider()

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(viewModel.droppedURLs, id: \.self) { url in
                        QueuedFileRow(url: url) {
                            removeFile(url)
                        }
                        if url != viewModel.droppedURLs.last {
                            Divider().padding(.leading, 56)
                        }
                    }
                }
            }
            .frame(maxHeight: 300)

            Divider()

            HStack(spacing: 12) {
                Label(settingsSummary, systemImage: "slider.horizontal.3")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Button {
                    viewModel.processDroppedItems()
                } label: {
                    Label("Read Pages", systemImage: "text.viewfinder")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Start reading (⌘↩)")
            }
            .padding(18)
        }
        .cardStyle()
    }

    private var processingCard: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)

            VStack(spacing: 6) {
                Text("Reading Your Pages")
                    .font(.title2.weight(.semibold))
                Text(viewModel.currentProcessingLabel ?? "Getting ready…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(spacing: 8) {
                ProgressView(value: viewModel.progressValue)
                    .progressViewStyle(.linear)

                HStack {
                    Text("\(viewModel.completedUnitCount) of \(max(viewModel.totalUnitCount, 1)) done")
                    Spacer()
                    Text(viewModel.estimatedTimeRemaining ?? "Estimating time left…")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 420)
        }
        .padding(40)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 320)
        .cardStyle()
    }

    private var generatedFilesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Saved Files", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Text("\(viewModel.generatedFiles.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(viewModel.generatedFiles)
                }
            }
            .padding(18)

            Divider()

            VStack(spacing: 0) {
                ForEach(viewModel.generatedFiles, id: \.path) { fileURL in
                    GeneratedFileRow(url: fileURL, tag: generatedFileTag(for: fileURL))
                    if fileURL != viewModel.generatedFiles.last {
                        Divider().padding(.leading, 56)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .cardStyle()
    }

    private func generatedFileTag(for fileURL: URL) -> String? {
        let name = fileURL.lastPathComponent.lowercased()
        if fileURL.pathExtension.lowercased() == "pdf" {
            return "Searchable PDF"
        }
        if name.contains("without_harakat") {
            return "Without Harakat"
        }
        if name.contains("with_harakat") {
            return "With Harakat"
        }
        for target in ["english", "french", "spanish", "german"] where name.contains("translated_\(target)") {
            return "Translated · \(target.capitalized)"
        }
        return nil
    }

    // MARK: - Checkpoint review

    private func checkpointReviewPanel(_ report: OCRReviewReport) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            checkpointHeader(report)

            VStack(alignment: .leading, spacing: 14) {
                ForEach(report.issues) { issue in
                    checkpointIssueRow(issue)
                }
            }

            appleIntelligencePanel
            translationPanel
        }
    }

    private func checkpointHeader(_ report: OCRReviewReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(report.issues.count == 1 ? "Check 1 Uncertain Line" : "Check \(report.issues.count) Uncertain Lines")
                        .font(.title2.weight(.semibold))
                    Text("Fix these lines first. Then save now, or open the full review to read every page next to its text.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    if report.criticalCount > 0 {
                        StatChip(value: report.criticalCount, label: "critical", color: .red)
                    }
                    if report.warningCount > 0 {
                        StatChip(value: report.warningCount, label: report.warningCount == 1 ? "warning" : "warnings", color: .orange)
                    }
                    let pages = affectedPageCount(report)
                    StatChip(value: pages, label: pages == 1 ? "page" : "pages", color: .secondary)
                }
            }

            HStack(spacing: 10) {
                Menu {
                    Button("Use All Suggestions") {
                        viewModel.useSuggestedTextForAll()
                    }
                    Button("Use Suggestions for Critical Lines Only") {
                        viewModel.useSuggestedTextForCritical()
                    }
                    Divider()
                    Button("Undo All Changes") {
                        viewModel.restoreAllOCRText()
                    }
                } label: {
                    Label("Quick Fixes", systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer()

                Button("Save Now") {
                    viewModel.exportPendingOutputs()
                }
                .controlSize(.large)
                .help("Save the files with the text as it is now")

                Button {
                    viewModel.openFullReview()
                } label: {
                    Label("Review Every Page", systemImage: "book.pages")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20)
        .cardStyle()
    }

    private func checkpointIssueRow(_ issue: OCRReviewIssue) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SeverityBadge(severity: issue.severity)
                Text(issueLocation(issue))
                    .font(.callout.weight(.medium))
                Text(issueFilename(issue))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    viewModel.revealSource(for: issue)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show the original file in Finder")
            }

            HStack(alignment: .top, spacing: 16) {
                if issue.boundingBox != nil {
                    CheckpointIssuePreview(issue: issue)
                }

                VStack(alignment: .leading, spacing: 12) {
                    FieldCaption("Read as")
                    ArabicText(issue.originalText, size: 17)
                        .foregroundStyle(.secondary)

                    FieldCaption("Save as")
                    ArabicTextField(
                        text: Binding(
                            get: { viewModel.reviewText(for: issue) },
                            set: { viewModel.setReviewText($0, for: issue) }
                        ),
                        lineLimit: 1...4
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            issueSuggestions(issue)
            issueActions(issue)

            if issue.boundingBox == nil {
                noPictureNote
            }

            if !issue.reasons.isEmpty {
                Label(issue.reasons.joined(separator: " "), systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .cardStyle()
        .overlay(alignment: .leading) {
            severityStripe(issue.severity)
        }
    }

    @ViewBuilder
    private func issueSuggestions(_ issue: OCRReviewIssue) -> some View {
        if let suggestedText = issue.suggestedText {
            SuggestionCallout(
                title: "Suggested fix",
                symbol: "wand.and.stars",
                text: suggestedText,
                detail: nil,
                tint: .accentColor
            )
        }

        if let aiSuggestion = viewModel.appleIntelligenceSuggestion(for: issue) {
            SuggestionCallout(
                title: "Apple Intelligence",
                symbol: "sparkles",
                text: aiSuggestion.correctedText,
                detail: aiSuggestion.reason,
                tint: .purple
            )
        }

        if let error = viewModel.appleIntelligenceError(for: issue) {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func issueActions(_ issue: OCRReviewIssue) -> some View {
        HStack(spacing: 8) {
            if issue.suggestedText != nil {
                Button("Use Suggestion") {
                    viewModel.useSuggestedText(for: issue)
                }
            }

            if viewModel.appleIntelligenceSuggestion(for: issue) != nil {
                Button("Use AI Fix") {
                    viewModel.useAppleIntelligenceSuggestion(for: issue)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    viewModel.suggestWithAppleIntelligence(for: issue)
                } label: {
                    if viewModel.isGeneratingAppleIntelligenceSuggestion(for: issue) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Asking…")
                        }
                    } else {
                        Label("Ask Apple Intelligence", systemImage: "sparkles")
                    }
                }
                .disabled(!viewModel.canUseAppleIntelligence || viewModel.isGeneratingAppleIntelligenceSuggestion(for: issue))
                .help(viewModel.canUseAppleIntelligence ? "Get a suggested fix for this line" : viewModel.appleIntelligenceAvailability.message)
            }

            Spacer()

            Button {
                viewModel.restoreOriginalText(for: issue)
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.borderless)
            .help("Go back to the text the app read")
        }
    }

    private var appleIntelligencePanel: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: viewModel.canUseAppleIntelligence ? "sparkles" : "sparkles.slash")
                .font(.title2)
                .foregroundStyle(viewModel.canUseAppleIntelligence ? Color.purple : Color.secondary)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text("Apple Intelligence")
                    .font(.headline)
                Text(viewModel.appleIntelligenceAvailability.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button {
                viewModel.suggestWithAppleIntelligenceForAllFlaggedLines()
            } label: {
                if viewModel.isGeneratingAppleIntelligenceForAllFlaggedLines {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Suggesting…")
                    }
                } else {
                    Text("Suggest Fixes for All")
                }
            }
            .disabled(!viewModel.canUseAppleIntelligence || viewModel.isGeneratingAppleIntelligenceForAllFlaggedLines)
        }
        .padding(18)
        .cardStyle()
    }

    private var translationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $viewModel.translateReviewedDocument) {
                HStack(spacing: 14) {
                    Image(systemName: "globe")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Translate When Saving")
                            .font(.headline)
                        Text("Also save a translated copy of the reviewed text.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .toggleStyle(.switch)
            .disabled(viewModel.isProcessing)

            if viewModel.translateReviewedDocument {
                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    SettingRow(label: "Service") {
                        Picker("Service", selection: $viewModel.translationProvider) {
                            ForEach(TranslationProvider.allCases) { provider in
                                Text(provider.displayName).tag(provider)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    SettingRow(label: "Language") {
                        Picker("Language", selection: $viewModel.translationTarget) {
                            ForEach(DocumentTranslationTarget.allCases) { language in
                                Text(language.displayName).tag(language)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if viewModel.translationProvider == .openAI {
                        SettingRow(label: "Model") {
                            Picker("Model", selection: $viewModel.openAITranslationModel) {
                                ForEach(OpenAITranslationModel.allCases) { model in
                                    Text(model.displayName).tag(model)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        SettingRow(label: "API key") {
                            HStack(spacing: 8) {
                                SecureField("sk-…", text: $viewModel.openAIAPIKey)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 280)
                                Button("Save") {
                                    viewModel.saveOpenAIAPIKey()
                                }
                                .disabled(viewModel.openAIAPIKey.isEmpty)
                                Button("Remove") {
                                    viewModel.clearOpenAIAPIKey()
                                }
                                .disabled(viewModel.openAIAPIKey.isEmpty)
                            }
                        }

                        Text("Your key is kept in your Mac's Keychain.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 96)
                    }
                }
                .disabled(viewModel.isProcessing)

                Label(
                    viewModel.translationAvailability.message,
                    systemImage: viewModel.canTranslateReviewedDocument ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(viewModel.canTranslateReviewedDocument ? Color.green : Color.orange)
            }

            if let translationErrorMessage = viewModel.translationErrorMessage {
                Label(translationErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding(18)
        .cardStyle()
    }

    // MARK: - Full review

    private var fullReviewWorkspace: some View {
        Group {
            if let fullReviewState = viewModel.fullReviewState,
               let selectedPage = viewModel.selectedReviewPage {
                VStack(alignment: .leading, spacing: 0) {
                    fullReviewToolbar(fullReviewState: fullReviewState, selectedPage: selectedPage)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)

                    if fullReviewState.pages.count > 1 {
                        pageStrip(fullReviewState)
                            .padding(.bottom, 14)
                    }

                    Divider()

                    fullReviewWorkspaceBody(selectedPage)
                        .padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    private func pageStrip(_ fullReviewState: FullDocumentReviewState) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(fullReviewState.pages.enumerated()), id: \.element.id) { index, page in
                        Button {
                            viewModel.selectReviewPage(index: index)
                        } label: {
                            reviewPageChip(
                                page: page,
                                index: index,
                                isSelected: index == fullReviewState.selectedPageIndex
                            )
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(.horizontal, 24)
            }
            .onChange(of: fullReviewState.selectedPageIndex) { index in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
        }
    }

    private func fullReviewToolbar(fullReviewState: FullDocumentReviewState, selectedPage: ReviewedPage) -> some View {
        HStack(spacing: 14) {
            Button {
                viewModel.returnToCheckpointReview()
            } label: {
                Label("Uncertain Lines", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help("Go back to the list of uncertain lines")

            Divider().frame(height: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(reviewPageTitle(selectedPage))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(selectedPage.lineCount) line\(selectedPage.lineCount == 1 ? "" : "s") on this page")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Picker("View", selection: Binding(
                get: { viewModel.fullReviewMode },
                set: { viewModel.selectFullReviewMode($0) }
            )) {
                ForEach(FullReviewMode.allCases) { mode in
                    Text(mode == .page ? "Whole Page" : "Line by Line").tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            HStack(spacing: 2) {
                Button {
                    viewModel.goToPreviousReviewPage()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 18)
                }
                .disabled(!viewModel.canGoToPreviousReviewPage)
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .help("Previous page (⌘←)")

                Text("\(fullReviewState.selectedPageIndex + 1) / \(fullReviewState.pages.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 52)

                Button {
                    viewModel.goToNextReviewPage()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 18)
                }
                .disabled(!viewModel.canGoToNextReviewPage)
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .help("Next page (⌘→)")
            }

            Button {
                viewModel.revealSource(for: selectedPage)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help("Show the original file in Finder")

            Button {
                viewModel.exportPendingOutputs()
            } label: {
                Label("Save Files", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .help("Save the reviewed files (⌘S)")
        }
    }

    @ViewBuilder
    private func fullReviewWorkspaceBody(_ page: ReviewedPage) -> some View {
        switch viewModel.fullReviewMode {
        case .page:
            HStack(alignment: .top, spacing: 16) {
                reviewPagePreviewCard(page)
                reviewPageTextEditorCard(page)
            }
        case .line:
            reviewLineReviewCard(page)
        }
    }

    private func reviewPagePreviewCard(_ page: ReviewedPage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Original", subtitle: URL(fileURLWithPath: page.sourcePath).lastPathComponent) {
                EmptyView()
            }

            ReviewPagePreview(page: page)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardStyle()
    }

    private func reviewPageTextEditorCard(_ page: ReviewedPage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Text", subtitle: "Edit freely. Changes are saved with the file.") {
                pageIssueBadge(page)
            }

            TextEditor(text: Binding(
                get: { viewModel.pageReviewText(for: page) },
                set: { viewModel.setPageReviewText($0, for: page) }
            ))
            .font(.system(size: 17))
            .lineSpacing(6)
            .scrollContentBackground(.hidden)
            .environment(\.layoutDirection, .rightToLeft)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )

            if let selectedLine = viewModel.selectedReviewLine, selectedLine.hasChanges {
                Label("Includes your line-by-line edits", systemImage: "checkmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardStyle()
    }

    private func reviewLineReviewCard(_ page: ReviewedPage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Line by Line", subtitle: lineByLineSubtitle(page)) {
                HStack(spacing: 12) {
                    if page.issueCount > 0 {
                        Toggle("Only lines to check", isOn: $showsFlaggedLinesOnly)
                            .toggleStyle(.checkbox)
                            .font(.callout)
                    }
                    pageIssueBadge(page)
                }
            }

            if !page.lines.isEmpty {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(visibleLines(in: page)) { line in
                            compactLineReviewRow(line)
                        }
                    }
                    .padding(.trailing, 4)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.largeTitle)
                    Text("No lines on this page")
                        .font(.headline)
                    Text("Switch to Whole Page to edit the page text.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardStyle()
    }

    private func compactLineReviewRow(_ line: ReviewedLine) -> some View {
        HStack(alignment: .top, spacing: 16) {
            if line.boundingBox != nil {
                CompactReviewLinePreview(line: line)
            }

            selectedLineEditorBody(line)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(line.issue == nil ? Color.primary.opacity(0.025) : severityColor(line.issue!.severity).opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            if let issue = line.issue {
                severityStripe(issue.severity)
            }
        }
    }

    private func selectedLineEditorBody(_ line: ReviewedLine) -> some View {
        let issue = line.issue
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Line \(line.lineIndex)")
                    .font(.callout.weight(.medium))
                if let issue {
                    SeverityBadge(severity: issue.severity)
                }
                if line.hasChanges {
                    Text("Edited")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                Spacer()
                if let confidence = line.confidence {
                    ConfidenceMeter(value: Double(confidence))
                }
            }

            FieldCaption("Read as")
            ArabicText(issue?.originalText ?? line.originalText, size: 16)
                .foregroundStyle(.secondary)

            FieldCaption("Save as")
            ArabicTextField(
                text: Binding(
                    get: { viewModel.reviewText(for: line) },
                    set: { viewModel.setReviewText($0, for: line) }
                ),
                lineLimit: 1...6
            )

            if let issue {
                issueSuggestions(issue)
                issueActions(issue)

                if !issue.reasons.isEmpty {
                    Label(issue.reasons.joined(separator: " "), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if line.hasChanges {
                HStack {
                    Spacer()
                    Button {
                        viewModel.setReviewText(line.originalText, for: line)
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func reviewPageChip(page: ReviewedPage, index: Int, isSelected: Bool) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(pageStatusColor(page))
                .frame(width: 7, height: 7)
            Text(pageChipTitle(page, index: index))
                .font(.callout.weight(isSelected ? .semibold : .regular))
            if page.issueCount > 0 {
                Text("\(page.issueCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .help(pageChipHelp(page))
    }

    private func pageStatusColor(_ page: ReviewedPage) -> Color {
        if page.criticalCount > 0 { return .red }
        if page.warningCount > 0 { return .orange }
        return .green
    }

    private func pageChipHelp(_ page: ReviewedPage) -> String {
        if page.issueCount == 0 {
            return "No uncertain lines"
        }
        var parts: [String] = []
        if page.criticalCount > 0 { parts.append("\(page.criticalCount) critical") }
        if page.warningCount > 0 { parts.append("\(page.warningCount) warning\(page.warningCount == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private func pageIssueBadge(_ page: ReviewedPage) -> some View {
        if page.issueCount > 0 {
            Label("\(page.issueCount) to check", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(page.criticalCount > 0 ? Color.red : Color.orange)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill((page.criticalCount > 0 ? Color.red : Color.orange).opacity(0.12)))
        } else {
            Label("Looks good", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        }
    }

    private func severityStripe(_ severity: OCRReviewSeverity) -> some View {
        UnevenStripe()
            .fill(severityColor(severity))
            .frame(width: 4)
            .padding(.vertical, 1)
    }

    private var noPictureNote: some View {
        Label("No picture for this line: its text came straight from the PDF. Choose \"Always Read the Page\" to compare against the scan.", systemImage: "photo.badge.exclamationmark")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func visibleLines(in page: ReviewedPage) -> [ReviewedLine] {
        guard showsFlaggedLinesOnly, page.issueCount > 0 else {
            return page.lines
        }
        return page.lines.filter { $0.issue != nil }
    }

    private func lineByLineSubtitle(_ page: ReviewedPage) -> String {
        if page.lines.contains(where: { $0.boundingBox != nil }) {
            return "Each line next to the part of the page it came from."
        }
        return "This page's text came from the PDF itself, so there are no line pictures."
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: statusStyle.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(statusStyle.color)

            Text(statusStyle.title)
                .font(.callout.weight(.semibold))

            Text(statusStyle == .error ? viewModel.statusMessage : viewModel.statusDetail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(statusStyle == .error ? viewModel.statusMessage : viewModel.statusDetail)

            Spacer(minLength: 16)

            if viewModel.isProcessing {
                ProgressView(value: viewModel.progressValue)
                    .progressViewStyle(.linear)
                    .frame(width: 140)
                if let estimate = viewModel.estimatedTimeRemaining {
                    Text(estimate)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    // MARK: - Helpers

    private var queueTitle: String {
        let count = viewModel.droppedURLs.count
        return count == 1 ? "1 Item Ready" : "\(count) Items Ready"
    }

    private var settingsSummary: String {
        let text: String
        switch viewModel.outputMode {
        case .both: text = "Both versions"
        case .withHarakat: text = "With harakat"
        case .withoutHarakat: text = "Without harakat"
        }
        let format: String
        switch viewModel.exportChoice {
        case .text: format = "Text files"
        case .searchablePDF: format = "Searchable PDF"
        case .both: format = "Text + PDF"
        }
        return "\(text) · \(format) · \(viewModel.outputDirectory.lastPathComponent)"
    }

    private func abbreviatedPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func presentFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .pdf, .folder]
        panel.prompt = "Add"
        panel.message = "Choose photos, scans, PDFs or folders to read."

        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            return
        }
        _ = handleDrop(panel.urls.map(Self.itemProvider(for:)))
    }

    /// Adds new items to the current list instead of replacing it, unless the
    /// previous batch has already been saved.
    @discardableResult
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let keepsExisting = viewModel.generatedFiles.isEmpty && !viewModel.hasPendingExport
        let existing = keepsExisting ? viewModel.droppedURLs.map(Self.itemProvider(for:)) : []
        if !keepsExisting {
            viewModel.generatedFiles = []
        }
        return viewModel.handleDrop(providers: existing + providers)
    }

    private static func itemProvider(for url: URL) -> NSItemProvider {
        NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
    }

    private func removeFile(_ url: URL) {
        viewModel.droppedURLs.removeAll { $0 == url }
        if viewModel.droppedURLs.isEmpty {
            clearFiles()
        }
    }

    private func clearFiles() {
        viewModel.droppedURLs = []
        viewModel.statusMessage = "Drop images or folders to begin."
        viewModel.statusDetail = "Drop images or folders to begin."
    }

    private func reviewPageTitle(_ page: ReviewedPage) -> String {
        let name = URL(fileURLWithPath: page.sourcePath).lastPathComponent
        if let pageNumber = page.pageNumber {
            return "\(name) · Page \(pageNumber)"
        }
        return name
    }

    private func pageChipTitle(_ page: ReviewedPage, index: Int) -> String {
        if let pageNumber = page.pageNumber {
            return "Page \(pageNumber)"
        }
        return URL(fileURLWithPath: page.sourcePath).deletingPathExtension().lastPathComponent
    }

    private func affectedPageCount(_ report: OCRReviewReport) -> Int {
        Set(report.issues.map { "\($0.sourcePath)#\($0.pageNumber ?? 0)" }).count
    }

    private func issueFilename(_ issue: OCRReviewIssue) -> String {
        URL(fileURLWithPath: issue.sourcePath).lastPathComponent
    }

    private func issueLocation(_ issue: OCRReviewIssue) -> String {
        if let pageNumber = issue.pageNumber {
            return "Page \(pageNumber), line \(issue.lineIndex)"
        }
        return "Line \(issue.lineIndex)"
    }
}

// MARK: - Shared styling

private func severityColor(_ severity: OCRReviewSeverity) -> Color {
    switch severity {
    case .critical:
        return .red
    case .warning:
        return .orange
    case .info:
        return .blue
    }
}

private struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: Color.black.opacity(0.06), radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private extension View {
    func cardStyle() -> some View {
        modifier(CardStyle())
    }
}

/// A thin bar with rounded left corners, used to mark a card's severity.
private struct UnevenStripe: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerSize: CGSize(width: 2, height: 2))
    }
}

private struct SidebarSection<Content: View>: View {
    let title: String
    let footnote: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 2) {
                content()
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )

            if let footnote {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One choice in a group of mutually exclusive options (radio-button style).
private struct OptionRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .frame(width: 20)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 6)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(backgroundFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var backgroundFill: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        return isHovering ? Color.primary.opacity(0.05) : Color.clear
    }
}

private struct QueuedFileRow: View {
    let url: URL
    let onRemove: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(kindDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .opacity(isHovering ? 1 : 0)
            .help("Remove from list")
            .accessibilityLabel("Remove \(url.lastPathComponent)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isHovering ? Color.primary.opacity(0.04) : Color.clear)
        .onHover { isHovering = $0 }
    }

    private var kindDescription: String {
        if url.hasDirectoryPath {
            return "Folder"
        }
        switch url.pathExtension.lowercased() {
        case "pdf":
            return "PDF document"
        case "":
            return "File"
        default:
            return "\(url.pathExtension.uppercased()) image"
        }
    }
}

private struct GeneratedFileRow: View {
    let url: URL
    let tag: String?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let tag {
                    Text(tag)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button("Open") {
                    NSWorkspace.shared.open(url)
                }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("Show in Finder")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isHovering ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct StatChip: View {
    let value: Int
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Text("\(value)")
                .font(.callout.weight(.bold).monospacedDigit())
            Text(label)
                .font(.callout)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

private struct SeverityBadge: View {
    let severity: OCRReviewSeverity

    var body: some View {
        Text(severity.displayName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(severityColor(severity))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(severityColor(severity).opacity(0.14)))
    }
}

private struct ConfidenceMeter: View {
    let value: Double

    var body: some View {
        HStack(spacing: 6) {
            ProgressView(value: min(max(value, 0), 1))
                .progressViewStyle(.linear)
                .tint(color)
                .frame(width: 54)
            Text("\(Int((value * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help("How sure the app is about this line")
    }

    private var color: Color {
        if value >= 0.8 { return .green }
        if value >= 0.5 { return .orange }
        return .red
    }
}

private struct FieldCaption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
    }
}

/// Arabic text, right-aligned and in a proportional font so harakat stay readable.
private struct ArabicText: View {
    let text: String
    let size: CGFloat

    init(_ text: String, size: CGFloat) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text)
            .font(.system(size: size))
            .lineSpacing(4)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .textSelection(.enabled)
    }
}

private struct ArabicTextField: View {
    @Binding var text: String
    let lineLimit: ClosedRange<Int>

    var body: some View {
        TextField("Type the correct text", text: $text, axis: .vertical)
            .font(.system(size: 17))
            .lineLimit(lineLimit)
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }
}

private struct SuggestionCallout: View {
    let title: String
    let symbol: String
    let text: String
    let detail: String?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            ArabicText(text, size: 16)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.08))
        )
    }
}

private struct SettingRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }
}

private struct PanelHeader<Accessory: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            accessory()
        }
    }
}

private struct ReviewPagePreview: View {
    let page: ReviewedPage

    @State private var previewImage: NSImage?
    @State private var didLoad = false

    var body: some View {
        ZoomableReviewSurface(
            image: previewImage,
            didLoad: didLoad,
            unavailableTitle: "Preview unavailable",
            unavailableMessage: "The page image could not be rendered for this source.",
            viewportSize: nil,
            showsCompactControls: false
        )
        .task(id: page.id) {
            previewImage = ReviewPreviewRenderer.pageImage(sourcePath: page.sourcePath, pageNumber: page.pageNumber)
            didLoad = true
        }
    }
}

private struct CompactReviewLinePreview: View {
    let line: ReviewedLine

    @State private var previewImage: NSImage?
    @State private var didLoad = false

    var body: some View {
        ZoomableReviewSurface(
            image: previewImage,
            didLoad: didLoad,
            unavailableTitle: line.boundingBox == nil ? "No crop" : "Preview unavailable",
            unavailableMessage: line.boundingBox == nil
                ? "This line has no crop geometry."
                : "The crop preview could not be rendered.",
            viewportSize: CGSize(width: 360, height: 156),
            showsCompactControls: true
        )
        .task(id: line.id) {
            previewImage = ReviewPreviewRenderer.image(for: line)
            didLoad = true
        }
    }
}

private struct CheckpointIssuePreview: View {
    let issue: OCRReviewIssue

    @State private var previewImage: NSImage?
    @State private var didLoad = false

    var body: some View {
        ZoomableReviewSurface(
            image: previewImage,
            didLoad: didLoad,
            unavailableTitle: "Preview unavailable",
            unavailableMessage: "The checkpoint crop could not be rendered.",
            viewportSize: CGSize(width: 280, height: 130),
            showsCompactControls: true
        )
        .task(id: issue.id) {
            previewImage = ReviewPreviewRenderer.image(for: issue)
            didLoad = true
        }
    }
}

private struct ZoomableReviewSurface: View {
    let image: NSImage?
    let didLoad: Bool
    let unavailableTitle: String
    let unavailableMessage: String
    let viewportSize: CGSize?
    let showsCompactControls: Bool

    @State private var zoomScale: CGFloat = 1.0
    @State private var committedOffset: CGSize = .zero
    @State private var dragOffset: CGSize = .zero
    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Button {
                    zoomScale = max(1.0, zoomScale - 0.25)
                    if zoomScale == 1.0 {
                        committedOffset = .zero
                        dragOffset = .zero
                    }
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .frame(width: 24, height: 20)
                }
                .disabled(image == nil || zoomScale <= 1.0)
                .help("Zoom out")

                Text("\(Int(zoomScale * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40)

                Button {
                    zoomScale = min(4.0, zoomScale + 0.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(width: 24, height: 20)
                }
                .disabled(image == nil || zoomScale >= 4.0)
                .help("Zoom in")

                Divider()
                    .frame(height: 14)
                    .padding(.horizontal, 4)

                Button {
                    zoomScale = 1.0
                    committedOffset = .zero
                    dragOffset = .zero
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 24, height: 20)
                }
                .disabled(image == nil || zoomScale == 1.0)
                .help("Fit to view")
            }
            .buttonStyle(.borderless)
            .controlSize(showsCompactControls ? .small : .regular)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.05)))

            GeometryReader { geometry in
                let viewport = resolvedViewportSize(in: geometry.size)
                Group {
                    if let image {
                        let baseSize = fittedImageSize(for: image, in: viewport)
                        let totalOffset = clampedOffset(
                            proposed: CGSize(
                                width: committedOffset.width + dragOffset.width,
                                height: committedOffset.height + dragOffset.height
                            ),
                            imageSize: baseSize,
                            viewportSize: viewport,
                            zoomScale: zoomScale
                        )

                        ZStack {
                            Color.clear

                            Image(nsImage: image)
                                .resizable()
                                .frame(width: baseSize.width, height: baseSize.height)
                                .scaleEffect(zoomScale, anchor: .center)
                                .offset(x: totalOffset.width, y: totalOffset.height)
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            guard zoomScale > 1 else { return }
                                            isDragging = true
                                            dragOffset = value.translation
                                        }
                                        .onEnded { value in
                                            guard zoomScale > 1 else {
                                                isDragging = false
                                                dragOffset = .zero
                                                return
                                            }
                                            committedOffset = clampedOffset(
                                                proposed: CGSize(
                                                    width: committedOffset.width + value.translation.width,
                                                    height: committedOffset.height + value.translation.height
                                                ),
                                                imageSize: baseSize,
                                                viewportSize: viewport,
                                                zoomScale: zoomScale
                                            )
                                            dragOffset = .zero
                                            isDragging = false
                                        }
                                )
                        }
                        .frame(width: viewport.width, height: viewport.height)
                        .contentShape(Rectangle())
                        .clipped()
                        .onHover { hovering in
                            isHovering = hovering
                            updateCursor(canPan: zoomScale > 1, hovering: hovering, dragging: isDragging)
                        }
                        .onChange(of: isDragging) { dragging in
                            updateCursor(canPan: zoomScale > 1, hovering: isHovering, dragging: dragging)
                        }
                        .onChange(of: zoomScale) { scale in
                            committedOffset = clampedOffset(
                                proposed: committedOffset,
                                imageSize: baseSize,
                                viewportSize: viewport,
                                zoomScale: scale
                            )
                            if scale <= 1 {
                                dragOffset = .zero
                            }
                            updateCursor(canPan: scale > 1, hovering: isHovering, dragging: isDragging)
                        }
                    } else if didLoad {
                        VStack(spacing: showsCompactControls ? 4 : 6) {
                            Image(systemName: "viewfinder")
                                .font(showsCompactControls ? .callout : .title3)
                            Text(unavailableTitle)
                                .font(showsCompactControls ? .caption.weight(.medium) : .callout.weight(.medium))
                            Text(unavailableMessage)
                                .font(showsCompactControls ? .caption2 : .caption)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView()
                            .controlSize(showsCompactControls ? .small : .regular)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: viewport.width, height: viewport.height)
            }
            .frame(
                width: viewportSize?.width,
                height: viewportSize?.height,
                alignment: .center
            )
            .frame(maxWidth: viewportSize == nil ? .infinity : nil, maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .onChange(of: image == nil) { _ in
            zoomScale = 1.0
            committedOffset = .zero
            dragOffset = .zero
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    private func resolvedViewportSize(in availableSize: CGSize) -> CGSize {
        if let viewportSize {
            return viewportSize
        }
        return CGSize(
            width: max(availableSize.width, 1),
            height: max(availableSize.height, 1)
        )
    }

    private func fittedImageSize(for image: NSImage, in viewport: CGSize) -> CGSize {
        guard image.size.width > 0, image.size.height > 0, viewport.width > 0, viewport.height > 0 else {
            return viewport
        }

        let widthRatio = viewport.width / image.size.width
        let heightRatio = viewport.height / image.size.height
        let scale = min(widthRatio, heightRatio)
        return CGSize(
            width: image.size.width * scale,
            height: image.size.height * scale
        )
    }

    private func clampedOffset(
        proposed: CGSize,
        imageSize: CGSize,
        viewportSize: CGSize,
        zoomScale: CGFloat
    ) -> CGSize {
        guard zoomScale > 1 else {
            return .zero
        }

        let scaledWidth = imageSize.width * zoomScale
        let scaledHeight = imageSize.height * zoomScale
        let maxX = max(0, (scaledWidth - viewportSize.width) / 2)
        let maxY = max(0, (scaledHeight - viewportSize.height) / 2)

        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func updateCursor(canPan: Bool, hovering: Bool, dragging: Bool) {
        guard hovering else {
            NSCursor.arrow.set()
            return
        }

        guard canPan else {
            NSCursor.arrow.set()
            return
        }

        if dragging {
            NSCursor.closedHand.set()
        } else {
            NSCursor.openHand.set()
        }
    }
}

private enum ViewStatusStyle {
    case idle
    case ready
    case processing
    case reviewing
    case success
    case error

    var title: String {
        switch self {
        case .idle:
            return "No Files Yet"
        case .ready:
            return "Ready"
        case .processing:
            return "Reading"
        case .reviewing:
            return "Waiting for Review"
        case .success:
            return "Saved"
        case .error:
            return "Needs Attention"
        }
    }

    var symbolName: String {
        switch self {
        case .idle:
            return "circle.dashed"
        case .ready:
            return "circle.fill"
        case .processing:
            return "arrow.triangle.2.circlepath"
        case .reviewing:
            return "eye.fill"
        case .success:
            return "checkmark.circle.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle:
            return .secondary
        case .ready:
            return .accentColor
        case .processing:
            return .blue
        case .reviewing:
            return .orange
        case .success:
            return .green
        case .error:
            return .red
        }
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct ReviewedTranslationTaskModifier: ViewModifier {
    let descriptor: TranslationSessionConfigurationDescriptor?
    let sourceText: String?
    let onSuccess: (String) -> Void
    let onFailure: (Error) -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onAppear {
                updateConfiguration()
            }
            .onChange(of: descriptor) { _, _ in
                updateConfiguration()
            }
            .translationTask(configuration) { session in
                guard let sourceText else {
                    configuration = nil
                    return
                }

                do {
                    let translatedText = try await AppleIntelligenceTranslationService.shared.translateDocument(
                        text: sourceText,
                        using: session
                    )
                    onSuccess(translatedText)
                } catch {
                    onFailure(error)
                }

                configuration = nil
            }
    }

    private func updateConfiguration() {
        guard let descriptor else {
            configuration = nil
            return
        }

        configuration = AppleIntelligenceTranslationService.configuration(for: descriptor.target)
    }
}
#endif
