import Foundation

@main
struct ChargeRefreshTests {
    @MainActor static func main() async {
        let coordinator = PolarisChargeRefreshCoordinator()
        var runs = 0
        let first = Task { await coordinator.refresh(vin: "A") {
            runs += 1
            try? await Task.sleep(nanoseconds: 30_000_000)
        } }
        while runs == 0 { await Task.yield() }
        await coordinator.refresh(vin: "A") { runs += 100 }
        await first.value
        precondition(runs == 1, "same VIN must join active request")
        await coordinator.refresh(vin: "A") { runs += 1 }
        precondition(runs == 2, "completed request must not block next poll")
        let old = Task { await coordinator.refresh(vin: "A") {
            runs += 1
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            precondition(Task.isCancelled, "old VIN request should cancel")
        } }
        while runs == 2 { await Task.yield() }
        await coordinator.refresh(vin: "B") { runs += 1 }
        await old.value
        precondition(runs == 4, "new VIN must proceed")
        precondition(PolarisChargeRefreshCoordinator.interval(charging: true) == 10_000_000_000)
        precondition(PolarisChargeRefreshCoordinator.interval(charging: false) == 60_000_000_000)
        precondition(PolarisChargeRefreshCoordinator.backgroundChargingInterval == 20_000_000_000)
        print("Charge refresh single-flight and VIN cancellation passed")
    }
}
