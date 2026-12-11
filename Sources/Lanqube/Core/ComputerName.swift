import Foundation
import SystemConfiguration

/// Fast replacement for Host.current().localizedName (which may block on DNS).
enum ComputerName {
    static let value: String? = SCDynamicStoreCopyComputerName(nil, nil) as String?
}
