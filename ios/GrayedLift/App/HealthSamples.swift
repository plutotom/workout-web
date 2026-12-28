import Charts
import GrayedStore
@preconcurrency import HealthKit
import MapKit
import SwiftUI

/// Loaded only while the detail is presented. Never serialized.
struct HealthSamples: View {
    let entry: HealthEntry
    let health: HealthImport
    @State private var heart: [HKQuantitySample] = []
    @State private var route: [CLLocationCoordinate2D] = []
    @State private var stats: [String: String] = [:]
    @State private var unavailable = false

    private func bpm(_ point: HKQuantitySample) -> Double {
        point.quantity.doubleValue(for: .count().unitDivided(by: .minute()))
    }
    var body: some View {
        Group {
            if !stats.isEmpty {
                Section("Activity details") {
                    ForEach(stats.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: stats[key] ?? "")
                    }
                }
            }
            if !heart.isEmpty {
                Section("Heart rate") {
                    let rates = heart.map(bpm)
                    Text(
                        "\(Int(rates.reduce(0,+)/Double(rates.count))) avg · \(Int(rates.max() ?? 0)) max bpm"
                    )
                    Chart(heart, id: \.uuid) { sample in
                        LineMark(x: .value("Time", sample.startDate), y: .value("BPM", bpm(sample)))
                    }.frame(height: 150).foregroundStyle(LiftStyle.accent)
                    DisclosureGroup("Heart rate bands · samples") {
                        ForEach([0, 100, 120, 140, 160, 180], id: \.self) { lower in
                            let upper = lower == 0 ? 100 : lower == 180 ? 1000 : lower + 20
                            LabeledContent(
                                lower == 180 ? "180+ bpm" : "\(lower)–\(upper-1) bpm",
                                value: rates.filter { $0 >= Double(lower) && $0 < Double(upper) }.count.formatted()
                            )
                        }
                    }
                }
            }
            if route.count > 1 {
                Section("Route") {
                    Map { MapPolyline(coordinates: route).stroke(.blue, lineWidth: 4) }.frame(height: 220)
                }
            }
            if unavailable {
                Text("Some details are unavailable. Check read access in Apple Health.").font(.footnote)
            }
        }.task(id: entry.id) { await load() }
    }

    private func load() async {
        guard let id = UUID(uuidString: entry.id) else { return }
        let kit = health.kit
        do {
            let query = HKSampleQueryDescriptor(
                predicates: [.workout(HKQuery.predicateForObject(with: id))], sortDescriptors: [])
            guard let workout = try await query.result(for: kit).first else {
                unavailable = true
                return
            }
            if let elevation = workout.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity {
                stats["Ascent"] = elevation.doubleValue(for: .meter()).formatted() + " m"
            }
            if let strokes = workout.statistics(for: HKQuantityType(.swimmingStrokeCount))?.sumQuantity() {
                stats["Strokes"] = strokes.doubleValue(for: .count()).formatted()
            }
            let events = workout.workoutEvents ?? []
            let laps = events.filter { $0.type == .lap }
            if !laps.isEmpty { stats["Laps"] = laps.count.formatted() }
            for (index, event) in events.filter({ $0.type == .segment && $0.dateInterval.duration > 0 })
                .enumerated()
            {
                stats["Split \(index+1)"] = WorkoutFormat.duration(event.dateInterval.duration)
            }
            let predicate = HKQuery.predicateForObjects(from: workout)
            let hr = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: predicate)],
                sortDescriptors: [SortDescriptor(\.startDate)])
            heart = (try? await hr.result(for: kit)) ?? []
            let routes = HKSampleQueryDescriptor(
                predicates: [.workoutRoute(predicate)], sortDescriptors: [])
            for item in try await routes.result(for: kit) {
                var points: [CLLocationCoordinate2D] = []
                for try await point in HKWorkoutRouteQueryDescriptor(item).results(for: kit) {
                    try Task.checkCancellation()
                    points.append(point.coordinate)
                }
                route = points
            }
        } catch { unavailable = true }
    }
}
