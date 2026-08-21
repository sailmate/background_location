import Flutter
import UIKit
import CoreLocation
import SQLite

public class SwiftBackgroundLocationPlugin: NSObject, FlutterPlugin, CLLocationManagerDelegate {
    static var locationManager: CLLocationManager?
    static var channel: FlutterMethodChannel?
    // GNSS fixes with a worse horizontal accuracy estimate than this are
    // discarded before being stored in the track db — multipath spikes near
    // shorelines otherwise end up as zigzags in saved tracks.
    static let maxAccuracyMeters = 50.0

    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = SwiftBackgroundLocationPlugin()

        SwiftBackgroundLocationPlugin.channel = FlutterMethodChannel(name: "com.almoullim.background_location/methods", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(instance, channel: SwiftBackgroundLocationPlugin.channel!)
        SwiftBackgroundLocationPlugin.channel?.setMethodCallHandler(instance.handle)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        SwiftBackgroundLocationPlugin.locationManager = CLLocationManager()
        SwiftBackgroundLocationPlugin.locationManager?.delegate = self
        SwiftBackgroundLocationPlugin.locationManager?.requestWhenInUseAuthorization()

        SwiftBackgroundLocationPlugin.channel?.invokeMethod("location", arguments: "method")

        if (call.method == "start_location_service") {
            SwiftBackgroundLocationPlugin.locationManager?.pausesLocationUpdatesAutomatically = false
            SwiftBackgroundLocationPlugin.locationManager?.allowsBackgroundLocationUpdates = true
            if #available(iOS 11.0, *) {
                SwiftBackgroundLocationPlugin.locationManager?.showsBackgroundLocationIndicator = true;
            }

            SwiftBackgroundLocationPlugin.channel?.invokeMethod("location", arguments: "start_location_service")

            let args = call.arguments as? Dictionary<String, Any>
            let distanceFilter = args?["distance_filter"] as? Double
            SwiftBackgroundLocationPlugin.locationManager?.distanceFilter = distanceFilter ?? 0

            SwiftBackgroundLocationPlugin.locationManager?.startUpdatingLocation()
        } else if (call.method == "stop_location_service") {
            SwiftBackgroundLocationPlugin.locationManager?.pausesLocationUpdatesAutomatically = true
            SwiftBackgroundLocationPlugin.channel?.invokeMethod("location", arguments: "stop_location_service")
            SwiftBackgroundLocationPlugin.locationManager?.stopUpdatingLocation()
            SwiftBackgroundLocationPlugin.locationManager?.allowsBackgroundLocationUpdates = false
            if #available(iOS 11.0, *) {
                SwiftBackgroundLocationPlugin.locationManager?.showsBackgroundLocationIndicator = false;
            }
        }
        result(true)
    }

    public func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        if status == .authorizedAlways {

        }
    }

    func getDocumentsDirectory() -> String {
        let paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        let documentsDirectory = paths[0]
        return "\(documentsDirectory)/sailmate_tracks.db"
    }

    // The `ts` column (fix time, epoch milliseconds) was added after the
    // table was first shipped; make sure it exists before the first insert.
    // Runs once per process; the ALTER fails harmlessly if the column exists.
    private static var ensuredTsColumn = false

    private func ensureTsColumn(_ db: Connection) {
        if SwiftBackgroundLocationPlugin.ensuredTsColumn { return }
        _ = try? db.run("ALTER TABLE tracks ADD COLUMN ts INTEGER")
        SwiftBackgroundLocationPlugin.ensuredTsColumn = true
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        do {
            let db = try Connection(getDocumentsDirectory())
            ensureTsColumn(db)

            let stmt = try db.prepare("INSERT INTO tracks (lat, lon, speed, ts) VALUES (?, ?, ?, ?)")

            for location in locations {
                // horizontalAccuracy < 0 means the fix is invalid (Apple docs),
                // so it must be rejected explicitly — a plain `> max` check
                // would let invalid fixes straight through.
                if location.horizontalAccuracy < 0 || location.horizontalAccuracy > SwiftBackgroundLocationPlugin.maxAccuracyMeters {
                    continue
                }
                let ts = Int64(location.timestamp.timeIntervalSince1970 * 1000)
                try stmt.run(location.coordinate.latitude, location.coordinate.longitude, location.speed, ts)
            }
            let transformedLocations = locations.map {(location) -> [String : Any] in
                [
                    "speed": location.speed,
                    "altitude": location.altitude,
                    "latitude": location.coordinate.latitude,
                    "longitude": location.coordinate.longitude,
                    "accuracy": location.horizontalAccuracy,
                    "bearing": location.course,
                    "time": location.timestamp.timeIntervalSince1970 * 1000,
                    "is_mock": false
                ] as [String : Any]
            }
        } catch {
            print (error)
        }
    }
}
