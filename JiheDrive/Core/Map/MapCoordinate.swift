import CoreLocation
import Foundation

enum MapCoordinate {
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    /// 手机 GPS 和公开路网使用 WGS-84。进入大陆底图、路线和标注前转一次。
    static func fromWGS84(_ coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let point = wgs84ToGCJ02(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    private static func wgs84ToGCJ02(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        guard !isOutOfChina(latitude: latitude, longitude: longitude) else {
            return (latitude, longitude)
        }
        var dLat = transformLatitude(x: longitude - 105, y: latitude - 35)
        var dLon = transformLongitude(x: longitude - 105, y: latitude - 35)

        let radLat = latitude / 180 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)

        dLat = (dLat * 180) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180) / (a / sqrtMagic * cos(radLat) * .pi)
        return (latitude + dLat, longitude + dLon)
    }

    private static func isOutOfChina(latitude: Double, longitude: Double) -> Bool {
        longitude < 72.004 || longitude > 137.8347 || latitude < 0.8293 || latitude > 55.8271
    }

    private static func transformLatitude(x: Double, y: Double) -> Double {
        var ret = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        ret += (20 * sin(y * .pi) + 40 * sin(y / 3 * .pi)) * 2 / 3
        ret += (160 * sin(y / 12 * .pi) + 320 * sin(y * .pi / 30)) * 2 / 3
        return ret
    }

    private static func transformLongitude(x: Double, y: Double) -> Double {
        var ret = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        ret += (20 * sin(x * .pi) + 40 * sin(x / 3 * .pi)) * 2 / 3
        ret += (150 * sin(x / 12 * .pi) + 300 * sin(x / 30 * .pi)) * 2 / 3
        return ret
    }
}

extension Coordinate {
    /// 车辆定位和轨迹接口提供的已经是高德坐标。
    var mapCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
