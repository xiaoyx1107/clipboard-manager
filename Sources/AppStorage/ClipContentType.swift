import CoreData
import Foundation

/// Content categories supported by the clipboard pipeline.
public enum ClipContentType: String, CaseIterable, Codable, Sendable {
    case text
    case richText
    case link
    case image
    case fileURL
    case color

    public var displayName: String {
        switch self {
        case .text: return "文本"
        case .richText: return "富文本"
        case .link: return "链接"
        case .image: return "图片"
        case .fileURL: return "文件"
        case .color: return "颜色"
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "text.alignleft"
        case .richText: return "textformat"
        case .link: return "link"
        case .image: return "photo"
        case .fileURL: return "doc"
        case .color: return "paintpalette"
        }
    }
}

/// Sort orders for the history list.
public enum ClipSort: String, CaseIterable, Identifiable, Sendable {
    case recentlyUsed, recentlyCreated, mostUsed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .recentlyUsed: return "最近使用"
        case .recentlyCreated: return "最近创建"
        case .mostUsed: return "最常用"
        }
    }

    var sortDescriptor: NSSortDescriptor {
        switch self {
        case .recentlyUsed: return NSSortDescriptor(key: "lastUsedAt", ascending: false)
        case .recentlyCreated: return NSSortDescriptor(key: "createdAt", ascending: false)
        case .mostUsed: return NSSortDescriptor(key: "useCount", ascending: false)
        }
    }
}

public struct SourceAppDTO: Identifiable, Hashable, Sendable {
    public let bundleID: String
    public let displayName: String
    public var id: String { bundleID }

    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// Immutable snapshot of a stored item, safe to pass across isolation boundaries.
public struct ClipItemDTO: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let contentHash: String
    public let type: ClipContentType
    public let previewText: String
    /// Full text; for file items this is the file system path(s), one per line.
    public let plainText: String?
    public let characterCount: Int?
    public let createdAt: Date
    public let lastUsedAt: Date
    public let useCount: Int
    public let sourceBundleID: String?
    public let sourceAppName: String?
    public let payloadPath: String?
    public let payloadUTI: String?
    public let payloadByteSize: Int64?

    public init(
        id: UUID, contentHash: String, type: ClipContentType, previewText: String,
        plainText: String? = nil,
        characterCount: Int? = nil,
        createdAt: Date, lastUsedAt: Date, useCount: Int,
        sourceBundleID: String?, sourceAppName: String?,
        payloadPath: String?, payloadUTI: String?,
        payloadByteSize: Int64? = nil
    ) {
        self.id = id
        self.contentHash = contentHash
        self.type = type
        self.previewText = previewText
        self.plainText = plainText
        self.characterCount = characterCount
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.payloadPath = payloadPath
        self.payloadUTI = payloadUTI
        self.payloadByteSize = payloadByteSize
    }
}

public struct CollectionDTO: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let itemCount: Int
    public let createdAt: Date

    public init(id: UUID, name: String, itemCount: Int, createdAt: Date = .distantPast) {
        self.id = id
        self.name = name
        self.itemCount = itemCount
        self.createdAt = createdAt
    }
}
