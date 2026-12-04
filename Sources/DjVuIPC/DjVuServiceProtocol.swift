import Foundation

let djVuServiceName = "local.booklook.djvu-service"
typealias DjVuServiceReply = (Int32, Data, Int32) -> Void

// Compile the same Objective-C protocol into each side of the connection.
@objc(BLDjVuServiceProtocol)
protocol DjVuServiceProtocol {
    func decode(_ file: FileHandle, id: UUID, request: Data, reply: @escaping DjVuServiceReply)
    func cancel(_ id: UUID)
}
