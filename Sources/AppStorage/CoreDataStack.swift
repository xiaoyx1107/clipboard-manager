import CoreData
import Foundation

/// CoreData stack with a programmatically-built model (no .xcdatamodeld required,
/// so the project builds with Command Line Tools only).
public final class CoreDataStack: @unchecked Sendable {
    public enum StoreError: Error {
        case itemNotFound(UUID)
        case collectionNotFound(UUID)
    }

    public let container: NSPersistentContainer
    public let payloads: PayloadStore

    public var viewContext: NSManagedObjectContext { container.viewContext }

    public init(directory: URL? = nil) throws {
        let dir = try CoreDataStack.resolveDirectory(directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        payloads = PayloadStore(directory: dir.appendingPathComponent("payloads", isDirectory: true))

        let model = CoreDataStack.buildModel()
        container = NSPersistentContainer(name: "ClipDeck", managedObjectModel: model)
        let storeURL = dir.appendingPathComponent("ClipDeck.sqlite")
        let description = NSPersistentStoreDescription(url: storeURL)
        description.setOption(true as NSNumber, forKey: NSMigratePersistentStoresAutomaticallyOption)
        description.setOption(true as NSNumber, forKey: NSInferMappingModelAutomaticallyOption)
        // WAL improves concurrent read/write behaviour for the FTS-mirroring workload.
        description.setOption(["journal_mode": "WAL"] as NSDictionary, forKey: NSSQLitePragmasOption)
        container.persistentStoreDescriptions = [description]

        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }

        viewContext.automaticallyMergesChangesFromParent = true
        viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
    }

    public static func defaultDirectory() throws -> URL {
        try resolveDirectory(nil)
    }

    private static func resolveDirectory(_ directory: URL?) throws -> URL {
        if let directory { return directory }
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return base.appendingPathComponent("ClipDeck", isDirectory: true)
    }

    // MARK: - Programmatic model

    private static func buildModel() -> NSManagedObjectModel {
        func attribute(_ name: String, _ type: NSAttributeType, optional: Bool = false, indexed: Bool = false) -> NSAttributeDescription {
            let attr = NSAttributeDescription()
            attr.name = name
            attr.attributeType = type
            attr.isOptional = optional
            attr.isIndexed = indexed
            return attr
        }
        func relationship(_ name: String, to target: NSEntityDescription, toMany: Bool, deleteRule: NSDeleteRule) -> NSRelationshipDescription {
            let rel = NSRelationshipDescription()
            rel.name = name
            rel.destinationEntity = target
            rel.minCount = 0
            rel.maxCount = toMany ? 0 : 1
            rel.isOptional = true
            rel.deleteRule = deleteRule
            return rel
        }

        let item = NSEntityDescription()
        item.name = "ClipItem"
        item.managedObjectClassName = "NSManagedObject"

        let payload = NSEntityDescription()
        payload.name = "ClipPayload"
        payload.managedObjectClassName = "NSManagedObject"

        let collection = NSEntityDescription()
        collection.name = "Collection"
        collection.managedObjectClassName = "NSManagedObject"

        let collectionItem = NSEntityDescription()
        collectionItem.name = "CollectionItem"
        collectionItem.managedObjectClassName = "NSManagedObject"

        let sourceApp = NSEntityDescription()
        sourceApp.name = "SourceApp"
        sourceApp.managedObjectClassName = "NSManagedObject"

        let itemSource = relationship("sourceApp", to: sourceApp, toMany: false, deleteRule: .nullifyDeleteRule)
        let itemPayload = relationship("payload", to: payload, toMany: false, deleteRule: .cascadeDeleteRule)
        let itemCollectionItems = relationship("collectionItems", to: collectionItem, toMany: true, deleteRule: .cascadeDeleteRule)
        item.properties = [
            attribute("id", .UUIDAttributeType, indexed: true),
            attribute("contentHash", .stringAttributeType, indexed: true),
            attribute("type", .stringAttributeType, indexed: true),
            attribute("plainText", .stringAttributeType, optional: true),
            attribute("previewText", .stringAttributeType, optional: true),
            attribute("characterCount", .integer64AttributeType, optional: true),
            attribute("createdAt", .dateAttributeType),
            attribute("lastUsedAt", .dateAttributeType, indexed: true),
            attribute("useCount", .integer32AttributeType),
            itemSource, itemPayload, itemCollectionItems,
        ]

        let payloadItem = relationship("item", to: item, toMany: false, deleteRule: .nullifyDeleteRule)
        payload.properties = [
            attribute("id", .UUIDAttributeType, indexed: true),
            attribute("filePath", .stringAttributeType),
            attribute("byteSize", .integer64AttributeType),
            attribute("uti", .stringAttributeType, optional: true),
            attribute("sha256", .stringAttributeType),
            payloadItem,
        ]

        let collectionItems = relationship("items", to: collectionItem, toMany: true, deleteRule: .cascadeDeleteRule)
        collection.properties = [
            attribute("id", .UUIDAttributeType, indexed: true),
            attribute("name", .stringAttributeType),
            attribute("sortIndex", .integer32AttributeType),
            attribute("createdAt", .dateAttributeType),
            collectionItems,
        ]

        let ciCollection = relationship("collection", to: collection, toMany: false, deleteRule: .nullifyDeleteRule)
        let ciItem = relationship("item", to: item, toMany: false, deleteRule: .nullifyDeleteRule)
        collectionItem.properties = [
            attribute("id", .UUIDAttributeType, indexed: true),
            attribute("pinnedAt", .dateAttributeType),
            ciCollection, ciItem,
        ]

        let appItems = relationship("items", to: item, toMany: true, deleteRule: .nullifyDeleteRule)
        sourceApp.properties = [
            attribute("bundleID", .stringAttributeType, indexed: true),
            attribute("displayName", .stringAttributeType),
            appItems,
        ]

        itemSource.inverseRelationship = appItems
        appItems.inverseRelationship = itemSource
        itemPayload.inverseRelationship = payloadItem
        payloadItem.inverseRelationship = itemPayload
        itemCollectionItems.inverseRelationship = ciItem
        ciItem.inverseRelationship = itemCollectionItems
        collectionItems.inverseRelationship = ciCollection
        ciCollection.inverseRelationship = collectionItems

        // Uniqueness: one row per content hash, one source app per bundle id.
        item.uniquenessConstraints = [["contentHash"]]
        sourceApp.uniquenessConstraints = [["bundleID"]]

        let model = NSManagedObjectModel()
        model.entities = [item, payload, collection, collectionItem, sourceApp]
        return model
    }

    // MARK: - Mapping

    public static func dto(from object: NSManagedObject) -> ClipItemDTO {
        let payload = object.value(forKey: "payload") as? NSManagedObject
        let app = object.value(forKey: "sourceApp") as? NSManagedObject
        return ClipItemDTO(
            id: object.value(forKey: "id") as? UUID ?? UUID(),
            contentHash: object.value(forKey: "contentHash") as? String ?? "",
            type: ClipContentType(rawValue: object.value(forKey: "type") as? String ?? "text") ?? .text,
            previewText: object.value(forKey: "previewText") as? String ?? "",
            plainText: object.value(forKey: "plainText") as? String,
            characterCount: (object.value(forKey: "characterCount") as? NSNumber)?.intValue,
            createdAt: object.value(forKey: "createdAt") as? Date ?? .distantPast,
            lastUsedAt: object.value(forKey: "lastUsedAt") as? Date ?? .distantPast,
            useCount: (object.value(forKey: "useCount") as? NSNumber)?.intValue ?? 0,
            sourceBundleID: app?.value(forKey: "bundleID") as? String,
            sourceAppName: app?.value(forKey: "displayName") as? String,
            payloadPath: payload?.value(forKey: "filePath") as? String,
            payloadUTI: payload?.value(forKey: "uti") as? String,
            payloadByteSize: (payload?.value(forKey: "byteSize") as? NSNumber)?.int64Value
        )
    }
}
