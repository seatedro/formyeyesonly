import SwiftUI

@main
struct Portlight: App {
    var body: some Scene { WindowGroup { Tracker() } }
}

struct Tracker: View {
    @AppStorage("flights") private var data = Data()
    @AppStorage("selected") private var selected = ""
    @State private var library = false
    @State private var preview: Double?
    @State private var playback: Date?

    private var flights: [Flight] {
        (try? JSONDecoder().decode([Flight].self, from:data)) ?? []
    }

    var body: some View {
        let flight = flights.first { $0.id.uuidString == selected }
        TimelineView(.animation(minimumInterval:playback == nil ? 1 : 1/30)) { tick in
            let date = tick.date
            let p = progress(flight, date)
            let journey = Journey(flight:flight,date:date,position:p,preview:preview != nil)
            let light = Light(p)
            GeometryReader { geo in
                let width = min(geo.size.width-32, (geo.size.height-200)*0.86)
                VStack(spacing:0) {
                    header(journey)
                    Spacer(minLength:6)
                    CabinWindow(light:light) {
                        if flight == nil { preview = nil; playback = nil }
                    }
                    .frame(width:width,height:min(width*1.28,geo.size.height-220))
                    Spacer(minLength:12)
                    HStack {
                        Text(journey.status)
                            .font(.system(size:34,weight:.bold,design:.rounded))
                            .monospacedDigit()
                        Spacer(minLength:8)
                        VStack(alignment:.trailing,spacing:2) {
                            Text(journey.detail)
                            Text(journey.clock)
                        }
                        .font(.system(size:14,weight:.medium,design:.rounded))
                        .monospacedDigit()
                    }
                    .lineLimit(1).minimumScaleFactor(0.68)
                    Route(journey:journey) { value in
                        playback = nil
                        preview = value
                    }
                    .padding(.top,6)
                    .padding(.bottom,16)
                }
                .padding(.horizontal,23)
                .frame(width:geo.size.width,height:geo.size.height)
                .foregroundStyle(light.ink)
            }
            .background(light.wall.ignoresSafeArea())
            .preferredColorScheme(light.dark ? .dark : .light)
            .onChange(of:p) {
                if p == 1 && playback != nil { preview = 1; playback = nil }
            }
        }
        .sheet(isPresented:$library) {
            FlightList(flights:flights, selected:selected) { items, id in
                if let encoded = try? JSONEncoder().encode(items) {
                    data = encoded
                    selected = id
                    preview = nil
                    playback = nil
                }
            }
        }
    }

    private func progress(_ flight: Flight?, _ date: Date) -> Double {
        if let playback { return min(1,max(0,date.timeIntervalSince(playback)/16)) }
        return preview ?? flight?.progress(at:date) ?? 0
    }

    private func header(_ journey: Journey) -> some View {
        HStack {
            Button {
                if playback != nil { preview = journey.position; playback = nil }
                library = true
            } label: {
                Image(systemName:"list.bullet").frame(width:44,height:44)
                    .background(.primary.opacity(0.07),in:Circle())
            }.accessibilityLabel("My flights")
            Spacer()
            VStack(spacing:4) {
                Text(journey.flight?.number ?? "LIS  →  HND")
                    .font(.system(size:18,weight:.bold,design:.rounded)).tracking(1.4)
                Text(journey.flight == nil ? "DEMO FLIGHT" : journey.preview ? "PREVIEW" : "SCHEDULE ESTIMATE")
                    .font(.system(size:10,weight:.bold)).tracking(1.6).opacity(0.72)
            }.lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            if journey.flight == nil {
                Button {
                    if playback == nil {
                        playback = Date().addingTimeInterval(journey.position == 1 ? 0 : -16*journey.position)
                    } else { preview = journey.position; playback = nil }
                } label: {
                    Image(systemName:playback == nil ? "play.fill" : "pause.fill")
                        .frame(width:44,height:44).background(.primary.opacity(0.07),in:Circle())
                }.accessibilityLabel(playback == nil ? "Play demo" : "Pause demo")
            } else {
                Button("Now") { preview = nil }
                    .font(.subheadline.bold()).frame(width:44,height:44).disabled(!journey.preview)
            }
        }
        .buttonStyle(.plain)
        .padding(.top,10)
    }
}

private struct Route: View {
    let journey: Journey
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width-28
            let p = journey.position
            let arc = Path { path in
                path.move(to:CGPoint(x:14,y:31))
                path.addQuadCurve(to:CGPoint(x:14+width,y:31),control:CGPoint(x:14+width/2,y:6))
            }
            ZStack(alignment:.topLeading) {
                arc.stroke(style:StrokeStyle(lineWidth:2.2,lineCap:.round,dash:[0.4,5]))
                arc.trimmedPath(from:0,to:p).stroke(lineWidth:2.7)
                ForEach([14.0,width+14],id:\.self) { x in
                    Circle().stroke(lineWidth:2).frame(width:7,height:7).position(x:x,y:31)
                }
                Image(systemName:"airplane").font(.system(size:30,weight:.semibold))
                    .background(Light(p).wall,in:Circle())
                    .rotationEffect(.degrees(15*(p-0.5)))
                    .position(x:14+p*width,y:31-50*p*(1-p))
                HStack {
                    Text(journey.flight?.origin ?? "Lisbon")
                    Spacer()
                    Text(journey.region).opacity(0.76)
                    Spacer()
                    Text(journey.flight?.destination ?? "Tokyo")
                }
                .font(.system(size:14,weight:.semibold,design:.rounded))
                .lineLimit(1).minimumScaleFactor(0.65).offset(y:55)
            }
            .frame(width:geo.size.width,height:geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                seek(min(1,max(0,(value.location.x-14)/width)))
            })
        }
        .frame(height:78)
        .accessibilityElement()
        .accessibilityLabel("Route progress, \(journey.region)")
        .accessibilityValue("\(Int(journey.position*100)) percent")
        .accessibilityAdjustableAction { direction in
            seek(min(1,max(0,journey.position + (direction == .increment ? 0.05 : -0.05))))
        }
    }
}
