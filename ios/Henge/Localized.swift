import Foundation

/// Text that reaches the screen as a String. Literals given straight to SwiftUI's views are looked up by SwiftUI itself.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return args.isEmpty ? format : String(format: format, locale: .current, arguments: args)
}
