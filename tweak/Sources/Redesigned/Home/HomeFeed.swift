// Home redesign: every section's shelf heading from the model behind Home's list, for the sections whose cells
// are not built yet. Spotify builds a section's views only as it nears the screen, so a heading a shelf further
// down has is not there to read (HomeShelves.m); the list's content snapshot holds every section's props.
//
// The path, from the page's controller (Home_EvoPageImpl.EvoLoadableResourceViewController, the list's
// delegate), by the stored properties' names (in the 9.1.78, 9.1.88 and 9.1.90 binaries' reflection strings):
//   collectionViewRenderer: Element_List.CollectionViewRenderer
//   .contentDataSource: Element_List.ContentDataSource (not the list's own dataSource, which is UIKit's diffable one)
//   .contentSnapshot: .sections, one per section of the list, each with .items (ItemIdentifier),
//                     and .items, ItemIdentifier -> Section.Item
//   Section.Item .item.configuration.props: Home_EvoPageImpl.HomeStructure, one case per kind (shelf: ShelfData,
//                                       recents: RecentsData, ...), its payload's .heading: HomeHeading?
//   HomeHeading                         .withText(text:...) or .enrichedHeading(text:..., enrichedTextRange:),
//                                       the range being the large part ("Chief Keef" in "More like Chief Keef")
// On 9.1.90: section 11 is .shelf, heading .withText("Your favorite artists"); section 12 .enrichedHeading("More
// like Alexis Weissenberg"), which SGRHomeShelfIdentity reads off the view as "More like …".
//
// The two objects on the way (the renderer, the data source) are read by ivar: Mirror on a class loads every
// stored property up to the one asked for, and a dangling unowned one among them traps. The data source's own
// stored properties (two subscriptions, the content, the previous snapshot) are read that way once more for the
// snapshot, a struct no ivar read gives. Mirror reads what is there and nothing else, so a version that names
// these otherwise gives nil and Top picks goes by the headings on screen as before. Main thread only.
import UIKit

@objc(SGRHomeFeed)
final class SGRHomeFeed: NSObject {
    private static func ivar(_ object: AnyObject, _ name: String) -> AnyObject? {
        guard let ivar = class_getInstanceVariable(type(of: object), name) else { return nil }
        return object_getIvar(object, ivar) as AnyObject?
    }

    private static func child(_ value: Any, _ label: String) -> Any? {
        var mirror: Mirror? = Mirror(reflecting: value)
        while let current = mirror {
            if let found = current.children.first(where: { $0.label == label }) { return found.value }
            mirror = current.superclassMirror
        }
        return nil
    }

    private static func some(_ value: Any?) -> Any? {
        guard let value else { return nil }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        return mirror.children.first?.value
    }

    // The heading's small line and its title, the way the view shows them: the large part is the title, the rest
    // the line over it ("More like" over "Chief Keef"); with no large part the whole text is the title. A range
    // past the text's end is not this text's, and the whole text is the title.
    static func parts(text: String, large: Range<String.Index>?) -> [String] {
        guard let large, large.upperBound <= text.endIndex else { return ["", text.trimmingCharacters(in: .whitespaces)] }
        let small = (text[..<large.lowerBound] + text[large.upperBound...]).trimmingCharacters(in: .whitespaces)
        return [small, text[large].trimmingCharacters(in: .whitespaces)]
    }

    private static func parts(props: Any) -> [String]? {
        guard let payload = Mirror(reflecting: props).children.first?.value,
              let heading = some(child(payload, "heading")),
              let fields = Mirror(reflecting: heading).children.first?.value,
              let text = child(fields, "text") as? String else { return nil }
        return parts(text: text, large: some(child(fields, "enrichedTextRange")) as? Range<String.Index>)
    }

    // One entry per section of the list: the HomeStructure it holds (its props), or nil where the snapshot has no item
    // or configuration for it. nil when the model is not where it was found.
    private static func sectionProps(of page: AnyObject?) -> [Any?]? {
        guard let page, let renderer = ivar(page, "collectionViewRenderer"), let source = ivar(renderer, "contentDataSource"),
              let snapshot = child(source, "contentSnapshot"),
              let sections = child(snapshot, "sections"),
              let items = child(snapshot, "items") else { return nil }
        var byItem: [AnyHashable: Any] = [:]
        for pair in Mirror(reflecting: items).children {
            let both = Mirror(reflecting: pair.value).children.map(\.value)
            if both.count == 2, let item = both[0] as? AnyHashable { byItem[item] = both[1] }
        }
        return Mirror(reflecting: sections).children.map { section -> Any? in
            guard let first = child(section.value, "items").flatMap({ Mirror(reflecting: $0).children.first?.value as? AnyHashable }),
                  let entry = byItem[first], let item = child(entry, "item"),
                  let configuration = child(item, "configuration") else { return nil }
            return child(configuration, "props")
        }
    }

    // One entry per section of the list: [small line, title] of its heading, or NSNull where it has none. nil when
    // the model is not where it was found. About 0.6 ms on 9.1.90 (30 sections).
    @objc(headingsOf:) static func headings(of page: AnyObject?) -> NSArray? {
        guard let props = sectionProps(of: page) else { return nil }
        return props.map { props -> Any in props.flatMap { parts(props: $0) } ?? NSNull() } as NSArray
    }

    // The HomeStructure case a section holds and its payload's type ("shelf ShelfData"), the case alone for one with no
    // payload, or "?" where the snapshot has none.
    private static func kind(props: Any?) -> String {
        guard let props else { return "?" }
        let mirror = Mirror(reflecting: props)
        guard let first = mirror.children.first else { return String(describing: props) }
        return "\(first.label ?? "?") \(type(of: first.value))"
    }

    // Diagnostics (HomeDiag.x): one kind per section of the list. nil when the model is not where it was found.
    @objc(kindsOf:) static func kinds(of page: AnyObject?) -> NSArray? {
        guard let props = sectionProps(of: page) else { return nil }
        return props.map { kind(props: $0) } as NSArray
    }

    // HomeSections.x: one entry per section of the list, its kind and its heading in one walk of the model:
    // [kind, [small line, title] or NSNull]. nil when the model is not where it was found.
    @objc(sectionsOf:) static func sections(of page: AnyObject?) -> NSArray? {
        guard let props = sectionProps(of: page) else { return nil }
        return props.map { props -> NSArray in
            let heading: Any = props.flatMap { parts(props: $0) } ?? NSNull()
            let entry: [Any] = [kind(props: props), heading]
            return entry as NSArray
        } as NSArray
    }

    // Unwraps Optional values without ever calling Mirror on a Swift class instance (AnyClass).
    private static func safeUnwrap(_ value: Any) -> Any? {
        if type(of: value) is AnyClass { return value }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        return mirror.children.first?.value
    }

    private static func valueSummary(_ value: Any, maxFields: Int) -> String {
        guard let unwrapped = safeUnwrap(value) else { return "nil" }
        let valueType = type(of: unwrapped)
        if valueType is AnyClass { return "\(valueType)(class)" }
        let mirror = Mirror(reflecting: unwrapped)
        let fields = mirror.children.prefix(maxFields).map { child -> String in
            "\(child.label ?? "_"):\(type(of: child.value))"
        }
        return "\(valueType)[\(fields.joined(separator: ", "))]"
    }

    // One-shot diagnostic probe (HomeDiag.x, [diag:home-preload]): top-level shape of one ShelfData payload and at
    // most 1 level into its first collection item, strictly skipping class instances so Mirror cannot trap.
    @objc(shelfProbeOf:) static func shelfProbe(of page: AnyObject?) -> String? {
        guard let propsList = sectionProps(of: page) else { return nil }
        for case let props? in propsList {
            guard let first = Mirror(reflecting: props).children.first,
                  String(describing: type(of: first.value)) == "ShelfData" else { continue }
            let payload = first.value
            if type(of: payload) is AnyClass { return "ShelfData(class)" }
            let mirror = Mirror(reflecting: payload)
            var parts: [String] = []
            var itemSummary: String?
            for child in mirror.children.prefix(16) {
                let label = child.label ?? "_"
                guard let val = safeUnwrap(child.value) else {
                    parts.append("\(label):nil")
                    continue
                }
                let valType = type(of: val)
                if !(valType is AnyClass) {
                    let valMirror = Mirror(reflecting: val)
                    if valMirror.displayStyle == .collection {
                        parts.append("\(label):\(valType)[\(valMirror.children.count)]")
                        if itemSummary == nil, let firstItem = valMirror.children.first?.value {
                            itemSummary = "\(label)[0]=\(valueSummary(firstItem, maxFields: 12))"
                        }
                        continue
                    }
                }
                parts.append("\(label):\(valType)")
            }
            let head = "ShelfData(\(parts.joined(separator: ", ")))"
            return itemSummary.map { "\(head) \($0)" } ?? head
        }
        return "no ShelfData"
    }
}
