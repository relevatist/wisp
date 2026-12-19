import Foundation

public struct Attachment: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: Int64?
    public var messageId: Int64
    public var partId: String
    public var filename: String
    public var mimeType: String
    public var sizeBytes: Int64
    public var localPath: String?

    public init(
        id: Int64? = nil,
        messageId: Int64,
        partId: String,
        filename: String,
        mimeType: String,
        sizeBytes: Int64,
        localPath: String? = nil
    ) {
        self.id = id
        self.messageId = messageId
        self.partId = partId
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.localPath = localPath
    }
}
