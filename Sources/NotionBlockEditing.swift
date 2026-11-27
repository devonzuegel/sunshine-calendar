import AppKit
import SwiftUI

struct NotionBlockUpdate {
    let original: NotionPreviewBlock
    let richText: Data
    let checked: Bool
    static func normalized(_ spans: [NotionRichText]) throws -> Data {
        let runs = spans.map { span -> [String:Any] in
            var text: [String:Any] = ["content":span.plainText]
            if let href = span.href { text["link"] = ["url":href] }
            return ["type":"text","text":text,"annotations":["bold":span.annotations?.bold ?? false,"italic":span.annotations?.italic ?? false,"strikethrough":span.annotations?.strikethrough ?? false,"underline":span.annotations?.underline ?? false,"code":span.annotations?.code ?? false,"color":"default"]]
        }
        return try JSONSerialization.data(withJSONObject:runs,options:.sortedKeys)
    }
}

@MainActor enum NotionTextEditing {
    static func attributed(_ block: NotionPreviewBlock) -> NSAttributedString {
        let result = NSMutableAttributedString(string:"")
        for span in block.text {
            var font = span.annotations?.code == true ? NSFont.monospacedSystemFont(ofSize:AppTextSize.points(12),weight:.regular) : NSFont.systemFont(ofSize:AppTextSize.points(12))
            if span.annotations?.bold == true { font = NSFontManager.shared.convert(font,toHaveTrait:.boldFontMask) }
            if span.annotations?.italic == true { font = NSFontManager.shared.convert(font,toHaveTrait:.italicFontMask) }
            var attributes: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:NSColor.labelColor]
            if span.annotations?.underline == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if span.annotations?.strikethrough == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let href = span.href, let url = URL(string:href) { attributes[.link] = url }
            result.append(NSAttributedString(string:span.plainText,attributes:attributes))
        }
        return result
    }
    static func payload(_ value: NSAttributedString) throws -> Data {
        var runs: [[String:Any]] = []
        var invalid = false
        value.enumerateAttributes(in:NSRange(location:0,length:value.length)) { attributes,range,_ in
            if attributes[.attachment] != nil { invalid = true; return }
            let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize:12)
            let traits = NSFontManager.shared.traits(of:font)
            let href = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
            if let href, !["https","http"].contains(URL(string:href)?.scheme?.lowercased() ?? "") { invalid = true; return }
            let style: [String:Any] = ["bold":traits.contains(.boldFontMask),"italic":traits.contains(.italicFontMask),"code":font.isFixedPitch,"underline":((attributes[.underlineStyle] as? NSNumber)?.intValue ?? 0) != 0,"strikethrough":((attributes[.strikethroughStyle] as? NSNumber)?.intValue ?? 0) != 0,"color":"default"]
            let string = (value.string as NSString).substring(with:range)
            var chunk = "", length = 0
            func append() {
                guard !chunk.isEmpty else { return }
                var text: [String:Any] = ["content":chunk]
                if let href { text["link"] = ["url":href] }
                runs.append(["type":"text","text":text,"annotations":style])
                chunk = ""; length = 0
            }
            for scalar in string.unicodeScalars {
                let size = scalar.value > 0xFFFF ? 2 : 1
                if length+size > 1800 { append() }
                chunk.unicodeScalars.append(scalar); length += size
            }
            append()
        }
        guard !invalid else { throw NotionPreviewError.unsupportedEdit }
        guard runs.count <= 100 else { throw NotionPreviewError.tooLong }
        return try JSONSerialization.data(withJSONObject:runs,options:.sortedKeys)
    }
}

@MainActor struct NotionBlockDraft {
    let original: NotionPreviewBlock
    let initialText: NSAttributedString
    var text: NSAttributedString
    var checked: Bool
    init(_ block: NotionPreviewBlock) {
        original = block; initialText = NotionTextEditing.attributed(block); text = initialText; checked = block.checked
    }
    var changed: Bool { !text.isEqual(to:initialText) || checked != original.checked }
    func update() throws -> NotionBlockUpdate { try NotionBlockUpdate(original:original,richText:NotionTextEditing.payload(text),checked:checked) }
}

@MainActor enum NotionEditingRegistry {
    private final class WeakModel { weak var model: NotionPreviewModel?; init(_ model: NotionPreviewModel) { self.model = model } }
    private static var models: [WeakModel] = []
    private final class WeakCreation { weak var model: NotionTaskCreationModel?; init(_ model: NotionTaskCreationModel) { self.model = model } }
    private static var creations: [WeakCreation] = []
    static func register(_ model: NotionTaskCreationModel) { creations.removeAll { $0.model == nil }; creations.append(WeakCreation(model)) }
    private static var asking = false
    static func register(_ model: NotionPreviewModel) { models.removeAll { $0.model == nil }; models.append(WeakModel(model)) }
    static func canClose(window: NSWindow? = nil, all: Bool = false) -> Bool {
        guard !asking else { return false }
        if creations.compactMap(\.model).contains(where:{ $0.creating && (all || (window != nil && $0.window === window)) }) { NSSound.beep(); return false }
        let active = models.compactMap(\.model).filter { all || (window != nil && $0.window === window) }
        if active.contains(where: \.saving) { NSSound.beep(); return false }
        let changed = active.filter { $0.edit?.changed == true }
        guard !changed.isEmpty else { return true }
        asking = true; defer { asking = false }
        let alert = NSAlert()
        alert.messageText = "Unsaved Notion changes"
        alert.informativeText = "Save your Notion changes with Save to Notion, or discard them before closing. Saving the calendar event doesn’t save the linked page."
        alert.addButton(withTitle:"Keep Editing"); alert.addButton(withTitle:"Discard Notion Changes")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        changed.forEach { $0.discardEdit() }
        return true
    }
}

struct NotionEditorWindowProbe: NSViewRepresentable {
    let update: (NSWindow?) -> Void
    func makeNSView(context: Context) -> WindowView { WindowView(update:update) }
    func updateNSView(_ view: WindowView, context: Context) { view.update = update }
    final class WindowView: NSView {
        var update: (NSWindow?) -> Void
        init(update: @escaping (NSWindow?) -> Void) { self.update = update; super.init(frame:.zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update(window) }
    }
}

struct NotionNativeBlockEditor: NSViewRepresentable {
    @Binding var value: NSAttributedString
    let actions: RichNotesActions
    var enabled = true
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        let text = NotesTextView(frame:NSRect(x:0,y:0,width:300,height:140))
        text.isRichText = true; text.importsGraphics = false; text.allowsUndo = true
        text.drawsBackground = false; text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.textContainerInset = NSSize(width:3,height:5); text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = NSSize(width:300,height:CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]; text.minSize = .zero; text.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        text.textStorage?.setAttributedString(value); text.typingAttributes = [.font:NSFont.systemFont(ofSize:AppTextSize.points(12)),.foregroundColor:NSColor.labelColor]
        text.delegate = context.coordinator; actions.editor = text; scroll.documentView = text
        DispatchQueue.main.async { [weak text] in if let text { text.window?.makeFirstResponder(text) } }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let text = scroll.documentView as? NSTextView else { return }
        text.isEditable = enabled
        if scroll.contentSize.width > 0 { text.setFrameSize(NSSize(width:scroll.contentSize.width,height:max(140,text.frame.height))) }
        if text.textStorage?.isEqual(to:value) == false { text.textStorage?.setAttributedString(value) }
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotionNativeBlockEditor
        init(_ parent: NotionNativeBlockEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView, !text.hasMarkedText(), let storage = text.textStorage else { return }
            parent.value = NSAttributedString(attributedString:storage)
        }
    }
}
