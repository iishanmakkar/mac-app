import Foundation
import IOKit

final class USBObserver {
    var onChange: (String,String) -> Void
    private var port: IONotificationPortRef?
    private var added: io_iterator_t = 0, removed: io_iterator_t = 0
    init(onChange: @escaping (String,String) -> Void) {
        self.onChange = onChange
        guard let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        IONotificationPortSetDispatchQueue(p,DispatchQueue.main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { ctx, iterator in
            guard let ctx else { return }
            let observer = Unmanaged<USBObserver>.fromOpaque(ctx).takeUnretainedValue()
            observer.drain(iterator, report:true)
        }
        IOServiceAddMatchingNotification(p,kIOFirstMatchNotification,IOServiceMatching("IOUSBHostDevice"),callback,context,&added)
        drain(added,report:false)
        IOServiceAddMatchingNotification(p,kIOTerminatedNotification,IOServiceMatching("IOUSBHostDevice"),callback,context,&removed)
        drain(removed,report:false)
    }
    private func drain(_ iterator: io_iterator_t, report: Bool) {
        guard iterator != 0 else { return }
        while true {
            let device = IOIteratorNext(iterator)
            guard device != 0 else { break }
            var name = [CChar](repeating:0,count:128)
            IORegistryEntryGetName(device,&name)
            if report { onChange(iterator == removed ? "USB disconnected" : "USB connected",String(cString:name)) }
            IOObjectRelease(device)
        }
    }
    deinit {
        if added != 0 { IOObjectRelease(added) }; if removed != 0 { IOObjectRelease(removed) }
        if let port { IONotificationPortDestroy(port) }
    }
}
