import Foundation

/// Finds this package's translations. Hosts outside Apple platforms show the English text written in code.
enum KeyVoxParakeetLocalization {
    static var bundle: Bundle {
        #if canImport(Darwin)
        return .main
        #else
        return .main
        #endif
    }
}
