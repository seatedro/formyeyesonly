import Foundation

struct SleepPlan {
    struct Night {
        let bed: Date
        let wake: Date
    }

    let shift: Int
    let duration: Int
    let nights: [Night]
    let early: Bool

    init(origin: TimeZone, destination: TimeZone, departure: Date, arrival: Date,
         bedtime: Int, wakeTime: Int, start: Date) {
        let offset = (destination.secondsFromGMT(for: arrival) - origin.secondsFromGMT(for: arrival)) / 60
        var delta = offset % 1440
        if delta > 720 { delta -= 1440 }
        if delta < -720 { delta += 1440 }
        shift = delta
        let minutes = (wakeTime - bedtime + 1440) % 1440
        duration = minutes
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = origin
        let cutoff = departure.addingTimeInterval(-3 * 3600)
        let day = calendar.startOfDay(for: departure)
        var targets: [Night] = []
        let length = TimeInterval(minutes * 60)
        let departureMorning = calendar.date(bySettingHour: wakeTime / 60, minute: wakeTime % 60,
                                             second: 0, of: day) ?? day
        let constrained = departureMorning > cutoff
        let last = constrained ? -1 : 0
        for index in (last - 2)...last {
            guard let date = calendar.date(byAdding: .day, value: index, to: day),
                  let usual = calendar.date(bySettingHour: wakeTime / 60, minute: wakeTime % 60,
                                            second: 0, of: date) else { continue }
            let step = min(abs(delta), 45 * (targets.count + 1))
            let lateLimit = max(0, Int(cutoff.timeIntervalSince(departureMorning)/60))
            let signedStep = delta > 0 ? -step : min(step, lateLimit)
            let wake = usual.addingTimeInterval(TimeInterval(signedStep * 60))
            if wake > cutoff { continue }
            let bed = wake.addingTimeInterval(-length)
            if bed >= start.addingTimeInterval(3600) {
                targets.append(Night(bed: bed, wake: wake))
            }
        }
        nights = targets
        early = constrained
    }
}
