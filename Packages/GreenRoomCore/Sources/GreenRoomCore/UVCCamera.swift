import AVFoundation
import Foundation
import IOKit.usb.IOUSBLib

/// A USB camera's VideoControl interface, for reading and changing settings like exposure and
/// white balance that AVFoundation doesn't offer for external cameras on the Mac.
///
/// Control requests go to the interface's default pipe, which macOS allows alongside its own
/// camera driver: nothing is detached or claimed, and the picture keeps running. The open-source
/// CameraController and uvc-util work the same way. This only carries bytes; what to send and
/// how to read the answer is in `UVCCameraControls`.
public final class UVCCamera: UVCTransport {
    private typealias Interface = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface>>
    private typealias USBDevice = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface>>

    public let topology: UVCTopology
    private let interface: Interface

    /// IOKit's identifiers for its USB plug-ins. The headers define them as macros, which
    /// Swift can't see, so they're spelled out here from IOUSBLib.h and IOCFPlugIn.h.
    private enum PlugIn {
        static var deviceClient: CFUUID? { uuid("9DC7B780-9EC0-11D4-A54F-000A27052861") }
        static var device: CFUUID? { uuid("5C8187D0-9EF3-11D4-8B45-000A27052861") }
        static var interfaceClient: CFUUID? { uuid("2D9786C6-9EF3-11D4-AD51-000A27052861") }
        static var interface: CFUUID? { uuid("73C97AE8-9EF3-11D4-B1D0-000A27052861") }
        static var plugIn: CFUUID? { uuid("C244E858-109C-11D4-91D4-0050E4C6426F") }

        static func uuid(_ text: String) -> CFUUID? {
            CFUUIDCreateFromString(kCFAllocatorDefault, text as CFString)
        }
    }

    /// Nil when the camera isn't a USB Video Class camera Green Room can reach: the built-in
    /// camera on Apple silicon, an iPhone, or a virtual camera.
    public init?(_ camera: AVCaptureDevice) {
        guard let identity = UVCDeviceIdentity(modelID: camera.modelID),
              let service = Self.service(identity, uniqueID: camera.uniqueID) else { return nil }
        defer { IOObjectRelease(service) }
        guard let device: USBDevice = Self.query(service, client: PlugIn.deviceClient, interface: PlugIn.device) else {
            return nil
        }
        defer { _ = device.pointee.pointee.Release(device) }
        guard let topology = Self.topology(device), let interface = Self.videoControl(device) else { return nil }
        self.topology = topology
        self.interface = interface
    }

    deinit {
        _ = interface.pointee.pointee.Release(interface)
    }

    /// The camera's controls, ready to read and set.
    public var controls: UVCCameraControls {
        UVCCameraControls(topology: topology, transport: self)
    }

    public func send(_ request: UVCRequest) -> Data? {
        var bytes = request.isRead ? [UInt8](repeating: 0, count: Int(request.length)) : [UInt8](request.payload)
        let done: UInt32? = bytes.withUnsafeMutableBytes { buffer in
            var usb = IOUSBDevRequest(
                bmRequestType: request.requestType, bRequest: request.request, wValue: request.value,
                wIndex: request.index, wLength: request.length, pData: buffer.baseAddress, wLenDone: 0
            )
            // Pipe 0 is the default control pipe.
            guard interface.pointee.pointee.ControlRequest(interface, 0, &usb) == kIOReturnSuccess else { return nil }
            return usb.wLenDone
        }
        guard let done else { return nil }
        return request.isRead ? Data(bytes.prefix(Int(done))) : Data()
    }

    /// The USB device with the camera's vendor and product, at the camera's port when two of
    /// the same model are plugged in. The caller releases it.
    private static func service(_ identity: UVCDeviceIdentity, uniqueID: String) -> io_service_t? {
        guard let found = IOServiceMatching("IOUSBDevice") else { return nil }
        let matching = found as NSMutableDictionary
        matching["idVendor"] = identity.vendorID
        matching["idProduct"] = identity.productID
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var chosen: io_service_t?
        while case let candidate = IOIteratorNext(iterator), candidate != 0 {
            let location = IORegistryEntryCreateCFProperty(
                candidate, "locationID" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? Int
            if let location, UVCDeviceIdentity.uniqueID(uniqueID, isAt: location) {
                if let chosen { IOObjectRelease(chosen) }
                return candidate
            }
            // Kept as a fallback, for a camera whose ID doesn't start with its port.
            if chosen == nil { chosen = candidate } else { IOObjectRelease(candidate) }
        }
        return chosen
    }

    /// Asks a registry entry for one of its plug-in interfaces. The caller releases the result.
    private static func query<Table>(
        _ service: io_service_t, client: CFUUID?, interface: CFUUID?
    ) -> UnsafeMutablePointer<UnsafeMutablePointer<Table>>? {
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, client, PlugIn.plugIn, &plugIn, &score) == kIOReturnSuccess,
              let plugIn, let table = plugIn.pointee?.pointee else { return nil }
        defer { IODestroyPlugInInterface(plugIn) }
        var found: LPVOID?
        guard table.QueryInterface(plugIn, CFUUIDGetUUIDBytes(interface), &found) == 0 else { return nil }
        return found?.assumingMemoryBound(to: UnsafeMutablePointer<Table>.self)
    }

    /// Reads the terminal and unit IDs from the camera's first configuration, which macOS
    /// already holds, so the camera isn't asked for anything.
    private static func topology(_ device: USBDevice) -> UVCTopology? {
        var descriptor: IOUSBConfigurationDescriptorPtr?
        guard device.pointee.pointee.GetConfigurationDescriptorPtr(device, 0, &descriptor) == kIOReturnSuccess,
              let descriptor else { return nil }
        let bytes = UnsafeRawPointer(descriptor)
        // wTotalLength, little-endian, at offset 2: the whole configuration with every interface.
        let total = Int(bytes.load(fromByteOffset: 2, as: UInt8.self))
            | Int(bytes.load(fromByteOffset: 3, as: UInt8.self)) << 8
        return UVCTopology(configuration: Data(bytes: bytes, count: total))
    }

    /// The camera's VideoControl interface (video class 14, subclass 1).
    private static func videoControl(_ device: USBDevice) -> Interface? {
        var wanted = IOUSBFindInterfaceRequest(
            bInterfaceClass: 0x0E, bInterfaceSubClass: 0x01,
            bInterfaceProtocol: UInt16(kIOUSBFindInterfaceDontCare),
            bAlternateSetting: UInt16(kIOUSBFindInterfaceDontCare)
        )
        var iterator = io_iterator_t()
        guard device.pointee.pointee.CreateInterfaceIterator(device, &wanted, &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        let service = IOIteratorNext(iterator)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return query(service, client: PlugIn.interfaceClient, interface: PlugIn.interface)
    }
}
